import CoreVideo
import Foundation

#if !targetEnvironment(simulator)
    import CoreMedia
    @preconcurrency import VideoToolbox
#endif

struct StreamingFrameInterpolationCadence {
    private var matchingIntervals = 0

    mutating func observe(previous: UInt32, current: UInt32, arrivalIntervalMs: Double) -> Bool {
        let ticks = current &- previous
        // 视频 RTP 时钟为 90 kHz。连续三段接近 30 FPS，避开 60 FPS 的偶发缺帧。
        guard (2_700...3_300).contains(ticks),
            abs(arrivalIntervalMs - Double(ticks) / 90) <= 12
        else {
            matchingIntervals = 0
            return false
        }
        matchingIntervals = min(3, matchingIntervals + 1)
        return matchingIntervals == 3
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(sourceID: UInt64, arrivalMs: Double) {
        self.sourceID = sourceID
        atMs = arrivalMs + 14
    }

    func allows(_ candidateID: UInt64?, nowMs: Double) -> Bool {
        candidateID == sourceID && nowMs < atMs
    }
}

final class StreamingFrameInterpolator: Sendable {
    #if targetEnvironment(simulator)
        static let isSupported = false
    #else
        static let isSupported = VTLowLatencyFrameInterpolationConfiguration.isSupported
        static let displayInterval = 1.0 / 60

        struct Generated: Sendable {
            let followingFrame: StreamingDecodedFrameRef
            let previousID: UInt64
            let storage: StreamingDecodedFrameStorage
            let attempt: Attempt
        }

        struct Attempt: Sendable {
            let scope: StreamExecutionScope
            let deadline: StreamingFrameInterpolationDeadline
            let arrivalMs: Double
            let enqueuedAtMs: Double
            let targetPresentAtMs: Double
        }

        private struct Format: Equatable, Sendable {
            let width: Int
            let height: Int
            let pixelFormat: OSType
        }

        private struct Source: Sendable {
            let frame: StreamingDecodedFrameRef
            let format: Format
            let timestamp: UInt32
            let arrivalMs: Double
        }

        private struct Pending {
            let followingFrame: StreamingDecodedFrameRef
            let previousID: UInt64
            let attempt: Attempt
            var storage: StreamingDecodedFrameStorage?
        }

        private struct Session {
            let processor: VTFrameProcessor
            let pool: CVPixelBufferPool
            let allocationLimit: CFDictionary
        }

        private let renderQueue: DispatchQueue
        private let telemetry: StreamingDisplayTelemetry
        private let processingQueue = DispatchQueue(
            label: "xbxrc.ios.streaming.frameInterpolate", qos: .userInitiated)
        // 首帧等待与候选历史归 RenderQueue，模型和缓冲池归 processingQueue。
        private nonisolated(unsafe) var previous: Source?
        private nonisolated(unsafe) var cadence = StreamingFrameInterpolationCadence()
        private nonisolated(unsafe) var pending: Pending?
        private nonisolated(unsafe) var requestedFormat: Format?
        private nonisolated(unsafe) var ready = false
        private nonisolated(unsafe) var working = false
        private nonisolated(unsafe) var revision: UInt64 = 0
        private nonisolated(unsafe) var session: Session?

        init(renderQueue: DispatchQueue, telemetry: StreamingDisplayTelemetry) {
            self.renderQueue = renderQueue
            self.telemetry = telemetry
        }

        func reset() {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            previous = nil
            cadence = .init()
            discardPending(.scopeChanged)
            revision &+= 1
            ready = false
            if requestedFormat != nil {
                requestedFormat = nil
                processingQueue.async { [self] in endSession() }
            }
        }

        func offer(
            _ frame: StreamingDecodedFrameRef, timestamp: UInt32, arrivalMs: Double,
            scope: StreamExecutionScope, lastPresented: (id: UInt64, atMs: Double)?,
            canDeferPresentation: Bool,
            wake: @escaping @Sendable () -> Void
        ) {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            if let pending {
                discardPending(arrivalMs >= pending.attempt.deadline.atMs ? .deadline : .newerOriginal)
            }
            guard case .pixelBuffer(let buffer) = frame.storage,
                CVPixelBufferGetIOSurface(buffer) != nil
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.skipped(.sourceFormat), scope: scope)
                return
            }
            let format = Format(
                width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                pixelFormat: CVPixelBufferGetPixelFormatType(buffer))
            let current = Source(frame: frame, format: format, timestamp: timestamp, arrivalMs: arrivalMs)
            let before = previous
            previous = current
            guard let before, before.format == format,
                before.frame.rotationDegrees == frame.rotationDegrees,
                before.frame.width == frame.width, before.frame.height == frame.height,
                before.frame.colorConfiguration == frame.colorConfiguration
            else {
                cadence = .init()
                telemetry.recordFrameInterpolation(.skipped(.cadence), scope: scope)
                return
            }
            guard cadence.observe(
                previous: before.timestamp, current: timestamp, arrivalIntervalMs: arrivalMs - before.arrivalMs)
            else {
                telemetry.recordFrameInterpolation(.skipped(.cadence), scope: scope)
                return
            }
            guard !working else {
                telemetry.recordFrameInterpolation(.skipped(.processorBusy), scope: scope)
                return
            }
            if requestedFormat != format {
                telemetry.recordFrameInterpolation(.skipped(.warmingUp), scope: scope)
                prepare(format, scope: scope)
                return
            }
            guard ready else {
                telemetry.recordFrameInterpolation(.skipped(.processorUnavailable), scope: scope)
                return
            }
            guard let lastPresented, lastPresented.id == before.frame.identifier else {
                telemetry.recordFrameInterpolation(.skipped(.previousOriginalUnavailable), scope: scope)
                return
            }
            guard canDeferPresentation else {
                telemetry.recordFrameInterpolation(.skipped(.renderBusy), scope: scope)
                return
            }
            let deadline = StreamingFrameInterpolationDeadline(sourceID: frame.identifier, arrivalMs: arrivalMs)
            let enqueuedAt = StreamingFrameFeedbackClock.nowMilliseconds
            let remaining = deadline.atMs - enqueuedAt
            guard remaining > 0 else {
                telemetry.recordFrameInterpolation(.skipped(.deadline), scope: scope)
                return
            }
            let attempt = Attempt(
                scope: scope, deadline: deadline, arrivalMs: arrivalMs, enqueuedAtMs: enqueuedAt,
                targetPresentAtMs: lastPresented.atMs + Self.displayInterval * 1_000)
            pending = .init(followingFrame: frame, previousID: before.frame.identifier, attempt: attempt)
            working = true
            telemetry.recordFrameInterpolation(.attempted, scope: scope)
            processingQueue.async { [self] in
                process(previous: before, current: current, attempt: attempt, wake: wake)
            }
            renderQueue.asyncAfter(
                deadline: .now() + .nanoseconds(Int(remaining * 1_000_000)), execute: wake)
        }

        func isWaiting(for frameID: UInt64?) -> Bool {
            guard let pending else { return false }
            return pending.storage == nil
                && pending.attempt.deadline.allows(frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
        }

        func readyAttempt(for frameID: UInt64?) -> Attempt? {
            guard let pending, pending.storage != nil, pending.attempt.deadline.sourceID == frameID
            else { return nil }
            return pending.attempt
        }

        func discardPending(_ reason: StreamingFrameInterpolationTrace.Reason) {
            guard let pending else { return }
            self.pending = nil
            telemetry.recordFrameInterpolation(.discarded(reason), scope: pending.attempt.scope)
        }

        func takeGenerated(for frameID: UInt64?) -> Generated? {
            guard let pending else { return nil }
            guard pending.attempt.deadline.sourceID == frameID else {
                discardPending(.newerOriginal)
                return nil
            }
            guard let storage = pending.storage,
                pending.attempt.deadline.allows(frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
            else {
                discardPending(.deadline)
                return nil
            }
            self.pending = nil
            return .init(
                followingFrame: pending.followingFrame, previousID: pending.previousID,
                storage: storage, attempt: pending.attempt)
        }

        private func prepare(_ format: Format, scope: StreamExecutionScope) {
            requestedFormat = format
            ready = false
            working = true
            let revision = revision
            processingQueue.async { [self] in
                endSession()
                let result = makeSession(for: format)
                session = result.session
                let preparation = result.preparation
                if let context = scope.presentation {
                    var payload = preparation.tracePayload()
                    payload["renderEpoch"] = .integer(Int64(clamping: scope.renderEpoch))
                    payload["surfaceRevision"] = .integer(Int64(clamping: scope.surfaceRevision))
                    payload["videoGeneration"] = .integer(Int64(clamping: context.videoGeneration))
                    IOSRuntimeTrace.state(
                        domain: "ios-streaming", event: "frameInterpolationPreparation",
                        payload: streamingPresentationTracePayload(payload, context: context),
                        dimension: .presentation, importance: .key, operationID: context.attemptID)
                }
                let available = session != nil
                renderQueue.async { [self] in
                    working = false
                    guard self.revision == revision else { return }
                    ready = available
                    telemetry.recordFrameInterpolation(.prepared(preparation), scope: scope)
                }
            }
        }

        private func makeSession(for format: Format)
            -> (session: Session?, preparation: StreamingFrameInterpolationTrace.Preparation)
        {
            var preparation = StreamingFrameInterpolationTrace.Preparation(
                width: format.width, height: format.height, pixelFormat: format.pixelFormat)
            #if compiler(>=6.4)
                if #available(iOS 27, macOS 27, *) {
                    preparation.maximumDimension = VTLowLatencyFrameInterpolationConfiguration
                        .maximumDimension(forSpatialScaleFactor: 1)
                    preparation.maximumPixelCount = VTLowLatencyFrameInterpolationConfiguration
                        .maximumPixelCount(forSpatialScaleFactor: 1)
                }
            #endif
            guard let configuration = VTLowLatencyFrameInterpolationConfiguration(
                frameWidth: format.width, frameHeight: format.height, numberOfInterpolatedFrames: 1)
            else { return (nil, preparation) }
            preparation.stage = .sourcePixelFormat
            let supportedFormats = configuration.supportedPixelFormats
            preparation.supportedPixelFormats = supportedFormats
            guard supportedFormats.contains(format.pixelFormat) else { return (nil, preparation) }

            let output: [String: any Sendable] = [
                kCVPixelBufferWidthKey as String: format.width,
                kCVPixelBufferHeightKey as String: format.height,
                kCVPixelBufferPixelFormatTypeKey as String: format.pixelFormat,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            ]
            preparation.stage = .destinationAttributes
            var attributes: CFDictionary?
            let resolveStatus = CVPixelBufferCreateResolvedAttributesDictionary(
                kCFAllocatorDefault, [configuration.destinationPixelBufferAttributes, output] as CFArray,
                &attributes)
            guard resolveStatus == kCVReturnSuccess, let attributes else {
                preparation.statusCode = Int64(resolveStatus)
                preparation.errorDomain = "CVReturn"
                return (nil, preparation)
            }

            preparation.stage = .pixelBufferPool
            var pool: CVPixelBufferPool?
            let poolStatus = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool)
            guard poolStatus == kCVReturnSuccess, let pool else {
                preparation.statusCode = Int64(poolStatus)
                preparation.errorDomain = "CVReturn"
                return (nil, preparation)
            }

            preparation.stage = .startSession
            let processor = VTFrameProcessor()
            do {
                try processor.startSession(configuration: configuration)
            } catch {
                let nsError = error as NSError
                preparation.statusCode = Int64(nsError.code)
                preparation.errorDomain = nsError.domain
                return (nil, preparation)
            }
            preparation.stage = .ready
            let allocationLimit = [kCVPixelBufferPoolAllocationThresholdKey as String: 2] as CFDictionary
            return (.init(processor: processor, pool: pool, allocationLimit: allocationLimit), preparation)
        }

        private func endSession() {
            session?.processor.endSession()
            session = nil
        }

        private func process(
            previous: Source, current: Source, attempt: Attempt, wake: @escaping @Sendable () -> Void
        ) {
            let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
            telemetry.recordFrameInterpolation(
                .timing(.vtQueue, startedAt - attempt.enqueuedAtMs), scope: attempt.scope)
            guard startedAt < attempt.deadline.atMs else {
                finish(attempt, storage: nil, failure: .deadline, wake: wake)
                return
            }
            guard let session,
                case .pixelBuffer(let previousBuffer) = previous.frame.storage,
                case .pixelBuffer(let currentBuffer) = current.frame.storage
            else {
                finish(attempt, storage: nil, failure: .vtResources, wake: wake)
                return
            }
            let previousTime = CMTime(seconds: previous.arrivalMs / 1_000, preferredTimescale: 90_000)
            let currentTime = CMTime(seconds: current.arrivalMs / 1_000, preferredTimescale: 90_000)
            let midpoint = CMTimeMultiplyByRatio(previousTime + currentTime, multiplier: 1, divisor: 2)
            var output: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
                kCFAllocatorDefault, session.pool, session.allocationLimit, &output) == kCVReturnSuccess,
                let output,
                let before = VTFrameProcessorFrame(buffer: previousBuffer, presentationTimeStamp: previousTime),
                let after = VTFrameProcessorFrame(buffer: currentBuffer, presentationTimeStamp: currentTime),
                let generated = VTFrameProcessorFrame(buffer: output, presentationTimeStamp: midpoint),
                let parameters = VTLowLatencyFrameInterpolationParameters(
                    sourceFrame: after, previousFrame: before,
                    interpolationPhase: [0.5], destinationFrames: [generated])
            else {
                finish(attempt, storage: nil, failure: .vtResources, wake: wake)
                return
            }
            let storage = StreamingDecodedFrameStorage.pixelBuffer(output)
            let vtStartedAt = StreamingFrameFeedbackClock.nowMilliseconds
            session.processor.process(parameters: parameters) { [self, storage] _, error in
                let vtElapsed = StreamingFrameFeedbackClock.nowMilliseconds - vtStartedAt
                telemetry.recordFrameInterpolation(
                    .timing(.vtProcessing, vtElapsed), scope: attempt.scope)
                finish(attempt, storage: error == nil ? storage : nil, failure: .vtError, wake: wake)
            }
        }

        private func finish(
            _ attempt: Attempt, storage: StreamingDecodedFrameStorage?,
            failure: StreamingFrameInterpolationTrace.Reason, wake: @escaping @Sendable () -> Void
        ) {
            renderQueue.async { [self] in
                working = false
                let id = attempt.deadline.sourceID
                guard pending?.attempt.deadline.sourceID == id else { return }
                let now = StreamingFrameFeedbackClock.nowMilliseconds
                if now >= attempt.deadline.atMs {
                    discardPending(.deadline)
                } else if let storage {
                    pending?.storage = storage
                    telemetry.recordFrameInterpolation(.ready(now - attempt.arrivalMs), scope: attempt.scope)
                } else {
                    discardPending(failure)
                }
                wake()
            }
        }
    #endif
}
