import Foundation
import XCTest
enum IOSRuntimeTraceValue: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case double(Double)
    case bool(Bool)
    case array([IOSRuntimeTraceValue])
    case object([String: IOSRuntimeTraceValue])
    case null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([IOSRuntimeTraceValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: IOSRuntimeTraceValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

struct StreamingBoundedRing<Element: Sendable>: Sendable {
    private var storage: [Element?]
    private var head = 0
    private(set) var count = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: nil, count: max(1, capacity))
    }

    var first: Element? { count > 0 ? storage[head] : nil }
    var last: Element? { count > 0 ? storage[(head + count - 1) % capacity] : nil }

    @discardableResult
    mutating func append(_ value: Element) -> Element? {
        let discarded = count == capacity ? removeFirst() : nil
        storage[(head + count) % capacity] = value
        count += 1
        return discarded
    }

    @discardableResult
    mutating func removeFirst() -> Element? {
        guard count > 0 else { return nil }
        let value = storage[head]
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
        return value
    }

    mutating func removeAll() {
        while count > 0 { removeFirst() }
        head = 0
    }

    func values(maximumCount: Int = .max) -> [Element] {
        (0..<min(count, maximumCount)).compactMap { storage[(head + $0) % capacity] }
    }

    func forEach(maximumCount: Int = .max, _ consume: (Element) -> Void) {
        for index in 0..<min(count, maximumCount) {
            if let value = storage[(head + index) % capacity] { consume(value) }
        }
    }
}



enum StreamingFrameInterpolationMode: String, Sendable, Equatable {
    case fps30To60 = "30to60"
    case fps60To120 = "60to120"

    var isHighFrameRate: Bool { self == .fps60To120 }
    var requiredDisplayRefreshHz: Int { self == .fps60To120 ? 120 : 60 }
    var title: String { self == .fps60To120 ? "60 → 120 FPS" : "30 → 60 FPS" }
}

struct StreamingFrameInterpolationCadence: Sendable {
    enum Reason: String, Sendable {
        case modeLearning, modeChanging, sourceGap, sourceIntervalUnsupported
        case clockDuplicate, clockDiscontinuity, displayRateInsufficient
    }

    struct Observation: Equatable, Sendable {
        var sourceMode: StreamingFrameInterpolationMode?
        var eligibleMode: StreamingFrameInterpolationMode?
        var reason: Reason? = .modeLearning
        var rtpDeltaTicks: UInt32 = 0
        var arrivalIntervalMs: Double?
        var deliveryIrregular = false
        var votes30 = 0
        var votes60 = 0
        var maxDisplayRefreshHz = 0
    }

    private var votes: [StreamingFrameInterpolationMode?] = []
    private var sourceMode: StreamingFrameInterpolationMode?
    private(set) var observation = Observation()

    mutating func observe(
        previous: UInt32, current: UInt32, arrivalIntervalMs: Double, maxDisplayRefreshHz: Int
    ) -> StreamingFrameInterpolationMode? {
        let ticks = current &- previous
        observation = .init(
            sourceMode: sourceMode, rtpDeltaTicks: ticks,
            arrivalIntervalMs: arrivalIntervalMs.isFinite && arrivalIntervalMs >= 0
                ? arrivalIntervalMs : nil,
            maxDisplayRefreshHz: maxDisplayRefreshHz)
        guard ticks > 0 else {
            observation.reason = .clockDuplicate
            updateVotes()
            return nil
        }
        // 32 位回绕差分保留正常小跨度；反向时钟与超过 500ms 的断供重建基线。
        guard ticks <= 45_000 else {
            votes.removeAll(keepingCapacity: true)
            sourceMode = nil
            observation.sourceMode = nil
            observation.reason = .clockDiscontinuity
            return nil
        }
        let candidate: StreamingFrameInterpolationMode?
        if (2_400...3_600).contains(ticks) {
            candidate = .fps30To60
        } else if (1_100...1_900).contains(ticks) {
            candidate = .fps60To120
        } else {
            candidate = nil
        }
        if votes.count == 8 { votes.removeFirst() }
        votes.append(candidate)
        updateVotes()
        if let candidate {
            let count = candidate == .fps30To60 ? observation.votes30 : observation.votes60
            let validCount = observation.votes30 + observation.votes60
            if sourceMode == nil, count >= 3, count * 4 >= validCount * 3 {
                sourceMode = candidate
            } else if sourceMode != candidate, count >= 6 {
                sourceMode = candidate
            }
        } else if observation.votes30 + observation.votes60 == 0 {
            sourceMode = nil
        }
        observation.sourceMode = sourceMode
        let expectedMs = Double(ticks) / 90.0
        let toleranceMs = (sourceMode ?? candidate)?.isHighFrameRate == true ? 11.0 : 18.0
        observation.deliveryIrregular =
            observation.arrivalIntervalMs.map {
                abs($0 - expectedMs) > toleranceMs
            } ?? true

        guard let sourceMode else {
            observation.reason = candidate == nil ? .sourceIntervalUnsupported : .modeLearning
            return nil
        }
        guard candidate == sourceMode else {
            let nominalTicks = sourceMode.isHighFrameRate ? 1_500.0 : 3_000.0
            let multiple = (Double(ticks) / nominalTicks).rounded()
            observation.reason =
                multiple >= 2
                    && abs(Double(ticks) - multiple * nominalTicks) <= nominalTicks * 0.2
                ? .sourceGap : candidate == nil ? .sourceIntervalUnsupported : .modeChanging
            return nil
        }
        guard maxDisplayRefreshHz >= sourceMode.requiredDisplayRefreshHz else {
            observation.reason = .displayRateInsufficient
            return nil
        }
        observation.eligibleMode = sourceMode
        observation.reason = nil
        return sourceMode
    }

    private mutating func updateVotes() {
        observation.votes30 = votes.reduce(0) { $0 + ($1 == .fps30To60 ? 1 : 0) }
        observation.votes60 = votes.reduce(0) { $0 + ($1 == .fps60To120 ? 1 : 0) }
    }
}

enum StreamingFrameInterpolationBudget {
    static let sampleMaxAgeMs = 1_000.0

    static func requiredMilliseconds(
        workHeight: Int, candidateP95Ms: Double?, drawableAcquireP95Ms: Double?
    ) -> Double {
        let initial = workHeight <= 540 ? 2.0 : workHeight <= 720 ? 3.5 : 5.5
        let processing = candidateP95Ms.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? initial
        let acquire = drawableAcquireP95Ms.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0.5
        return processing + acquire + 0.25
    }
}

struct StreamingFrameInterpolationTimeline: Sendable {
    struct Plan: Sendable {
        let sourceID: UInt64
        let mode: StreamingFrameInterpolationMode
        let originalAtMs: Double
        let generatedAtMs: Double
        let intervalMs: Double
        let reanchored: Bool
    }

    private var last: (id: UInt64, targetMs: Double, mode: StreamingFrameInterpolationMode)?

    static func generatedSubmitLeadMs(for mode: StreamingFrameInterpolationMode) -> Double {
        mode.isHighFrameRate ? 1.8 : 2.5
    }

    static func originalSubmitLeadMs(for intervalMs: Double) -> Double {
        min(intervalMs, 20.0)
    }

    mutating func schedule(
        previousID: UInt64, sourceID: UInt64, mode: StreamingFrameInterpolationMode,
        ticks: UInt32, arrivalMs: Double, displayAnchorMs: Double? = nil
    ) -> Plan {
        let interval = Double(ticks) / 90.0
        let earliest = arrivalMs + interval
        let half = interval / 2.0
        let anchor =
            displayAnchorMs.map { phase in
                phase + ceil((earliest - phase) / half) * half
            } ?? earliest
        let predicted = last.flatMap {
            $0.id == previousID && $0.mode == mode ? $0.targetMs + interval : nil
        }
        let upper = arrivalMs + interval * 1.5
        let reanchorTolerance = mode.isHighFrameRate ? 7.0 : 12.0
        let reanchored =
            predicted == nil || abs(predicted! - anchor) > reanchorTolerance || predicted! > upper
        let target =
            reanchored ? min(upper, max(anchor, (last?.targetMs ?? 0) + half)) : predicted!
        last = (sourceID, target, mode)
        return .init(
            sourceID: sourceID, mode: mode, originalAtMs: target,
            generatedAtMs: target - half, intervalMs: interval, reanchored: reanchored)
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(sourceID: UInt64, targetPresentAtMs: Double, mode: StreamingFrameInterpolationMode) {
        self.sourceID = sourceID
        atMs =
            targetPresentAtMs - StreamingFrameInterpolationTimeline.generatedSubmitLeadMs(for: mode)
    }

    func allows(_ candidateID: UInt64?, nowMs: Double) -> Bool {
        candidateID == sourceID && nowMs < atMs
    }
}

struct StreamingFrameInterpolationTrace: Sendable {
    enum Reason: String, Sendable {
        case unsupportedDevice, displayUnavailable, sourceFormat, sourceSize, cadence, processorBusy
        case warmingUp, processorUnavailable, previousOriginalUnavailable, renderBusy
        case deadline, newerOriginal, processorResources, processorError, renderUnavailable
        case scopeChanged, sceneCut
        case historyChanged, budgetInsufficient
    }

    enum Stage: String, Sendable {
        case processingQueue, pyramidGPU, opticalFlowGPU, warpGPU, totalGPU, sourceToReady
        case drawableAcquire, submitToPresent, targetOffset
        case candidateTotal, allDisplayInterval, originalTargetOffset
        case sourceInterval, deliveryInterval
    }

    struct Presentation: Equatable, Sendable {
        static let toleranceMs = 1.0

        let sourceFrameID: UInt64
        let targetAtMs: Double
        let submittedAtMs: Double
        let presentedAtMs: Double

        var offsetMs: Double { presentedAtMs - targetAtMs }
    }

    struct Preparation: Equatable, Sendable {
        enum Stage: String, Sendable {
            case configuration, sourcePixelFormat, metalResources, ready
        }

        let width: Int
        let height: Int
        let workWidth: Int
        let workHeight: Int
        let pixelFormat: UInt32
        var stage = Stage.configuration
        var supportedPixelFormats: [UInt32]?
        var statusCode: Int64?
        var errorDomain: String?

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            var payload: [String: IOSRuntimeTraceValue] = [
                "engine": .string("metalOpticalFlow"),
                "motionSource": .string("nv12PyramidBidirectionalOpticalFlow"),
                "interpolationPhase": .double(0.5),
                "generatedPixelFormat": .string("BGRA"),
                "stage": .string(stage.rawValue),
                "sourceWidth": .integer(Int64(width)),
                "sourceHeight": .integer(Int64(height)),
                "workWidth": .integer(Int64(workWidth)),
                "workHeight": .integer(Int64(workHeight)),
                "sourceFourCC": .string(Self.fourCC(pixelFormat)),
                "sourcePixelFormatCode": .integer(Int64(pixelFormat)),
            ]
            if let supportedPixelFormats {
                payload["supportedSourceFourCCs"] = .array(
                    supportedPixelFormats.prefix(16).map { .string(Self.fourCC($0)) })
            }
            if let statusCode { payload["statusCode"] = .integer(statusCode) }
            if let errorDomain { payload["errorDomain"] = .string(errorDomain) }
            return payload
        }

        private static func fourCC(_ code: UInt32) -> String {
            let bytes = [
                UInt8(truncatingIfNeeded: code >> 24), UInt8(truncatingIfNeeded: code >> 16),
                UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code),
            ]
            guard bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else {
                return String(format: "0x%08X", code)
            }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    enum DisplayKind: String, Sendable { case original, generated }
    struct DisplaySample: Equatable, Sendable {
        let kind: DisplayKind
        let atMs: Double
    }

    struct SourceDescription: Equatable, Sendable {
        let width: Int
        let height: Int
        let workWidth: Int
        let workHeight: Int
        let pixelFormatCode: UInt32
        let rotationDegrees: Int

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            [
                "sourceWidth": .integer(Int64(width)), "sourceHeight": .integer(Int64(height)),
                "workWidth": .integer(Int64(workWidth)), "workHeight": .integer(Int64(workHeight)),
                "sourcePixelFormatCode": .integer(Int64(pixelFormatCode)),
                "rotationDegrees": .integer(Int64(rotationDegrees)),
            ]
        }
    }

    struct Budget: Equatable, Sendable {
        let remainingMs: Double
        let requiredMs: Double
    }

    enum Event: Sendable {
        case pyramidReused(Bool)
        case modeChanged(StreamingFrameInterpolationMode)
        case cadenceObserved(StreamingFrameInterpolationCadence.Observation)
        case cadenceReset
        case sourceChanged(SourceDescription)
        case budgetConsidered(Budget)
        case generatedSuperResolutionDegraded(Bool)
        case displayed(DisplayKind, atMs: Double, targetMs: Double?)
        case processingFailed(code: Int64, domain: String)
        case skipped(Reason)
        case discarded(Reason)
        case attempted, submitted, drawableUnavailable, gpuFailure, missingPresentationTime
        case prepared(Preparation)
        case ready(Double)
        case timing(Stage, Double)
        case presented(Presentation)
    }

    struct Timing: Equatable, Sendable {
        let sampleCount: Int
        let p95Ms: Double
        let p99Ms: Double

        init?(_ samples: [Double]) {
            let ordered = samples.sorted()
            guard !ordered.isEmpty else { return nil }
            sampleCount = ordered.count
            p95Ms = ordered[Int(ceil(Double(ordered.count) * 0.95)) - 1]
            p99Ms = ordered[Int(ceil(Double(ordered.count) * 0.99)) - 1]
        }
    }

    struct Snapshot: Equatable, Sendable {
        var pyramidRebuildCount: Int64 = 0
        var pyramidReuseCount: Int64 = 0
        var activeMode: StreamingFrameInterpolationMode?
        var cadenceObservation: StreamingFrameInterpolationCadence.Observation?
        var cadenceObservationCount: Int64 = 0
        var cadenceEligibleCount: Int64 = 0
        var cadenceRejected: [StreamingFrameInterpolationCadence.Reason: Int64] = [:]
        var deliveryIrregularCount: Int64 = 0
        var currentSource: SourceDescription?
        var sourceChangeCount: Int64 = 0
        var lastBudget: Budget?
        var timingRevision: UInt64 = 0
        var generatedSuperResolutionDegraded = false
        var lastDisplay: DisplaySample?
        var attemptedCount: Int64 = 0
        var readyCount: Int64 = 0
        var submittedCount: Int64 = 0
        var presentedCount: Int64 = 0
        var onTimePresentCount: Int64 = 0
        var drawableUnavailableCount: Int64 = 0
        var gpuFailureCount: Int64 = 0
        var missingPresentationTimeCount: Int64 = 0
        var skipped: [Reason: Int64] = [:]
        var discarded: [Reason: Int64] = [:]
        var timings: [Stage: Timing] = [:]
        var lastPresentation: Presentation?
        var lastPreparation: Preparation?
        var preparationCount: Int64 = 0
        var lastProcessingErrorCode: Int64?
        var lastProcessingErrorDomain: String?

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            func counts(_ values: [Reason: Int64]) -> IOSRuntimeTraceValue {
                .object(
                    Dictionary(
                        uniqueKeysWithValues: values.map { ($0.key.rawValue, .integer($0.value)) }))
            }

            var payload: [String: IOSRuntimeTraceValue] = [
                "engine": .string("metalOpticalFlow"),
                "activeMode": activeMode.map { .string($0.rawValue) } ?? .null,
                "generatedSuperResolutionDegraded": .bool(generatedSuperResolutionDegraded),
                "attemptedCount": .integer(attemptedCount),
                "readyCount": .integer(readyCount),
                "submittedCount": .integer(submittedCount),
                "presentedCount": .integer(presentedCount),
                "onTimePresentCount": .integer(onTimePresentCount),
                "onTimeOfAttemptRatio": attemptedCount > 0
                    ? .double(Double(onTimePresentCount) / Double(attemptedCount)) : .null,
                "drawableUnavailableCount": .integer(drawableUnavailableCount),
                "gpuFailureCount": .integer(gpuFailureCount),
                "missingPresentationTimeCount": .integer(missingPresentationTimeCount),
                "skippedByReason": counts(skipped),
                "discardedBeforeSubmitByReason": counts(discarded),
                "targetSource": .string("boundedRTPSourceTimelineWithDisplayPhase"),
                "pyramidRebuildCount": .integer(pyramidRebuildCount),
                "pyramidReuseCount": .integer(pyramidReuseCount),
                "outputPath": .string("privateTextureLeasePool"),
                "localLookaheadSourceIntervals": .double(1.5),
                "onTimeToleranceMs": .double(Presentation.toleranceMs),
                "timings": .object(
                    Dictionary(
                        uniqueKeysWithValues: timings.map { stage, timing in
                            (
                                stage.rawValue,
                                .object([
                                    "sampleCount": .integer(Int64(timing.sampleCount)),
                                    "p95Ms": .double(timing.p95Ms),
                                    "p99Ms": .double(timing.p99Ms),
                                ])
                            )
                        })),
            ]
            if let lastDisplay {
                payload["lastDisplay"] = .object([
                    "kind": .string(lastDisplay.kind.rawValue),
                    "presentedAtMonotonicMs": .double(lastDisplay.atMs),
                ])
            }
            if let lastPresentation {
                payload["lastPresentation"] = .object([
                    "sourceFrameId": .integer(Int64(clamping: lastPresentation.sourceFrameID)),
                    "targetAtMonotonicMs": .double(lastPresentation.targetAtMs),
                    "submittedAtMonotonicMs": .double(lastPresentation.submittedAtMs),
                    "presentedAtMonotonicMs": .double(lastPresentation.presentedAtMs),
                    "targetOffsetMs": .double(lastPresentation.offsetMs),
                ])
            }
            if let lastProcessingErrorCode, let lastProcessingErrorDomain {
                payload["lastProcessingError"] = .object([
                    "code": .integer(lastProcessingErrorCode),
                    "domain": .string(lastProcessingErrorDomain),
                ])
            }
            if let lastPreparation {
                payload["lastPreparation"] = .object(lastPreparation.tracePayload())
                payload["preparationCount"] = .integer(preparationCount)
            }
            if let currentSource {
                payload["currentSource"] = .object(currentSource.tracePayload())
                payload["sourceChangeCount"] = .integer(sourceChangeCount)
            }
            if let cadenceObservation {
                payload["cadence"] = .object([
                    "observationCount": .integer(cadenceObservationCount),
                    "eligiblePairCount": .integer(cadenceEligibleCount),
                    "rejectedByReason": .object(
                        Dictionary(
                            uniqueKeysWithValues: cadenceRejected.map {
                                ($0.key.rawValue, IOSRuntimeTraceValue.integer($0.value))
                            })),
                    "sourceMode": cadenceObservation.sourceMode.map { .string($0.rawValue) }
                        ?? .null,
                    "eligibleMode": cadenceObservation.eligibleMode.map { .string($0.rawValue) }
                        ?? .null,
                    "lastReason": cadenceObservation.reason.map { .string($0.rawValue) } ?? .null,
                    "rtpDeltaTicks": .integer(Int64(cadenceObservation.rtpDeltaTicks)),
                    "arrivalIntervalMs": cadenceObservation.arrivalIntervalMs.map(
                        IOSRuntimeTraceValue.double)
                        ?? .null,
                    "votes30": .integer(Int64(cadenceObservation.votes30)),
                    "votes60": .integer(Int64(cadenceObservation.votes60)),
                    "maxDisplayRefreshHz": .integer(Int64(cadenceObservation.maxDisplayRefreshHz)),
                    "deliveryIrregularCount": .integer(deliveryIrregularCount),
                ])
            }
            if let lastBudget {
                payload["candidateBudget"] = .object([
                    "remainingMs": .double(lastBudget.remainingMs),
                    "requiredMs": .double(lastBudget.requiredMs),
                ])
            }
            return payload
        }
    }

    var snapshot = Snapshot()
    private var samples: [Stage: StreamingBoundedRing<Double>] = [:]
    private var budgetSampleAtMs: [Stage: Double] = [:]

    mutating func record(_ event: Event, atMs: Double? = nil) {
        switch event {
        case .pyramidReused(let reused):
            if reused { snapshot.pyramidReuseCount += 1 } else { snapshot.pyramidRebuildCount += 1 }
        case .modeChanged(let mode):
            snapshot.activeMode = mode
        case .cadenceObserved(let observation):
            snapshot.cadenceObservation = observation
            snapshot.activeMode = observation.eligibleMode
            snapshot.cadenceObservationCount += 1
            if observation.eligibleMode != nil { snapshot.cadenceEligibleCount += 1 }
            if let reason = observation.reason { snapshot.cadenceRejected[reason, default: 0] += 1 }
            if observation.deliveryIrregular { snapshot.deliveryIrregularCount += 1 }
            if observation.rtpDeltaTicks > 0, observation.rtpDeltaTicks <= 45_000 {
                recordTiming(.sourceInterval, Double(observation.rtpDeltaTicks) / 90.0)
            }
            if let interval = observation.arrivalIntervalMs {
                recordTiming(.deliveryInterval, interval)
            }
        case .cadenceReset:
            snapshot.cadenceObservation = nil
            snapshot.activeMode = nil
            snapshot.lastBudget = nil
        case .sourceChanged(let source):
            snapshot.currentSource = source
            snapshot.sourceChangeCount += 1
        case .budgetConsidered(let budget):
            snapshot.lastBudget = budget
        case .generatedSuperResolutionDegraded(let degraded):
            snapshot.generatedSuperResolutionDegraded = degraded
        case .displayed(let kind, let at, let target):
            recordDisplay(kind, at: at)
            if kind == .original, let target { recordTiming(.originalTargetOffset, at - target) }
        case .processingFailed(let code, let domain):
            snapshot.lastProcessingErrorCode = code
            snapshot.lastProcessingErrorDomain = domain
        case .skipped(let reason): snapshot.skipped[reason, default: 0] += 1
        case .discarded(let reason): snapshot.discarded[reason, default: 0] += 1
        case .attempted: snapshot.attemptedCount += 1
        case .prepared(let result):
            snapshot.preparationCount += 1
            snapshot.lastPreparation = result
            snapshot.timingRevision &+= 1
            // 新工作尺寸使用新的候选成本样本，显示间隔与目标偏差继续保留。
            for stage in [
                Stage.candidateTotal, .sourceToReady, .drawableAcquire,
                .pyramidGPU, .opticalFlowGPU, .warpGPU, .totalGPU,
            ] {
                samples.removeValue(forKey: stage)
                snapshot.timings.removeValue(forKey: stage)
                budgetSampleAtMs.removeValue(forKey: stage)
            }
        case .ready(let ageMs):
            snapshot.readyCount += 1
            recordTiming(.sourceToReady, ageMs)
        case .submitted: snapshot.submittedCount += 1
        case .drawableUnavailable: snapshot.drawableUnavailableCount += 1
        case .gpuFailure: snapshot.gpuFailureCount += 1
        case .missingPresentationTime: snapshot.missingPresentationTimeCount += 1
        case .timing(let stage, let ms):
            recordTiming(stage, ms)
            if stage == .candidateTotal || stage == .drawableAcquire,
                ms.isFinite, ms >= 0, let atMs, atMs.isFinite
            {
                budgetSampleAtMs[stage] = atMs
            }
        case .presented(let sample):
            snapshot.presentedCount += 1
            if abs(sample.offsetMs) <= Presentation.toleranceMs { snapshot.onTimePresentCount += 1 }
            if sample.presentedAtMs >= (snapshot.lastPresentation?.presentedAtMs ?? 0) {
                snapshot.lastPresentation = sample
            }
            recordDisplay(.generated, at: sample.presentedAtMs)
            recordTiming(.submitToPresent, sample.presentedAtMs - sample.submittedAtMs)
            recordTiming(.targetOffset, sample.offsetMs)
        }
    }

    /// 停止产生候选时旧过载样本会过期，下一轮重新采样当前 GPU 与交付条件。
    mutating func expireStaleBudgetSamples(atMs: Double) {
        var expired = false
        for stage in [Stage.candidateTotal, .drawableAcquire] {
            guard let sampledAt = budgetSampleAtMs[stage],
                atMs - sampledAt > StreamingFrameInterpolationBudget.sampleMaxAgeMs
            else { continue }
            budgetSampleAtMs.removeValue(forKey: stage)
            samples.removeValue(forKey: stage)
            snapshot.timings.removeValue(forKey: stage)
            expired = true
        }
        if expired { snapshot.timingRevision &+= 1 }
    }

    private mutating func recordDisplay(_ kind: DisplayKind, at: Double) {
        guard at.isFinite, at > 0 else { return }
        if let last = snapshot.lastDisplay {
            guard at > last.atMs else { return }
            recordTiming(.allDisplayInterval, at - last.atMs)
        }
        snapshot.lastDisplay = .init(kind: kind, atMs: at)
    }

    private mutating func recordTiming(_ stage: Stage, _ ms: Double) {
        guard ms.isFinite, (stage == .targetOffset || stage == .originalTargetOffset) || ms >= 0
        else {
            return
        }
        samples[stage, default: .init(capacity: 120)].append(ms)
    }

    func timingSamples() -> [Stage: [Double]] { samples.mapValues { $0.values() } }
}

@objc(CadenceSmokeTests)
final class CadenceSmokeTests: XCTestCase, @unchecked Sendable {

@objc func testFrameInterpolationCadenceKeepsRTPModeDuringBatchDeliveryAndRefreshChanges() {
        for ticks: UInt32 in [3_000, 1_500] {
            var cadence = StreamingFrameInterpolationCadence()
            var timestamp = UInt32.max - 1_500
            var accepted = 0
            for index in 0..<300 {
                let previous = timestamp
                timestamp &+= ticks
                let interval = index.isMultiple(of: 2) ? 1.0 : Double(ticks) / 45.0 - 1
                if cadence.observe(
                    previous: previous, current: timestamp,
                    arrivalIntervalMs: interval, maxDisplayRefreshHz: 120) != nil
                {
                    accepted += 1
                }
            }
            XCTAssertEqual(accepted, 298)
            XCTAssertTrue(cadence.observation.deliveryIrregular)
            let mode = ticks == 3_000 ? StreamingFrameInterpolationMode.fps30To60 : .fps60To120
            XCTAssertEqual(cadence.observation.sourceMode, mode)
            let previous = timestamp
            timestamp &+= ticks
            let result = cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: 60, maxDisplayRefreshHz: 60)
            XCTAssertEqual(result, ticks == 3_000 ? mode : nil)
            if ticks == 1_500 {
                XCTAssertEqual(cadence.observation.reason, .displayRateInsufficient)
                XCTAssertEqual(
                    cadence.observe(
                        previous: timestamp, current: timestamp &+ ticks,
                        arrivalIntervalMs: 1, maxDisplayRefreshHz: 120), mode)
            }
        }
    }

@objc func testFrameInterpolationCadencePreservesModeAcrossGapsAndConfirmsSustainedSwitch() {
        var cadence = StreamingFrameInterpolationCadence()
        var timestamp: UInt32 = 0
        func advance(_ ticks: UInt32) -> StreamingFrameInterpolationMode? {
            let previous = timestamp
            timestamp &+= ticks
            return cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: Double(ticks) / 90, maxDisplayRefreshHz: 120)
        }
        for _ in 0..<8 { _ = advance(1_500) }
        XCTAssertNil(advance(3_000))
        XCTAssertEqual(cadence.observation.sourceMode, .fps60To120)
        XCTAssertEqual(cadence.observation.reason, .sourceGap)
        XCTAssertEqual(advance(1_500), .fps60To120)
        for _ in 0..<8 { _ = advance(1_500) }
        for _ in 0..<5 { XCTAssertNil(advance(3_000)) }
        XCTAssertEqual(advance(3_000), .fps30To60)
        for _ in 0..<8 { _ = advance(3_000) }
        for _ in 0..<5 { XCTAssertNil(advance(1_500)) }
        XCTAssertEqual(advance(1_500), .fps60To120)
    }

@objc func testFrameInterpolationCadenceRebaselinesDiscontinuityAndPreservesDuplicateHistory() {
        var cadence = StreamingFrameInterpolationCadence()
        var timestamp: UInt32 = UInt32.max - 1_500
        for _ in 0..<3 {
            let previous = timestamp
            timestamp &+= 3_000
            _ = cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: 33, maxDisplayRefreshHz: 60)
        }
        XCTAssertEqual(cadence.observation.sourceMode, .fps30To60)
        XCTAssertNil(
            cadence.observe(
                previous: timestamp, current: timestamp,
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60))
        XCTAssertEqual(cadence.observation.reason, .clockDuplicate)
        XCTAssertEqual(cadence.observation.sourceMode, .fps30To60)
        XCTAssertEqual(
            cadence.observe(
                previous: timestamp, current: timestamp &+ 3_000,
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60), .fps30To60)
        XCTAssertNil(
            cadence.observe(
                previous: timestamp, current: timestamp &- 1,
                arrivalIntervalMs: 33, maxDisplayRefreshHz: 60))
        XCTAssertEqual(cadence.observation.reason, .clockDiscontinuity)
        XCTAssertNil(cadence.observation.sourceMode)
        XCTAssertEqual(cadence.observation.votes30, 0)
    }

@objc func testInterpolationTraceSeparatesSourceHistoryCadenceAndWorkBudget() throws {
        var cadence = StreamingFrameInterpolationCadence()
        var trace = StreamingFrameInterpolationTrace()
        for index in 0..<4 {
            _ = cadence.observe(
                previous: UInt32(index * 3_000), current: UInt32((index + 1) * 3_000),
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60)
            trace.record(.cadenceObserved(cadence.observation))
        }
        trace.record(
            .sourceChanged(
                .init(
                    width: 1_280, height: 720,
                    workWidth: 1_280, workHeight: 720, pixelFormatCode: 875_704_422,
                    rotationDegrees: 0)))
        trace.record(.skipped(.historyChanged))
        XCTAssertEqual(trace.snapshot.activeMode, .fps30To60)
        XCTAssertEqual(trace.snapshot.cadenceObservationCount, 4)
        XCTAssertEqual(trace.snapshot.cadenceEligibleCount, 2)
        XCTAssertEqual(trace.snapshot.cadenceRejected[.modeLearning], 2)
        XCTAssertEqual(trace.snapshot.deliveryIrregularCount, 4)
        XCTAssertEqual(trace.snapshot.currentSource?.height, 720)
        XCTAssertEqual(trace.snapshot.sourceChangeCount, 1)
        XCTAssertEqual(trace.timingSamples()[.deliveryInterval], [1, 1, 1, 1])
        trace.record(.timing(.candidateTotal, 12))
        trace.record(
            .prepared(
                .init(
                    width: 1_920, height: 1_080,
                    workWidth: 1_920, workHeight: 1_080, pixelFormat: 875_704_422)))
        XCTAssertNil(trace.timingSamples()[.candidateTotal])
        XCTAssertEqual(trace.snapshot.timingRevision, 1)
        let required = StreamingFrameInterpolationBudget.requiredMilliseconds(
            workHeight: 1_080, candidateP95Ms: 4, drawableAcquireP95Ms: 2)
        XCTAssertEqual(required, 6.25)
        trace.record(.budgetConsidered(.init(remainingMs: 5, requiredMs: required)))
        trace.record(.skipped(.budgetInsufficient))
        XCTAssertEqual(trace.snapshot.skipped[.budgetInsufficient], 1)
        XCTAssertEqual(trace.snapshot.lastBudget?.remainingMs, 5)
        XCTAssertEqual(trace.snapshot.tracePayload()["sourceChangeCount"], .integer(1))
        XCTAssertNotNil(trace.snapshot.tracePayload()["cadence"])
        XCTAssertNotNil(trace.snapshot.tracePayload()["candidateBudget"])
        trace.record(.timing(.candidateTotal, 20), atMs: 100)
        trace.snapshot.timings[.candidateTotal] = .init([20])
        trace.record(.timing(.drawableAcquire, 2), atMs: 900)
        trace.snapshot.timings[.drawableAcquire] = .init([2])
        trace.expireStaleBudgetSamples(atMs: 1_101)
        XCTAssertNil(trace.timingSamples()[.candidateTotal])
        XCTAssertNil(trace.snapshot.timings[.candidateTotal])
        XCTAssertEqual(trace.snapshot.timings[.drawableAcquire]?.p95Ms, 2)
        XCTAssertEqual(trace.snapshot.timingRevision, 2)
        trace.expireStaleBudgetSamples(atMs: 1_901)
        XCTAssertNil(trace.timingSamples()[.drawableAcquire])
        XCTAssertNil(trace.snapshot.timings[.drawableAcquire])
        XCTAssertEqual(
            StreamingFrameInterpolationBudget.requiredMilliseconds(
                workHeight: 1_080, candidateP95Ms: nil, drawableAcquireP95Ms: nil), 6.25)
        trace.record(.cadenceReset)
        XCTAssertNil(trace.snapshot.activeMode)
        XCTAssertNil(trace.snapshot.cadenceObservation)
        XCTAssertNil(trace.snapshot.lastBudget)
        XCTAssertEqual(trace.snapshot.cadenceObservationCount, 4)
    }

@objc func testInterpolationTimelineUsesDisplayPhaseAndRTPFor30And60() {
        var timeline = StreamingFrameInterpolationTimeline()
        let first = timeline.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 100, displayAnchorMs: 90)
        XCTAssertEqual(first.originalAtMs, 140, accuracy: 0.001)
        XCTAssertEqual(first.generatedAtMs, 123.333333, accuracy: 0.001)
        XCTAssertTrue(first.reanchored)
        let second = timeline.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 135, displayAnchorMs: 123.333333)
        XCTAssertFalse(second.reanchored)
        XCTAssertEqual(second.originalAtMs - first.originalAtMs, 100.0 / 3, accuracy: 0.001)
        XCTAssertEqual(second.generatedAtMs - first.originalAtMs, 50.0 / 3, accuracy: 0.001)
        XCTAssertLessThan(second.originalAtMs - 135, 50)

        // 60->120 模式：前瞻有界在 1.5 * 16.67ms = 25ms 内，中间帧位于 +8.33ms。
        var timeline60 = StreamingFrameInterpolationTimeline()
        let p1 = timeline60.schedule(
            previousID: 10, sourceID: 11, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 200, displayAnchorMs: 195)
        XCTAssertEqual(p1.originalAtMs - p1.generatedAtMs, 25.0 / 3, accuracy: 0.001)
        XCTAssertLessThanOrEqual(p1.originalAtMs - 200, 25.001)
    }

@objc func testInterpolationTraceMeasuresOpticalFlowStagesAndSceneCut() throws {
        var trace = StreamingFrameInterpolationTrace()
        trace.record(.pyramidReused(false))
        trace.record(.pyramidReused(true))
        trace.record(.timing(.pyramidGPU, 0.25))
        trace.record(.timing(.opticalFlowGPU, 0.92))
        trace.record(.timing(.warpGPU, 0.78))
        trace.record(.timing(.totalGPU, 1.95))
        trace.record(.discarded(.sceneCut))
        trace.record(.displayed(.original, atMs: 100, targetMs: 99))
        trace.record(
            .presented(
                .init(
                    sourceFrameID: 2, targetAtMs: 116.667,
                    submittedAtMs: 110, presentedAtMs: 116.667)))
        trace.record(.displayed(.original, atMs: 133.334, targetMs: 133.334))
        XCTAssertEqual(trace.snapshot.pyramidRebuildCount, 1)
        XCTAssertEqual(trace.snapshot.pyramidReuseCount, 1)
        XCTAssertEqual(trace.snapshot.discarded[.sceneCut], 1)
        XCTAssertEqual(trace.snapshot.onTimePresentCount, 1)
        let samples = trace.timingSamples()
        XCTAssertEqual(samples[.totalGPU], [1.95])
        XCTAssertEqual(try XCTUnwrap(samples[.allDisplayInterval]?.last), 16.667, accuracy: 0.001)
    }

@objc func testFrameInterpolationRejectsNewerCandidatesAndExpiredWork() {
        let deadline30 = StreamingFrameInterpolationDeadline(
            sourceID: 5, targetPresentAtMs: 117, mode: .fps30To60)
        XCTAssertTrue(deadline30.allows(5, nowMs: 114))
        XCTAssertFalse(deadline30.allows(6, nowMs: 114))
        XCTAssertFalse(deadline30.allows(nil, nowMs: 114))
        XCTAssertFalse(deadline30.allows(5, nowMs: 114.6))

        let deadline60 = StreamingFrameInterpolationDeadline(
            sourceID: 8, targetPresentAtMs: 200, mode: .fps60To120)
        XCTAssertTrue(deadline60.allows(8, nowMs: 198))
        XCTAssertFalse(deadline60.allows(8, nowMs: 198.3))
    }

}

let suite = XCTestSuite(forTestCaseClass: CadenceSmokeTests.self)
suite.run()
guard let run = suite.testRun, run.executionCount == 7, run.hasSucceeded else { exit(1) }
print("PRODUCTION_LOGIC_SMOKE_PASS tests=7")
