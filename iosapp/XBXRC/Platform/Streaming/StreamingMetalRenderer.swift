import CoreVideo
import Foundation
import Metal
@preconcurrency import Metal
import QuartzCore
import UIKit
@preconcurrency import WebRTC
import simd

#if !targetEnvironment(simulator)
    import MetalFX
#endif

struct StreamingTraceCounterWindow: Sendable {
    private var previousAt: Double?
    private var previousScope: String?
    private var previousCounters: [String: Int64] = [:]

    mutating func observe(at: Double, scope: String, counters: [String: Int64?])
        -> [String: IOSRuntimeTraceValue]
    {
        let sameWindow = previousScope == scope && previousAt.map { at > $0 } == true
        var payload: [String: IOSRuntimeTraceValue] = [
            "sampledAtMonotonicMs": .double(at),
            "sampleClock": .string("monotonic"),
            "windowStartMonotonicMs": sameWindow ? .double(previousAt!) : .null,
            "windowEndMonotonicMs": .double(at),
            "sampleWindowMs": sameWindow ? .double(at - previousAt!) : .null,
            "sampleCount": .integer(sameWindow ? 2 : 1),
        ]
        let reset =
            sameWindow
            && counters.contains { key, value in
                key != "packetsLost"
                    && value.flatMap { v in previousCounters[key].map { v < $0 } } == true
            }
        payload["counterReset"] = .bool(reset)
        for (key, value) in counters {
            if sameWindow, !reset, let value, let previous = previousCounters[key] {
                payload[key + "Delta"] = .integer(value - previous)
            } else {
                payload[key + "Delta"] = .null
            }
        }
        previousScope = scope
        previousAt = at
        previousCounters = counters.compactMapValues { $0 }
        return payload
    }
}

struct StreamingFrameIntervalEstimator: Sendable {
    private var previousAtMilliseconds: Double?
    private(set) var intervalMilliseconds: Double?

    mutating func observe(_ atMilliseconds: Double) {
        guard atMilliseconds.isFinite, atMilliseconds >= 0 else { return }
        defer { previousAtMilliseconds = atMilliseconds }
        guard let previousAtMilliseconds else { return }
        let interval = atMilliseconds - previousAtMilliseconds
        guard interval > 0, interval < 2000 else { return }
        intervalMilliseconds = intervalMilliseconds.map { $0 * 0.8 + interval * 0.2 } ?? interval
    }
}

struct StreamingDisplayConfiguration: Equatable, Sendable {
    let sourceWidth: Int
    let sourceHeight: Int
    let outputWidth: Int
    let outputHeight: Int
    let superResolutionActive: Bool
    let sharpness: Int
    var debandingActive = false
    var enhancementOutputWidth: Int? = nil
    var enhancementOutputHeight: Int? = nil
}

/// 两次单调采样之间收到的真实 drawable 回执；每张原帧的年龄来自同一张票据。
struct StreamingPlayoutWindow: Equatable, Sendable {
    struct Boundary: Equatable, Sendable {
        let atMs: Double
        let session: StreamingPresentationTraceContext?
        let renderEpoch: UInt64
        let surface: UInt64
        let playoutEpoch: UInt64
        let originals: Int64
        let generated: Int64
        let observable: Bool
    }

    let start: Boundary
    let end: Boundary
    let lookaheadMs: Double
    let sampleCount: Int
    let p50Ms: Double?
    let p95Ms: Double?
    let p99Ms: Double?
    var originalDelta: Int64 { end.originals - start.originals }
    var generatedDelta: Int64 { end.generated - start.generated }
    var originalFPS: Double { Double(originalDelta) * 1_000 / (end.atMs - start.atMs) }
    var outputFPS: Double {
        Double(originalDelta + generatedDelta) * 1_000 / (end.atMs - start.atMs)
    }

    init?(start: Boundary?, end: Boundary, lookaheadMs: Double, ages: [Double]) {
        guard let start, start.observable, end.observable, end.atMs > start.atMs,
            end.atMs - start.atMs <= 3_000, start.session == end.session,
            start.renderEpoch == end.renderEpoch, start.surface == end.surface,
            start.playoutEpoch == end.playoutEpoch,
            end.originals >= start.originals, end.generated >= start.generated
        else { return nil }
        self.start = start
        self.end = end
        self.lookaheadMs = lookaheadMs
        let sorted = ages.sorted()
        sampleCount = sorted.count
        func quantile(_ q: Double) -> Double? {
            sorted.isEmpty ? nil : sorted[Int(ceil(Double(sorted.count) * q)) - 1]
        }
        p50Ms = quantile(0.5)
        p95Ms = quantile(0.95)
        p99Ms = quantile(0.99)
    }

    func isFresh(at now: Double) -> Bool { (0...3_000).contains(now - end.atMs) }

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        [
            "startMonotonicMs": .double(start.atMs), "endMonotonicMs": .double(end.atMs),
            "peerEpoch": end.session.map { .integer(Int64(clamping: $0.peerEpoch)) } ?? .null,
            "renderEpoch": .integer(Int64(clamping: end.renderEpoch)),
            "surfaceRevision": .integer(Int64(clamping: end.surface)),
            "playoutEpoch": .integer(Int64(clamping: end.playoutEpoch)),
            "drawablePresentCountDelta": .integer(originalDelta),
            "generatedDrawablePresentCountDelta": .integer(generatedDelta),
            "outputFPS": .double(outputFPS), "originalFPS": .double(originalFPS),
            "frameLatencySampleCount": .integer(Int64(sampleCount)),
            "frameLatencyP50Ms": p50Ms.map(IOSRuntimeTraceValue.double) ?? .null,
            "frameLatencyP95Ms": p95Ms.map(IOSRuntimeTraceValue.double) ?? .null,
            "frameLatencyP99Ms": p99Ms.map(IOSRuntimeTraceValue.double) ?? .null,
            "fixedLookaheadMs": .double(lookaheadMs),
        ]
    }
}

struct StreamingPlayoutLoss: Sendable, Equatable {
    let sourceID: UInt64?
    let rtp: UInt32?
    let targetMs: Double?
    let reason: String

    var payload: IOSRuntimeTraceValue {
        .object([
            "sourceID": sourceID.map { .integer(Int64(clamping: $0)) } ?? .null,
            "rtpTimestamp": rtp.map { .integer(Int64($0)) } ?? .null,
            "targetMs": targetMs.map(IOSRuntimeTraceValue.double) ?? .null,
            "reason": .string(reason),
        ])
    }
}

struct StreamingDisplayHealthSnapshot: Equatable, Sendable {
    let submitCount: Int64
    let presentCount: Int64
    let lastSubmitAtMilliseconds: Double?
    let lastPresentAtMilliseconds: Double?
    let submitToPresentP50Milliseconds: Double?
    let submitToPresentP95Milliseconds: Double?
    let displayedFrameDelta: Int64?
    let mailboxOverwriteCount: Int64
    let dropCountByReason: [String: Int64]
    let currentDrawableBusy: Bool
    var frameIntervalMilliseconds: Double? = nil
    var submitToPresentP99Milliseconds: Double? = nil
    var configuration: StreamingDisplayConfiguration? = nil
    var latencySampleCount = 0
    var latencyWindowStartMs: Double? = nil
    var latencyWindowEndMs: Double? = nil
    var drawablePresentCount: Int64 = 0
    var lastDrawablePresentAtMs: Double? = nil
    var submitToDrawableP50Ms: Double? = nil
    var submitToDrawableP95Ms: Double? = nil
    var submitToDrawableP99Ms: Double? = nil
    var drawableSampleCount = 0
    var drawableWindowStartMs: Double? = nil
    var drawableWindowEndMs: Double? = nil

    var presentationTimestampSource = "gpuProxy"
    var renderEpoch: UInt64 = 0
    var surfaceRevision: UInt64 = 0
    var presentationActive = true
    var surfaceReady = false
    var sampledAtMs: Double = 0
    var drawableAcquireStartedAtMs: Double? = nil
    var oldestInflightAtMs: Double? = nil
    var resourceCounters = StreamingRenderResourceCounters()
    var firstDisplayedAtMs: Double? = nil
    var lastDisplayedFrameID: UInt64? = nil
    var generatedDrawablePresentCount: Int64 = 0
    var playoutWindow: StreamingPlayoutWindow?
    var playoutLosses: [StreamingPlayoutLoss] = []
    var frameInterpolation: StreamingFrameInterpolationTrace.Snapshot?
    var presentationScheduler = StreamingPresentationScheduler.Snapshot()
    var videoPipeline = StreamingVideoPipelineSnapshot()

    var displayedCount: Int64 {
        presentationTimestampSource == "drawablePresented" ? drawablePresentCount : presentCount
    }
    var lastDisplayedAtMs: Double? {
        presentationTimestampSource == "drawablePresented"
            ? lastDrawablePresentAtMs : lastPresentAtMilliseconds
    }

    static let zero = StreamingDisplayHealthSnapshot(
        submitCount: 0,
        presentCount: 0,
        lastSubmitAtMilliseconds: nil,
        lastPresentAtMilliseconds: nil,
        submitToPresentP50Milliseconds: nil,
        submitToPresentP95Milliseconds: nil,
        displayedFrameDelta: nil,
        mailboxOverwriteCount: 0,
        dropCountByReason: [:],
        currentDrawableBusy: false
    )

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        var payload: [String: IOSRuntimeTraceValue] = [
            "renderEpoch": .integer(Int64(clamping: renderEpoch)),
            "surfaceRevision": .integer(Int64(clamping: surfaceRevision)),
            "presentationTimestampSource": .string(presentationTimestampSource),
            "displayedCount": .integer(displayedCount),
            "sampledAtMonotonicMs": .double(sampledAtMs),
            "resourceCounters": .object(resourceCounters.tracePayload()),
            "submitCount": .integer(submitCount),
            "presentCount": .integer(presentCount),
            "lastSubmitAtMs": lastSubmitAtMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
            "lastPresentAtMs": lastPresentAtMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
            "submitToPresentP50Ms": submitToPresentP50Milliseconds.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "submitToPresentP95Ms": submitToPresentP95Milliseconds.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "submitToPresentP99Ms": submitToPresentP99Milliseconds.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "displayedFrameDelta": displayedFrameDelta.map(IOSRuntimeTraceValue.integer) ?? .null,
            "mailboxOverwriteCount": .integer(mailboxOverwriteCount),
            "dropCountByReason": .object(dropCountByReason.mapValues(IOSRuntimeTraceValue.integer)),
            "currentDrawableBusy": .bool(currentDrawableBusy),
            "frameIntervalMs": frameIntervalMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
            "frameIntervalSource": .string(presentationTimestampSource),
            "presentTimestampSource": .string("commandBufferCompletion"),
            "latencySampleCount": .integer(Int64(latencySampleCount)),
            "latencyWindowStartMonotonicMs": latencyWindowStartMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "latencyWindowEndMonotonicMs": latencyWindowEndMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "drawablePresentCount": .integer(drawablePresentCount),
            "generatedDrawablePresentCount": .integer(generatedDrawablePresentCount),
            "playoutWindow": playoutWindow.map { .object($0.tracePayload()) } ?? .null,
            "playoutSlotLosses": .array(playoutLosses.map(\.payload)),
            "presentationScheduler": .object(presentationScheduler.tracePayload()),
            "videoPipeline": .object(videoPipeline.tracePayload()),
            "debandingActive": .bool(configuration?.debandingActive ?? false),
            "enhancementOutputWidth": configuration?.enhancementOutputWidth.map {
                .integer(Int64($0))
            } ?? .null,
            "enhancementOutputHeight": configuration?.enhancementOutputHeight.map {
                .integer(Int64($0))
            } ?? .null,
            "lastDrawablePresentAtMs": lastDrawablePresentAtMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "drawableTimestampSource": .string("drawablePresentedTime"),
            "drawablePresentationObserved": .bool(drawableSampleCount > 0),
            "submitToDrawablePresentP50Ms": submitToDrawableP50Ms.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "submitToDrawablePresentP95Ms": submitToDrawableP95Ms.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "submitToDrawablePresentP99Ms": submitToDrawableP99Ms.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "drawableSampleCount": .integer(Int64(drawableSampleCount)),
            "drawableWindowStartMonotonicMs": drawableWindowStartMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "drawableWindowEndMonotonicMs": drawableWindowEndMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
        ]
        if let frameInterpolation {
            payload["frameInterpolation"] = .object(frameInterpolation.tracePayload(lookaheadMs: videoPipeline.additionalHoldMs, sourceFPS: videoPipeline.sourceFPS))
        }
        return payload
    }
}

enum StreamingPresentationLifecycleEvent: Sendable {
    case displayPipelineReady(StreamingPresentationTraceContext)
    case firstFrameAccepted(StreamingPresentationTraceContext)
    case firstFrameSubmitted(StreamingPresentationTraceContext)
    case firstFramePresented(StreamingPresentationTraceContext)
    case displayHealth(
        StreamingPresentationTraceContext,
        StreamingDisplayHealthSnapshot
    )

    var context: StreamingPresentationTraceContext {
        switch self {
        case .displayPipelineReady(let context),
            .firstFrameAccepted(let context),
            .firstFrameSubmitted(let context),
            .firstFramePresented(let context),
            .displayHealth(let context, _):
            context
        }
    }
}

struct StreamingDisplayHealthCoalescer {
    static let interval: Duration = .milliseconds(100)
    private var context: StreamingPresentationTraceContext?
    private var lastDelivered: StreamingDisplayHealthSnapshot?
    private(set) var pending: StreamingDisplayHealthSnapshot?

    mutating func offer(
        context: StreamingPresentationTraceContext,
        snapshot: StreamingDisplayHealthSnapshot
    ) -> StreamingPresentationLifecycleEvent? {
        if self.context != context {
            self.context = context
            lastDelivered = snapshot
            pending = nil
            return .displayHealth(context, snapshot)
        }
        pending = snapshot == lastDelivered ? nil : snapshot
        return nil
    }

    mutating func flush() -> StreamingPresentationLifecycleEvent? {
        guard let context, let pending else { return nil }
        self.pending = nil
        lastDelivered = pending
        return .displayHealth(context, pending)
    }

    mutating func reset() {
        context = nil
        pending = nil
        lastDelivered = nil
    }
}

struct StreamingGpuCompletionTiming: Sendable {
    let completedAtMs: Double
    let slotReleasedAtMs: Double
    let mainActorEnteredAtMs: Double
    let feedbackFinishedAtMs: Double
    let telemetryFinishedAtMs: Double

    func tracePayload(recordedAtMs: Double) -> [String: IOSRuntimeTraceValue] {
        [
            "gpuToSlotReleaseMs": .double(max(0, slotReleasedAtMs - completedAtMs)),
            "gpuToMainActorMs": .double(max(0, mainActorEnteredAtMs - completedAtMs)),
            "frameFeedbackWorkMs": .double(max(0, feedbackFinishedAtMs - mainActorEnteredAtMs)),
            "displayTelemetryWorkMs": .double(max(0, telemetryFinishedAtMs - feedbackFinishedAtMs)),
            "mainActorWorkBeforeTraceMs": .double(max(0, recordedAtMs - mainActorEnteredAtMs)),
            "gpuToTraceRecordMs": .double(max(0, recordedAtMs - completedAtMs)),
        ]
    }
}

struct StreamingFrameIngressTiming: Sendable {
    let receivedAtMs: Double
    let drainScheduledAtMs: Double
    let drainStartedAtMs: Double
    let mainActorEnteredAtMs: Double

    func queueTracePayload() -> [String: IOSRuntimeTraceValue] {
        [
            "ingressQueueMs": .double(max(0, mainActorEnteredAtMs - receivedAtMs)),
            "ingressDrainQueueMs": .double(max(0, drainStartedAtMs - drainScheduledAtMs)),
            "ingressDrainWorkBeforeFrameMs": .double(
                max(0, mainActorEnteredAtMs - drainStartedAtMs)),
        ]
    }

    func tracePayload(acceptedAtMs: Double) -> [String: IOSRuntimeTraceValue] {
        var payload = queueTracePayload()
        payload["frameAcceptWorkMs"] = .double(max(0, acceptedAtMs - mainActorEnteredAtMs))
        return payload
    }
}

func streamingPresentationTracePayload(
    _ payload: [String: IOSRuntimeTraceValue],
    context: StreamingPresentationTraceContext?
) -> [String: IOSRuntimeTraceValue] {
    guard let context else { return payload }
    var contextualPayload = payload
    contextualPayload["attemptId"] = .string(context.attemptID)
    contextualPayload["generation"] = .integer(Int64(clamping: context.generation))
    contextualPayload["peerEpoch"] = .integer(Int64(clamping: context.peerEpoch))
    return contextualPayload
}

func streamingPresentationContextDidChange(
    previous: StreamingPresentationTraceContext?,
    next: StreamingPresentationTraceContext?
) -> Bool {
    previous != next
}

enum StreamingVideoFrameDropReason: String {
    case playoutWindowFull, playoutSourceOrder, playoutExpired, playoutReanchored
    case ingressCoalesced
    case unsupportedBufferType
    case unsupportedPixelFormat
    case textureImportFailed
    case drawableUnavailable
    case encoderUnavailable
    case pipelineUnavailable
}

enum StreamingDecodedFrameStorage: @unchecked Sendable {
    case pixelBuffer(CVPixelBuffer)

    #if targetEnvironment(simulator)
        case simulatorI420(StreamingSimulatorI420Frame)
    #endif

    var compatibilityPath: String? {
        switch self {
        case .pixelBuffer:
            nil
        #if targetEnvironment(simulator)
            case .simulatorI420:
                "simulatorI420Upload"
        #endif
        }
    }
}

#if targetEnvironment(simulator)
    struct StreamingSimulatorI420Frame: @unchecked Sendable {
        // mailbox 强引用 WebRTC buffer，确保异步 GPU 上传前 Y/U/V plane 生命周期有效。
        let buffer: any RTCI420BufferProtocol
    }
#endif

struct StreamingDecodedFrameRef: @unchecked Sendable {
    let identifier: UInt64
    let storage: StreamingDecodedFrameStorage
    let width: Int
    let height: Int
    let rotationDegrees: Int
    let isFullRange: Bool
    let colorConfiguration: StreamingVideoColorConfiguration
    let traceContext: StreamingPresentationTraceContext?
    let frameFeedback: StreamingFrameFeedbackTicket?
    var ingressCredit: StreamingIngressCredit?
    var timing = StreamingVideoFrameTiming()
}

struct StreamingMailboxSubmissionResult {
    let overwroteCandidate: Bool
}

struct StreamingMailboxDrainResult {
    let frame: StreamingDecodedFrameRef?
    let drawableBusy: Bool
}

enum StreamingMailboxRequeuePolicy {
    static func shouldRestoreInflight(hasLatestCandidate: Bool) -> Bool {
        !hasLatestCandidate
    }
}

enum StreamingRenderRetryPolicy {
    static func shouldRequestImmediateTick(
        requeueAsLatest: Bool,
        hasPendingFrame: Bool
    ) -> Bool {
        hasPendingFrame && !requeueAsLatest
    }
}

final class StreamingLatestFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var inflightCurrent: StreamingDecodedFrameRef?
    private var candidates: [StreamingDecodedFrameRef] = []
    private var mailboxOverwriteCount: Int64 = 0
    private var nextIdentifier: UInt64 = 0

    func reset() {
        lock.withLock {
            inflightCurrent = nil
            candidates.forEach { $0.ingressCredit?.finish() }
            candidates.removeAll(keepingCapacity: true)
            mailboxOverwriteCount = 0
        }
    }

    func makeFrame(
        storage: StreamingDecodedFrameStorage,
        width: Int,
        height: Int,
        rotationDegrees: Int,
        isFullRange: Bool,
        traceContext: StreamingPresentationTraceContext?,
        frameFeedback: StreamingFrameFeedbackTicket? = nil
    ) -> StreamingDecodedFrameRef {
        lock.lock()
        nextIdentifier &+= 1
        let identifier = nextIdentifier
        lock.unlock()
        let colorConfiguration: StreamingVideoColorConfiguration
        switch storage {
        case .pixelBuffer(let pixelBuffer):
            colorConfiguration = .init(
                pixelBuffer: pixelBuffer, width: width, height: height, fullRange: isFullRange)
        #if targetEnvironment(simulator)
            case .simulatorI420:
                colorConfiguration = .init(width: width, height: height, fullRange: isFullRange)
        #endif
        }
        return StreamingDecodedFrameRef(
            identifier: identifier,
            storage: storage,
            width: width,
            height: height,
            rotationDegrees: rotationDegrees,
            isFullRange: isFullRange,
            colorConfiguration: colorConfiguration,
            traceContext: traceContext,
            frameFeedback: frameFeedback
        )
    }

    func submit(_ frame: StreamingDecodedFrameRef) -> StreamingMailboxSubmissionResult {
        lock.withLock {
            let overwrite = frame.ingressCredit == nil && !candidates.isEmpty
            if overwrite {
                mailboxOverwriteCount += Int64(candidates.count)
                candidates.forEach { $0.ingressCredit?.finish() }
                candidates.removeAll(keepingCapacity: true)
            }
            candidates.append(frame)
            return .init(overwroteCandidate: overwrite)
        }
    }

    func beginRender() -> StreamingMailboxDrainResult {
        lock.withLock {
            guard inflightCurrent == nil, !candidates.isEmpty else {
                return .init(frame: nil, drawableBusy: inflightCurrent != nil)
            }
            inflightCurrent = candidates.removeFirst()
            return .init(frame: inflightCurrent, drawableBusy: false)
        }
    }

    @discardableResult
    func finishRender(identifier: UInt64, requeueAsLatest: Bool) -> Bool {
        lock.withLock {
            guard let inflightCurrent, inflightCurrent.identifier == identifier else {
                return !candidates.isEmpty
            }
            self.inflightCurrent = nil
            if requeueAsLatest && (candidates.isEmpty || inflightCurrent.ingressCredit != nil) {
                candidates.insert(inflightCurrent, at: 0)
            } else {
                if requeueAsLatest { mailboxOverwriteCount += 1 }
                inflightCurrent.ingressCredit?.finish()
            }
            return !candidates.isEmpty
        }
    }

    var pendingCount: Int { lock.withLock { candidates.count } }
    func hasPendingFrame() -> Bool { pendingCount > 0 }
    func pendingFrameIdentifier() -> UInt64? { lock.withLock { candidates.first?.identifier } }
    func nextOriginalPair() -> (head: UInt64, next: UInt64)? {
        lock.withLock {
            guard candidates.count >= 2 else { return nil }
            return (candidates[0].identifier, candidates[1].identifier)
        }
    }
    func pendingFrame() -> StreamingDecodedFrameRef? { lock.withLock { candidates.first } }

    func queuedFrames() -> [StreamingDecodedFrameRef] { lock.withLock { candidates } }

    func adoptHead(_ credit: StreamingIngressCredit) {
        lock.withLock { if !candidates.isEmpty { candidates[0].ingressCredit = credit } }
    }

    func retireBefore(_ id: UInt64, keeping hasPlan: (UInt64) -> Bool) -> [StreamingDecodedFrameRef] {
        lock.withLock {
            var retired: [StreamingDecodedFrameRef] = []
            candidates.removeAll { frame in
                guard frame.identifier < id, !hasPlan(frame.identifier) else { return false }
                retired.append(frame)
                return true
            }
            retired.forEach { $0.ingressCredit?.finish() }
            return retired
        }
    }

    func keepLatest() {
        lock.withLock {
            while candidates.count > 1 {
                candidates.removeFirst().ingressCredit?.finish()
                mailboxOverwriteCount += 1
            }
        }
    }

    func clearCandidates(resetCounters: Bool = false) {
        lock.withLock {
            candidates.forEach { $0.ingressCredit?.finish() }
            candidates.removeAll(keepingCapacity: true)
            if resetCounters { mailboxOverwriteCount = 0 }
        }
    }

    func retainedFrameCount(including identifier: UInt64?) -> Int {
        lock.withLock {
            let count = (inflightCurrent == nil ? 0 : 1) + candidates.count
            guard let identifier, identifier != inflightCurrent?.identifier,
                !candidates.contains(where: { $0.identifier == identifier })
            else { return count }
            return count + 1
        }
    }

    func snapshotOverwriteCount() -> Int64 {
        lock.lock()
        let count = mailboxOverwriteCount
        lock.unlock()
        return count
    }

    func snapshotDrawableBusy() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return inflightCurrent != nil
    }
}

private struct StreamingLatencySample: Sendable {
    let at: Double
    let ms: Double
}

final class StreamingDisplayTelemetry: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var submitCount: Int64 = 0
    private nonisolated(unsafe) var presentCount: Int64 = 0
    private nonisolated(unsafe) var lastSubmitAtMilliseconds: Double?
    private nonisolated(unsafe) var lastPresentAtMilliseconds: Double?
    private nonisolated(unsafe) var frameInterval = StreamingFrameIntervalEstimator()
    private nonisolated(unsafe) var lastPresentDelta: Int64?
    private nonisolated(unsafe) var mailboxOverwriteCount: Int64 = 0
    private nonisolated(unsafe) var dropCountByReason: [String: Int64] = [:]
    private nonisolated(unsafe) var currentDrawableBusy = false
    private nonisolated(unsafe) var pendingSubmissionAtMilliseconds: [UInt64: Double] = [:]
    private nonisolated(unsafe) var submitToPresentSamples = StreamingBoundedRing<
        StreamingLatencySample
    >(capacity: 240)
    private nonisolated(unsafe) var gpuPercentiles: [Double] = []
    private nonisolated(unsafe) var drawableSamples = StreamingBoundedRing<StreamingLatencySample>(
        capacity: 240)
    private nonisolated(unsafe) var drawablePercentiles: [Double] = []
    private nonisolated(unsafe) var drawablePresentCount: Int64 = 0
    private nonisolated(unsafe) var lastDrawablePresentAtMs: Double?
    private nonisolated(unsafe) var configuration: StreamingDisplayConfiguration?

    private nonisolated(unsafe) var lastPercentileAtMs: Double = 0
    private nonisolated(unsafe) var scopeEpoch: UInt64 = 0
    private nonisolated(unsafe) var surfaceRevision: UInt64 = 0
    private nonisolated(unsafe) var active = true
    private nonisolated(unsafe) var surfaceReady = false
    private nonisolated(unsafe) var acquireAtMs: Double?
    private nonisolated(unsafe) var resourceCounters = StreamingRenderResourceCounters()
    private nonisolated(unsafe) var gpuEpisodeCount: Int64 = 0
    private nonisolated(unsafe) var drawableFrameInterval = StreamingFrameIntervalEstimator()
    private nonisolated(unsafe) var firstDisplayedAtMs: Double?
    private nonisolated(unsafe) var lastDisplayedFrameID: UInt64?
    private nonisolated(unsafe) var generatedDrawablePresentCount: Int64 = 0
    private nonisolated(unsafe) var frameInterpolationTrace: StreamingFrameInterpolationTrace?
    private nonisolated(unsafe) var presentationScheduler =
        StreamingPresentationScheduler.Snapshot()
    private nonisolated(unsafe) var videoPipeline = StreamingVideoPipelineSnapshot()

    private nonisolated(unsafe) var sessionContext: StreamingPresentationTraceContext?
    private nonisolated(unsafe) var playoutBoundary: StreamingPlayoutWindow.Boundary?
    private nonisolated(unsafe) var playoutWindow: StreamingPlayoutWindow?
    private nonisolated(unsafe) var originalAges = StreamingBoundedRing<Double>(capacity: 240)
    private nonisolated(unsafe) var slotLosses = StreamingBoundedRing<StreamingPlayoutLoss>(
        capacity: 120)
    private nonisolated(unsafe) var lastSlotLosses: [StreamingPlayoutLoss] = []

    private func invalidatePlayoutWindowLocked() {
        playoutBoundary = nil
        playoutWindow = nil
        originalAges.removeAll()
    }

    func recordIngressLoss(timestamp: UInt32, reason: StreamingVideoFrameDropReason) {
        lock.withLock {
            dropCountByReason[reason.rawValue, default: 0] += 1
            slotLosses.append(
                .init(sourceID: nil, rtp: timestamp, targetMs: nil, reason: reason.rawValue))
        }
    }

    func recordSlotLoss(
        sourceID: UInt64, targetMs: Double?, reason: String, scope: StreamExecutionScope
    ) {
        lock.withLock {
            guard active, scopeEpoch == scope.renderEpoch, surfaceRevision == scope.surfaceRevision
            else { return }
            slotLosses.append(
                .init(sourceID: sourceID, rtp: nil, targetMs: targetMs, reason: reason))
        }
    }

    @discardableResult
    func reset(preservePeerCounters: Bool = false) -> StreamingDisplayHealthSnapshot {
        lock.lock()
        if !preservePeerCounters { submitCount = 0 }
        configuration = nil
        if !preservePeerCounters { presentCount = 0 }
        lastSubmitAtMilliseconds = nil
        lastPresentAtMilliseconds = nil
        frameInterval = StreamingFrameIntervalEstimator()
        lastPresentDelta = nil
        if !preservePeerCounters {
            mailboxOverwriteCount = 0
            dropCountByReason = [:]
        }
        currentDrawableBusy = false
        pendingSubmissionAtMilliseconds = [:]
        submitToPresentSamples.removeAll()
        gpuPercentiles = []
        drawableSamples.removeAll()
        drawablePercentiles = []
        drawablePresentCount = 0
        lastDrawablePresentAtMs = nil
        lastPercentileAtMs = 0
        gpuEpisodeCount = 0
        drawableFrameInterval = .init()
        firstDisplayedAtMs = nil
        lastDisplayedFrameID = nil
        generatedDrawablePresentCount = 0
        frameInterpolationTrace = nil
        acquireAtMs = nil
        invalidatePlayoutWindowLocked()
        slotLosses.removeAll()
        lastSlotLosses = []
        let result = makeSnapshotLocked()
        lock.unlock()
        return result
    }

    func recordMailboxOverwrite(totalOverwriteCount: Int64) -> StreamingDisplayHealthSnapshot {
        lock.lock()
        mailboxOverwriteCount = totalOverwriteCount
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        return snapshot
    }

    func recordDrop(
        reason: StreamingVideoFrameDropReason,
        count: Int64 = 1
    ) -> StreamingDisplayHealthSnapshot {
        lock.lock()
        dropCountByReason[reason.rawValue, default: 0] += max(count, 1)
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        return snapshot
    }

    func setDrawableBusy(_ busy: Bool) -> StreamingDisplayHealthSnapshot {
        lock.lock()
        currentDrawableBusy = busy
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        return snapshot
    }

    func recordSubmit(
        identifier: UInt64,
        timestampMilliseconds: Double,
        configuration: StreamingDisplayConfiguration? = nil
    ) -> StreamingDisplayHealthSnapshot {
        lock.lock()
        submitCount += 1
        if let configuration { self.configuration = configuration }
        lastSubmitAtMilliseconds = timestampMilliseconds
        pendingSubmissionAtMilliseconds[identifier] = timestampMilliseconds
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        return snapshot
    }

    func recordPresent(
        identifier: UInt64,
        timestampMilliseconds: Double,
        drawableBusy: Bool? = nil
    ) -> (snapshot: StreamingDisplayHealthSnapshot, isFirstPresent: Bool) {
        lock.lock()
        if let drawableBusy { currentDrawableBusy = drawableBusy }
        presentCount += 1
        #if targetEnvironment(simulator)
            if firstDisplayedAtMs == nil { firstDisplayedAtMs = timestampMilliseconds }
            lastDisplayedFrameID = identifier
        #endif
        #if targetEnvironment(simulator)
            lastPresentDelta = 1
        #endif
        frameInterval.observe(timestampMilliseconds)
        lastPresentAtMilliseconds = timestampMilliseconds
        if let submittedAt = pendingSubmissionAtMilliseconds.removeValue(forKey: identifier) {
            let latency = max(0, timestampMilliseconds - submittedAt)
            submitToPresentSamples.append(.init(at: timestampMilliseconds, ms: latency))
            if submitToPresentSamples.count == 1 { gpuPercentiles = [latency] }
        }
        gpuEpisodeCount += 1
        let isFirstPresent = gpuEpisodeCount == 1
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        return (snapshot, isFirstPresent)
    }

    func recordDrawablePresent(
        submittedAt: Double, presentedAt: Double, frameID: UInt64? = nil, targetAtMs: Double? = nil,
        requestedAtMs: Double? = nil, deliveredAtMs: Double? = nil, playoutEpoch: UInt64? = nil
    )
        -> StreamingDisplayHealthSnapshot
    {
        lock.lock()
        defer { lock.unlock() }
        guard presentedAt.isFinite, presentedAt >= submittedAt, submittedAt >= 0 else {
            return makeSnapshotLocked()
        }
        frameInterpolationTrace?.record(
            .displayed(.original, atMs: presentedAt, targetMs: targetAtMs))
        if let requestedAtMs, let targetAtMs, let frameID {
            frameInterpolationTrace?.record(
                .originalPresentation(
                    .init(
                        sourceFrameID: frameID, targetAtMs: targetAtMs,
                        submittedAtMs: submittedAt, presentedAtMs: presentedAt,
                        requestedAtMs: requestedAtMs)))
        }
        drawablePresentCount += 1
        if let playoutEpoch, playoutEpoch != videoPipeline.playoutEpoch {
            invalidatePlayoutWindowLocked()
        } else if let deliveredAtMs, deliveredAtMs.isFinite, deliveredAtMs >= 0,
            deliveredAtMs <= submittedAt {
            originalAges.append(presentedAt - deliveredAtMs)
        }
        lastPresentDelta = 1
        if firstDisplayedAtMs == nil { firstDisplayedAtMs = presentedAt }
        lastDisplayedFrameID = frameID
        lastDrawablePresentAtMs = presentedAt
        drawableSamples.append(.init(at: presentedAt, ms: presentedAt - submittedAt))
        drawableFrameInterval.observe(presentedAt)
        if drawableSamples.count == 1 { drawablePercentiles = [presentedAt - submittedAt] }
        return makeSnapshotLocked()
    }

    func lastRealDrawablePresentation() -> (id: UInt64, atMs: Double)? {
        lock.withLock {
            guard let lastDisplayedFrameID, let lastDrawablePresentAtMs else { return nil }
            return (lastDisplayedFrameID, lastDrawablePresentAtMs)
        }
    }

    func recordFrameInterpolation(
        _ event: StreamingFrameInterpolationTrace.Event, scope: StreamExecutionScope, playoutEpoch: UInt64? = nil
    ) {
        lock.withLock {
            guard active, scopeEpoch == scope.renderEpoch, surfaceRevision == scope.surfaceRevision
            else { return }
            if frameInterpolationTrace == nil { frameInterpolationTrace = .init() }
            frameInterpolationTrace?.record(
                event, atMs: StreamingFrameFeedbackClock.nowMilliseconds)
            if case .presented = event {
                generatedDrawablePresentCount += 1
                if let playoutEpoch, playoutEpoch != videoPipeline.playoutEpoch {
                    invalidatePlayoutWindowLocked()
                }
            }
        }
    }

    func frameInterpolationBudget(workHeight: Int) -> Double {
        lock.withLock {
            frameInterpolationTrace?.expireStaleBudgetSamples(
                atMs: StreamingFrameFeedbackClock.nowMilliseconds)
            return StreamingFrameInterpolationBudget.requiredMilliseconds(
                workHeight: workHeight,
                candidateP95Ms: frameInterpolationTrace?.snapshot.timings[.candidateTotal]?.p95Ms,
                drawableAcquireP95Ms: frameInterpolationTrace?.snapshot.timings[.drawableAcquire]?
                    .p95Ms)
        }
    }

    /// 一次候选完成只取一次锁；成本采样先于诊断写入，保留真实回派等待。
    func recordCandidateCompletion(
        _ cost: StreamingPresentationScheduler.CandidateCost,
        timing: StreamingFrameGenerationTiming?, scope: StreamExecutionScope
    ) {
        lock.withLock {
            guard active, scopeEpoch == scope.renderEpoch, surfaceRevision == scope.surfaceRevision
            else { return }
            if frameInterpolationTrace == nil { frameInterpolationTrace = .init() }
            if let timing {
                if timing.stageTimingsAvailable {
                    frameInterpolationTrace?.record(.timing(.pyramidGPU, timing.pyramidMs))
                    frameInterpolationTrace?.record(.timing(.opticalFlowGPU, timing.opticalFlowMs))
                    frameInterpolationTrace?.record(.timing(.warpGPU, timing.warpMs))
                }
                frameInterpolationTrace?.record(.timing(.totalGPU, timing.totalGPUMs))
                frameInterpolationTrace?.record(.pyramidReused(timing.reusedPyramid))
            }
            frameInterpolationTrace?.record(.timing(.candidateTotal, cost.ms), atMs: cost.atMs)
            frameInterpolationTrace?.record(.timing(.candidateEncode, cost.encodeMs))
            frameInterpolationTrace?.record(.timing(.candidateGpuQueue, cost.gpuQueueMs))
            frameInterpolationTrace?.record(
                .timing(.candidateCompletionDispatch, cost.completionDispatchMs))
        }
    }

    func cancelSubmit(identifier: UInt64) {
        lock.lock()
        pendingSubmissionAtMilliseconds.removeValue(forKey: identifier)
        lock.unlock()
    }

    @discardableResult
    func cancelPendingSubmissions() -> StreamingDisplayHealthSnapshot {
        lock.lock()
        defer { lock.unlock() }
        pendingSubmissionAtMilliseconds.removeAll(keepingCapacity: true)
        currentDrawableBusy = false
        return makeSnapshotLocked()
    }

    private func makeSnapshotLocked() -> StreamingDisplayHealthSnapshot {
        let orderedLatencies = gpuPercentiles
        return StreamingDisplayHealthSnapshot(
            submitCount: submitCount,
            presentCount: presentCount,
            lastSubmitAtMilliseconds: lastSubmitAtMilliseconds,
            lastPresentAtMilliseconds: lastPresentAtMilliseconds,
            submitToPresentP50Milliseconds: percentile(orderedLatencies, percentile: 0.50),
            submitToPresentP95Milliseconds: percentile(orderedLatencies, percentile: 0.95),
            displayedFrameDelta: lastPresentDelta,
            mailboxOverwriteCount: mailboxOverwriteCount,
            dropCountByReason: dropCountByReason,
            currentDrawableBusy: currentDrawableBusy,
            frameIntervalMilliseconds: presentationSource == "drawablePresented"
                ? drawableFrameInterval.intervalMilliseconds : frameInterval.intervalMilliseconds,
            submitToPresentP99Milliseconds: percentile(orderedLatencies, percentile: 0.99),
            configuration: configuration,
            latencySampleCount: submitToPresentSamples.count,
            latencyWindowStartMs: submitToPresentSamples.first?.at,
            latencyWindowEndMs: submitToPresentSamples.last?.at,
            drawablePresentCount: drawablePresentCount,
            lastDrawablePresentAtMs: lastDrawablePresentAtMs,
            submitToDrawableP50Ms: percentile(drawablePercentiles, percentile: 0.50),
            submitToDrawableP95Ms: percentile(drawablePercentiles, percentile: 0.95),
            submitToDrawableP99Ms: percentile(drawablePercentiles, percentile: 0.99),
            drawableSampleCount: drawableSamples.count,
            drawableWindowStartMs: drawableSamples.first?.at,
            drawableWindowEndMs: drawableSamples.last?.at,
            presentationTimestampSource: presentationSource, renderEpoch: scopeEpoch,
            surfaceRevision: surfaceRevision, presentationActive: active,
            surfaceReady: surfaceReady,
            sampledAtMs: StreamingFrameFeedbackClock.nowMilliseconds,
            drawableAcquireStartedAtMs: acquireAtMs,
            oldestInflightAtMs: pendingSubmissionAtMilliseconds.values.min(),
            resourceCounters: resourceCounters,
            firstDisplayedAtMs: firstDisplayedAtMs, lastDisplayedFrameID: lastDisplayedFrameID,
            generatedDrawablePresentCount: generatedDrawablePresentCount,
            playoutWindow: playoutWindow, playoutLosses: lastSlotLosses,
            frameInterpolation: frameInterpolationTrace?.snapshot,
            presentationScheduler: presentationScheduler, videoPipeline: videoPipeline
        )
    }

    private var presentationSource: String {
        #if targetEnvironment(simulator)
            "gpuProxy"
        #else
            "drawablePresented"
        #endif
    }

    func setPresentationScope(
        epoch: UInt64, surfaceRevision: UInt64, active: Bool, surfaceReady: Bool,
        session: StreamingPresentationTraceContext? = nil
    ) {
        lock.withLock {
            if scopeEpoch != epoch || self.surfaceRevision != surfaceRevision || !active
                || sessionContext != session || self.surfaceReady != surfaceReady {
                invalidatePlayoutWindowLocked()
                slotLosses.removeAll()
                lastSlotLosses = []
                frameInterpolationTrace = nil
            }
            sessionContext = session
            scopeEpoch = epoch
            self.surfaceRevision = surfaceRevision
            self.active = active
            self.surfaceReady = surfaceReady
        }
    }

    func setDrawableAcquire(_ startedAt: Double?) { lock.withLock { acquireAtMs = startedAt } }
    func setResources(_ counters: StreamingRenderResourceCounters) {
        lock.withLock { resourceCounters = counters }
    }
    func setPresentationResources(_ snapshot: StreamingPresentationScheduler.Snapshot) {
        lock.withLock { presentationScheduler = snapshot }
    }
    func setPipeline(_ snapshot: StreamingVideoPipelineSnapshot) {
        lock.withLock {
            if videoPipeline.playoutEpoch != snapshot.playoutEpoch { invalidatePlayoutWindowLocked() }
            videoPipeline = snapshot
        }
    }
    func currentSnapshot() -> StreamingDisplayHealthSnapshot {
        lock.withLock { makeSnapshotLocked() }
    }

    func restorePeerCounters(_ snapshot: StreamingDisplayHealthSnapshot) {
        lock.withLock {
            submitCount = max(submitCount, snapshot.submitCount)
            presentCount = max(presentCount, snapshot.presentCount)
        }
    }

    /// 只由 utility DiagnosticsActor 以 1Hz 重算分位数，排序在短锁外完成。
    func snapshot(at now: Double) -> StreamingDisplayHealthSnapshot {
        let batch:
            (
                epoch: UInt64, surface: UInt64, gpu: [StreamingLatencySample],
                drawable: [StreamingLatencySample],
                interpolation: [StreamingFrameInterpolationTrace.Stage: [Double]]?,
                timingRevision: UInt64?, previous: StreamingPlayoutWindow.Boundary?,
                end: StreamingPlayoutWindow.Boundary, hold: Double, ages: [Double]
            )? = lock.withLock {
                guard now - lastPercentileAtMs >= 1_000 || lastPercentileAtMs == 0 else {
                    return nil
                }
                lastPercentileAtMs = now
                let previous = playoutBoundary
                let end = StreamingPlayoutWindow.Boundary(atMs: now, session: sessionContext,
                    renderEpoch: scopeEpoch, surface: surfaceRevision, playoutEpoch: videoPipeline.playoutEpoch,
                    originals: drawablePresentCount, generated: generatedDrawablePresentCount,
                    observable: active && surfaceReady && presentationSource == "drawablePresented")
                playoutBoundary = end
                let ages = originalAges.values()
                originalAges.removeAll()
                lastSlotLosses = slotLosses.values()
                slotLosses.removeAll()
                return (
                    scopeEpoch, surfaceRevision, submitToPresentSamples.values(),
                    drawableSamples.values(),
                    frameInterpolationTrace?.timingSamples(),
                    frameInterpolationTrace?.snapshot.timingRevision, previous, end, videoPipeline.additionalHoldMs, ages
                )
            }
        if let batch {
            let window = StreamingPlayoutWindow(start: batch.previous, end: batch.end,
                lookaheadMs: batch.hold, ages: batch.ages)
            let gpu = batch.gpu.map(\.ms).sorted()
            let drawable = batch.drawable.map(\.ms).sorted()
            let interpolation = batch.interpolation?.compactMapValues {
                StreamingFrameInterpolationTrace.Timing($0)
            }
            lock.withLock {
                if playoutBoundary == batch.end { playoutWindow = window }
                if scopeEpoch == batch.epoch {
                    gpuPercentiles = gpu
                    drawablePercentiles = drawable
                    if surfaceRevision == batch.surface,
                        frameInterpolationTrace?.snapshot.timingRevision == batch.timingRevision,
                        let interpolation
                    {
                        frameInterpolationTrace?.snapshot.timings = interpolation
                    }
                }
            }
        }
        return currentSnapshot()
    }

    private func percentile(_ values: [Double], percentile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let clamped = max(0, min(1, percentile))
        let index = Int(Double(values.count - 1) * clamped)
        return values[index]
    }
}

struct StreamingVertexUniforms: Sendable {
    var scale: SIMD2<Float>
    var padding: SIMD2<Float> = .zero
    var texCoordTransform: simd_float3x3
}

struct StreamingFragmentUniforms: Sendable {
    static let smoothBanding: UInt32 = 1 << 0
    static let ditherOutput: UInt32 = 1 << 1

    var colorMatrix: simd_float3x3
    var colorOffset: SIMD3<Float>
    var pictureFlags: UInt32 = 0
    var effects = SIMD4<Float>(1, 1, 1, 0)
}

/// 入口与 mailbox 共用的源帧额度，交接后一直保留到提交、丢弃或作用域退役。
final class StreamingIngressCredit: @unchecked Sendable {
    private let lock = NSLock()
    private var release: (@Sendable () -> Void)?
    init(_ release: @escaping @Sendable () -> Void) { self.release = release }
    func finish() {
        let callback = lock.withLock {
            defer { release = nil }
            return release
        }
        callback?()
    }
    deinit { finish() }
}

struct StreamingLatestIngressDelivery<Value>: @unchecked Sendable {
    let value: Value
    let replacedCount: Int64
    var credit: StreamingIngressCredit?
}

struct StreamingIngressDrainTicket: Equatable, Sendable {
    let identifier: UInt64
    let scheduledAtMs: Double
}

final class StreamingLatestIngressSlot<Value>: @unchecked Sendable {
    private struct Entry {
        let value: Value
        let timestamp: UInt32
        let deliveredAtMs: Double
    }
    private let lock = NSLock()
    private var pending: [Entry] = []
    private var paired = false
    private var parked = false
    private var transferred = 0
    private var epoch: UInt64 = 0
    private var lastTaken: (rtp: UInt32, at: Double)?
    private var scheduledDrain: StreamingIngressDrainTicket?
    private var nextDrainIdentifier: UInt64 = 0
    private var replacedCount: Int64 = 0

    var pendingCount: Int { lock.withLock { pending.count } }

    @discardableResult
    func setPaired(_ enabled: Bool, adoptingHead: Bool = false) -> StreamingIngressCredit? {
        lock.withLock {
            guard paired != enabled else { return nil }
            paired = enabled
            lastTaken = nil
            if !enabled, let last = pending.last {
                replacedCount += Int64(pending.count - 1)
                pending = [last]
            }
            return enabled && adoptingHead ? reserveCredit() : nil
        }
    }

    func submit(
        _ value: Value, scheduledAtMs: Double = StreamingFrameFeedbackClock.nowMilliseconds,
        timestamp: UInt32 = 0,
        onDiscard: (UInt32, StreamingVideoFrameDropReason) -> Void = { _, _ in }
    ) -> StreamingIngressDrainTicket? {
        var loss: (UInt32, StreamingVideoFrameDropReason)?
        let ticket: StreamingIngressDrainTicket? = lock.withLock {
            let entry = Entry(value: value, timestamp: timestamp, deliveredAtMs: scheduledAtMs)
            if paired {
                // 32位RTP环形排序。短乱序只能插入尚未交给渲染器的区间。
                let late =
                    lastTaken.map {
                        scheduledAtMs - $0.at < 500
                            && (-45_000...0).contains(Int32(bitPattern: timestamp &- $0.rtp))
                    } ?? false
                if late || pending.contains(where: { $0.timestamp == timestamp }) {
                    loss = (timestamp, .playoutSourceOrder)
                    return nil
                }
                if let index = pending.firstIndex(where: { scheduledAtMs - $0.deliveredAtMs >= 500 }
                ) {
                    loss = (pending.remove(at: index).timestamp, .playoutExpired)
                }
                let index = pending.firstIndex { Int32(bitPattern: timestamp &- $0.timestamp) < 0 }
                pending.insert(entry, at: index ?? pending.endIndex)
                if pending.count + transferred > 4 {
                    // 已交接的 A/B 仍由渲染器持有，溢出时保留入口里最新的连续源帧。
                    loss = (pending.removeFirst().timestamp, .playoutWindowFull)
                    parked = false
                }
            } else {
                replacedCount += Int64(pending.count)
                pending = [entry]
            }
            guard scheduledDrain == nil, !parked, !pending.isEmpty else { return nil }
            return makeDrainTicket(scheduledAtMs: scheduledAtMs)
        }
        if let (rtp, reason) = loss { onDiscard(rtp, reason) }
        return ticket
    }

    private func pop() -> StreamingLatestIngressDelivery<Value>? {
        guard !pending.isEmpty else { return nil }
        let entry = pending.removeFirst()
        var credit: StreamingIngressCredit?
        if paired {
            lastTaken = (entry.timestamp, entry.deliveredAtMs)
            credit = reserveCredit()
        }
        defer { replacedCount = 0 }
        return .init(value: entry.value, replacedCount: replacedCount, credit: credit)
    }

    private func reserveCredit() -> StreamingIngressCredit {
        transferred += 1
        let currentEpoch = epoch
        return .init { [weak self] in
            guard let self else { return }
            self.lock.withLock { if self.epoch == currentEpoch { self.transferred -= 1 } }
        }
    }

    func take(_ ticket: StreamingIngressDrainTicket) -> StreamingLatestIngressDelivery<Value>? {
        lock.withLock { scheduledDrain == ticket ? pop() : nil }
    }

    func finishDelivery(
        _ ticket: StreamingIngressDrainTicket,
        scheduledAtMs: Double = StreamingFrameFeedbackClock.nowMilliseconds,
        canContinue: Bool = true
    ) -> StreamingIngressDrainTicket? {
        lock.withLock {
            guard scheduledDrain == ticket else { return nil }
            scheduledDrain = nil
            parked = !canContinue
            guard !parked, !pending.isEmpty else { return nil }
            return makeDrainTicket(scheduledAtMs: scheduledAtMs)
        }
    }

    func resumeIfParked() -> StreamingIngressDrainTicket? {
        lock.withLock {
            guard parked else { return nil }
            parked = false
            guard scheduledDrain == nil, !pending.isEmpty else { return nil }
            return makeDrainTicket(scheduledAtMs: StreamingFrameFeedbackClock.nowMilliseconds)
        }
    }

    func drain(
        _ ticket: StreamingIngressDrainTicket,
        canConsume: () -> Bool = { true },
        consume: (StreamingLatestIngressDelivery<Value>) -> Void
    ) -> StreamingIngressDrainTicket? {
        for _ in 0..<2 {
            guard canConsume(), let delivery = take(ticket) else { break }
            consume(delivery)
        }
        return finishDelivery(ticket, canContinue: canConsume())
    }

    func takePending() -> StreamingLatestIngressDelivery<Value>? {
        lock.withLock {
            guard !paired, !pending.isEmpty else { return nil }
            scheduledDrain = nil
            return pop()
        }
    }

    private func makeDrainTicket(scheduledAtMs: Double) -> StreamingIngressDrainTicket {
        nextDrainIdentifier &+= 1
        let ticket = StreamingIngressDrainTicket(
            identifier: nextDrainIdentifier, scheduledAtMs: scheduledAtMs)
        scheduledDrain = ticket
        return ticket
    }

    func reset() {
        lock.withLock {
            pending.removeAll(keepingCapacity: true)
            scheduledDrain = nil
            parked = false
            lastTaken = nil
            transferred = 0
            epoch &+= 1
            replacedCount = 0
        }
    }
}
