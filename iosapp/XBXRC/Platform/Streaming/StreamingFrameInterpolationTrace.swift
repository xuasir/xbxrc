import Foundation

enum StreamingFrameInterpolationMode: String, Sendable, Equatable {
    case fps30To60 = "30to60"
    case fps60To120 = "60to120"

    var isHighFrameRate: Bool { self == .fps60To120 }
    var requiredDisplayRefreshHz: Int { self == .fps60To120 ? 120 : 60 }
    var title: String { self == .fps60To120 ? "60 → 120 FPS" : "30 → 60 FPS" }
}

struct StreamingFrameInterpolationTrace: Sendable {
    enum Reason: String, Sendable {
        case unsupportedDevice, displayUnavailable, sourceFormat, sourceSize, cadence, processorBusy
        case warmingUp, processorUnavailable, previousOriginalUnavailable, renderBusy
        case deadline, newerOriginal, processorResources, processorError, renderUnavailable
        case scopeChanged, sceneCut
        case historyChanged, budgetInsufficient
        case previousOriginalIdentityMismatch, previousOriginalTargetUnordered
        case previousOriginalRequestUnordered
        case originalSubmissionProtected
        case displayClockChanged, latencyBudget, thermalPressure
        case candidateRetired
    }

    enum Stage: String, Sendable {
        case processingQueue, pyramidGPU, opticalFlowGPU, warpGPU, totalGPU, sourceToReady
        case drawableAcquire, submitToPresent, targetOffset
        case candidateTotal, allDisplayInterval, originalTargetOffset
        case sourceInterval, deliveryInterval
        case candidateEncode, candidateGpuQueue, candidateCompletionDispatch
    }

    struct Presentation: Equatable, Sendable {
        static let toleranceMs = 1.0

        let sourceFrameID: UInt64
        let targetAtMs: Double
        let submittedAtMs: Double
        let presentedAtMs: Double
        var requestedAtMs: Double? = nil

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
        case pairingChecked(StreamingFrameInterpolationPairing)
        case presentationClock(advanceMs: Double, sampleCount: Int)
        case originalPresentation(Presentation)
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
        var lastPairing: StreamingFrameInterpolationPairing?
        var presentationAdvanceMs: Double = 0
        var presentationClockSampleCount = 0
        var lastOriginalPresentation: Presentation?

        func tracePayload(lookaheadMs: Double = 0, sourceFPS: Int = 0) -> [String: IOSRuntimeTraceValue] {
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
                "localLookaheadSourceIntervals": .double(lookaheadMs * Double(sourceFPS) / 1_000),
                "fixedLookaheadMs": .double(lookaheadMs),
                "onTimeToleranceMs": .double(Presentation.toleranceMs),
                "estimatedRequestToPresentDelayMs": .double(presentationAdvanceMs),
                "presentationClockSampleCount": .integer(Int64(presentationClockSampleCount)),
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
                    "requestedAtMonotonicMs": lastPresentation.requestedAtMs.map(
                        IOSRuntimeTraceValue.double) ?? .null,
                ])
            }
            if let lastPairing {
                payload["lastPairing"] = .object([
                    "previousSourceFrameId": .integer(Int64(clamping: lastPairing.previousID)),
                    "submittedOriginalFrameId": lastPairing.submitted.map {
                        .integer(Int64(clamping: $0.id))
                    } ?? .null,
                    "submittedOriginalTargetMs": lastPairing.submitted.map {
                        .double($0.targetMs)
                    } ?? .null,
                    "generatedTargetMs": .double(lastPairing.generatedTargetMs),
                    "submittedOriginalRequestedMs": lastPairing.submitted.map {
                        .double($0.requestedMs)
                    } ?? .null,
                    "generatedRequestedMs": lastPairing.generatedRequestedMs.map(
                        IOSRuntimeTraceValue.double) ?? .null,
                    "rejection": lastPairing.rejection.map { .string($0.rawValue) } ?? .null,
                ])
            }
            if let sample = lastOriginalPresentation {
                payload["lastOriginalPresentation"] = .object([
                    "sourceFrameId": .integer(Int64(clamping: sample.sourceFrameID)),
                    "targetAtMonotonicMs": .double(sample.targetAtMs),
                    "requestedAtMonotonicMs": sample.requestedAtMs.map(
                        IOSRuntimeTraceValue.double) ?? .null,
                    "submittedAtMonotonicMs": .double(sample.submittedAtMs),
                    "presentedAtMonotonicMs": .double(sample.presentedAtMs),
                    "targetOffsetMs": .double(sample.offsetMs),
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
        case .pairingChecked(let pairing):
            snapshot.lastPairing = pairing
        case .presentationClock(let advance, let count):
            snapshot.presentationAdvanceMs = advance
            snapshot.presentationClockSampleCount = count
        case .originalPresentation(let sample):
            snapshot.lastOriginalPresentation = sample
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
                .candidateEncode, .candidateGpuQueue, .candidateCompletionDispatch,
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
