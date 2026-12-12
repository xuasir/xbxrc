import Foundation

/// 媒体时间与交付时间随帧交接；入口合并仅覆盖图像，解码节奏仍完整保留。
struct StreamingVideoFrameTiming: Equatable, Sendable {
    var rtpTimestamp: UInt32 = 0
    var decodeSubmittedAtMs: Double?
    var decodedAtMs: Double?
    var deliveredAtMs: Double = 0
    var acceptedAtMs: Double = 0
    var formatEpoch: UInt64 = 0
    var decodeSequence: UInt64 = 0
    var cadence: StreamingFrameInterpolationCadence.Observation?
    var crop = SIMD4<Float>(0, 0, 1, 1)
}

struct StreamingDisplayClockSnapshot: Equatable, Sendable {
    var epoch: UInt64 = 0
    var sampledAtMs: Double = 0
    var receivedAtMs: Double?
    var nextDisplayAtMs: Double = 0
    var intervalMs: Double = 0
    var sampleCount = 0
    var maximumHz = 60

    var freshnessAtMs: Double { receivedAtMs ?? sampledAtMs }

    func slot(atOrAfter timeMs: Double) -> Double {
        let position = (timeMs - nextDisplayAtMs) / intervalMs
        return nextDisplayAtMs + ceil(position - 1e-7) * intervalMs
    }

    func nearestSlot(to timeMs: Double) -> Double {
        nextDisplayAtMs + ((timeMs - nextDisplayAtMs) / intervalMs).rounded() * intervalMs
    }

    func refreshHz(at nowMs: Double) -> Int {
        guard sampleCount >= 3, intervalMs > 0, intervalMs.isFinite,
            nowMs.isFinite, freshnessAtMs.isFinite, nowMs >= freshnessAtMs,
            nowMs - freshnessAtMs < 250
        else { return 0 }
        return min(maximumHz, Int((1_000 / intervalMs).rounded()))
    }
}

/// DisplayLink 写入固定小快照；逐 tick 保持零任务派发、零图像工作。
final class StreamingDisplayClockBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var value = StreamingDisplayClockSnapshot()
    private var proposedIntervalMs: Double = 0
    private var proposedCount = 0

    func reset(maximumHz: Int) {
        lock.withLock {
            value = .init(epoch: value.epoch &+ 1, maximumHz: maximumHz)
            proposedCount = 0
            proposedIntervalMs = 0
        }
    }

    func observe(timestampMs: Double, targetMs: Double, receivedAtMs: Double? = nil) {
        let interval = targetMs - timestampMs
        let received = receivedAtMs ?? timestampMs
        guard timestampMs.isFinite, targetMs.isFinite, received.isFinite,
            (4...50).contains(interval)
        else { return }
        lock.withLock {
            guard timestampMs > value.sampledAtMs else { return }
            if value.intervalMs > 0, abs(interval - value.intervalMs) < value.intervalMs * 0.08 {
                value.sampleCount = min(8, value.sampleCount + 1)
                proposedCount = 0
            } else {
                if abs(interval - proposedIntervalMs) < interval * 0.08 {
                    proposedCount += 1
                } else {
                    proposedIntervalMs = interval
                    proposedCount = 1
                }
                if proposedCount >= 3 {
                    value.epoch &+= 1
                    value.intervalMs = interval
                    value.sampleCount = 3
                    proposedCount = 0
                }
            }
            value.sampledAtMs = timestampMs
            value.receivedAtMs = received
            value.nextDisplayAtMs = targetMs
        }
    }

    var snapshot: StreamingDisplayClockSnapshot { lock.withLock { value } }
}

/// 活动缓存和已退役GPU票据共享128MiB硬预算，lease释放即归还额度。
final class StreamingSpatialMemoryBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var allocated: Int64 = 0
    let capacity: Int64
    init(capacity: Int64 = 128 * 1_024 * 1_024) { self.capacity = capacity }
    var allocatedBytes: Int64 { lock.withLock { allocated } }

    func reserve(_ bytes: Int64) -> StreamingSpatialMemoryLease? {
        let granted = lock.withLock { () -> Bool in
            guard bytes > 0, bytes <= capacity - allocated else { return false }
            allocated += bytes
            return true
        }
        guard granted else { return nil }
        return StreamingSpatialMemoryLease { [self] in lock.withLock { allocated -= bytes } }
    }
}

final class StreamingSpatialMemoryLease: @unchecked Sendable {
    private let release: @Sendable () -> Void
    init(release: @escaping @Sendable () -> Void) { self.release = release }
    deinit { release() }
}

/// 固定容量、O(1) 写入；排序只在冷启动或250ms采样边界发生。
struct StreamingPipelineCostWindow: Sendable {
    private var values = Array(repeating: 0.0, count: 32)
    private var cursor = 0
    private(set) var count = 0
    private(set) var p95: Double = 0
    private(set) var lastAtMs: Double = 0
    private var refreshedAtMs: Double = 0

    mutating func observe(_ ms: Double, at nowMs: Double, maxGapMs: Double? = nil) {
        guard ms.isFinite, ms >= 0, nowMs.isFinite else { return }
        if let maxGapMs, count > 0, nowMs - lastAtMs > maxGapMs {
            count = 0
            cursor = 0
        }
        values[cursor] = ms
        cursor = (cursor + 1) % values.count
        count = min(values.count, count + 1)
        lastAtMs = nowMs
        if count <= 4 || nowMs - refreshedAtMs >= 250 {
            let ordered = values.prefix(count).sorted()
            p95 = ordered[min(count - 1, Int(ceil(Double(count) * 0.95)) - 1)]
            refreshedAtMs = nowMs
        }
    }

    func estimate(at nowMs: Double, initial: Double, maxAgeMs: Double = 1_000) -> Double {
        isFresh(at: nowMs, maxAgeMs: maxAgeMs) ? p95 : initial
    }

    func isFresh(at nowMs: Double, maxAgeMs: Double = 1_000) -> Bool {
        count > 0 && nowMs >= lastAtMs && nowMs - lastAtMs <= maxAgeMs
    }

    func confirmedEstimate(initial: Double) -> Double { count > 0 ? p95 : initial }
}

/// 质量按完整秒窗降档/恢复；帧 deadline 独立即时生效。
struct StreamingEnhancementGovernor: Sendable {
    enum Denial: String, Sendable {
        case none, thermal, memoryCooldown
    }
    private(set) var level = 0
    private(set) var thermalLevel = 0
    private var windowAtMs: Double = 0
    private var pressureCount = 0
    private var observedCount = 0
    private var pressureWindows = 0
    private var healthyWindows = 0
    private var suppressedUntilMs: Double = 0
    var allowsGeneratedSR: Bool { level == 0 && thermalLevel < 1 }
    var allowsOriginalSR: Bool { thermalLevel < 3 }

    var automaticWorkResolution: MobileFrameInterpolationResolution {
        let effectiveLevel = max(level, thermalLevel >= 1 ? 2 : 0)
        if effectiveLevel >= 3 { return .p540 }
        if effectiveLevel >= 2 { return .p720 }
        return .p1080
    }

    mutating func update(at nowMs: Double, thermalLevel: Int) {
        self.thermalLevel = thermalLevel
        guard windowAtMs > 0 else {
            windowAtMs = nowMs
            return
        }
        guard nowMs - windowAtMs >= 1_000 else { return }
        if observedCount > 0 {
            if pressureCount * 4 >= observedCount {
                pressureWindows += 1
                healthyWindows = 0
                if pressureWindows >= 3, level < 4 {
                    level += 1
                    pressureWindows = 0
                }
            } else if pressureCount == 0 {
                healthyWindows += 1
                pressureWindows = 0
                if healthyWindows >= 5 {
                    level = max(0, level - 1)
                    healthyWindows = 0
                }
            } else {
                pressureWindows = 0
                healthyWindows = 0
            }
        }
        windowAtMs = nowMs
        pressureCount = 0
        observedCount = 0
    }

    mutating func observe(overBudget: Bool) {
        observedCount += 1
        if overBudget { pressureCount += 1 }
    }

    mutating func mayGenerate(at nowMs: Double) -> Bool {
        denial(at: nowMs) == .none
    }

    func denial(at nowMs: Double) -> Denial {
        if thermalLevel >= 2 { return .thermal }
        if nowMs < suppressedUntilMs { return .memoryCooldown }
        return .none
    }

    mutating func recoverAtLowResolution() { level = max(3, level) }

    mutating func memoryPressure(at nowMs: Double) {
        level = max(3, level)
        suppressedUntilMs = nowMs + 3_000
        healthyWindows = 0
    }
}

struct StreamingVideoPipelineSnapshot: Equatable, Sendable {
    var playoutEpoch: UInt64 = 0
    var originalSlotMs: Double?
    var generatedSlotMs: Double?
    var slotSourceID: UInt64?
    var skippedSlotReason: String?
    var phaseAheadReanchorCount: Int64 = 0
    var phaseBehindReanchorCount: Int64 = 0
    var lateOriginalSubmitCount: Int64 = 0
    var formatEpoch: UInt64 = 0
    var displayEpoch: UInt64 = 0
    var budgetEpoch: UInt64 = 0
    var actualRefreshHz = 0
    var confirmedRefreshHz = 0
    var clockSampleCount = 0
    var clockSampleAgeMs: Double?
    var clockPhaseSampleAgeMs: Double?
    var sourceFPS = 0
    var profile = MobileEnhancementLatencyPolicy.balanced
    var resolutionPreference = MobileFrameInterpolationResolution.p720
    var state = "warming"
    var qualityLevel = 0
    var workHeight = 720
    var baselineAgeMs: Double = 0
    var baselineSampleCount = 0
    var baselineFrozenAgeMs: Double = 0
    var additionalHoldMs: Double = 0
    var clientAgeCapMs: Double = 0
    var criticalPathMs: Double = 0
    var originalGpuMs: Double = 0
    var generatedGpuMs: Double = 0
    var candidateMs: Double = 0
    var candidateEstimateMs: Double = 0
    var candidateSampleAgeMs: Double?
    var candidateEvidence = "none"
    var candidateWarmSampleCount = 0
    var candidateEncodeMs: Double = 0
    var candidateGpuQueueMs: Double = 0
    var candidateCompletionDispatchMs: Double = 0
    var admissionReason = "warming"
    var requiredAgeMs: Double = 0
    var admissionCapMs: Double = 0
    var thermalLevel = 0
    var governorReason = "none"
    var candidateCostDiscardCount: Int64 = 0
    var drawableAcquireMs: Double = 0
    var clientAgeMs: Double = 0
    var decodeToDeliveryMs: Double = 0
    var deliveryToAcceptMs: Double = 0
    var originalGpuQueueMs: Double = 0
    var generatedGpuQueueMs: Double = 0
    var deadlineMissCount: Int64 = 0
    var preparedOriginalCount: Int64 = 0
    var preparedGeneratedCount: Int64 = 0
    var preparedDiscardCount: Int64 = 0
    var decodedCount: Int64 = 0
    var deliveredCount: Int64 = 0
    var acceptedCount: Int64 = 0
    var estimatedGpuMsPerSecond: Double = 0
    var spatialAllocatedBytes: Int64 = 0
    var spatialGpuInFlight = 0
    var retiredBudgetPresentCount: Int64 = 0
    var invalidPresentationTimeCount: Int64 = 0
    var retiredScopePresentCount: Int64 = 0

    var stateTitle: String {
        switch state {
        case "active": "运行中"
        case "spatial-only", "source-only": "原帧优先"
        case "display-limited": "刷新率受限"
        case "budget-limited": "预算受限"
        default: "准备中"
        }
    }

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        [
            "playoutEpoch": .integer(Int64(clamping: playoutEpoch)),
            "slotSourceID": slotSourceID.map { .integer(Int64(clamping: $0)) } ?? .null,
            "originalSlotMs": originalSlotMs.map(IOSRuntimeTraceValue.double) ?? .null,
            "generatedSlotMs": generatedSlotMs.map(IOSRuntimeTraceValue.double) ?? .null,
            "skippedSlotReason": skippedSlotReason.map(IOSRuntimeTraceValue.string) ?? .null,
            "phaseAheadReanchorCount": .integer(phaseAheadReanchorCount),
            "phaseBehindReanchorCount": .integer(phaseBehindReanchorCount),
            "lateOriginalSubmitCount": .integer(lateOriginalSubmitCount),
            "fixedLookaheadMs": .double(additionalHoldMs),
            "formatEpoch": .integer(Int64(clamping: formatEpoch)),
            "displayEpoch": .integer(Int64(clamping: displayEpoch)),
            "budgetEpoch": .integer(Int64(clamping: budgetEpoch)),
            "actualRefreshHz": .integer(Int64(actualRefreshHz)),
            "confirmedRefreshHz": .integer(Int64(confirmedRefreshHz)),
            "clockSampleCount": .integer(Int64(clockSampleCount)),
            "clockSampleAgeMs": clockSampleAgeMs.map(IOSRuntimeTraceValue.double) ?? .null,
            "clockPhaseSampleAgeMs": clockPhaseSampleAgeMs.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "transportFPS": .integer(Int64(sourceFPS)),
            "contentCadence": .string("unclassified"),
            "profile": .string(profile.rawValue), "state": .string(state),
            "resolutionPreference": .string(resolutionPreference.traceValue),
            "qualityLevel": .integer(Int64(qualityLevel)),
            "workHeight": .integer(Int64(workHeight)),
            "baselineAgeMs": .double(baselineAgeMs),
            "baselineSampleCount": .integer(Int64(baselineSampleCount)),
            "baselineFrozenAgeMs": .double(baselineFrozenAgeMs),
            "additionalHoldMs": .double(additionalHoldMs),
            "clientAgeCapMs": .double(clientAgeCapMs),
            "criticalPathMs": .double(criticalPathMs),
            "originalGpuMs": .double(originalGpuMs), "generatedGpuMs": .double(generatedGpuMs),
            "candidateMs": .double(candidateMs), "drawableAcquireMs": .double(drawableAcquireMs),
            "candidateEstimateMs": .double(candidateEstimateMs),
            "candidateSampleAgeMs": candidateSampleAgeMs.map(IOSRuntimeTraceValue.double) ?? .null,
            "candidateEvidence": .string(candidateEvidence),
            "candidateWarmSampleCount": .integer(Int64(candidateWarmSampleCount)),
            "candidateEncodeMs": .double(candidateEncodeMs),
            "candidateGpuQueueMs": .double(candidateGpuQueueMs),
            "candidateCompletionDispatchMs": .double(candidateCompletionDispatchMs),
            "admissionReason": .string(admissionReason),
            "requiredAgeMs": .double(requiredAgeMs), "admissionCapMs": .double(admissionCapMs),
            "thermalLevel": .integer(Int64(thermalLevel)),
            "governorReason": .string(governorReason),
            "candidateCostDiscardCount": .integer(candidateCostDiscardCount),
            "clientAgeMs": .double(clientAgeMs),
            "decodeToDeliveryMs": .double(decodeToDeliveryMs),
            "deliveryToAcceptMs": .double(deliveryToAcceptMs),
            "originalGpuQueueMs": .double(originalGpuQueueMs),
            "generatedGpuQueueMs": .double(generatedGpuQueueMs),
            "deadlineMissCount": .integer(deadlineMissCount),
            "preparedOriginalCount": .integer(preparedOriginalCount),
            "preparedGeneratedCount": .integer(preparedGeneratedCount),
            "preparedDiscardCount": .integer(preparedDiscardCount),
            "decodedCount": .integer(decodedCount), "deliveredCount": .integer(deliveredCount),
            "acceptedCount": .integer(acceptedCount),
            "estimatedGpuMsPerSecond": .double(estimatedGpuMsPerSecond),
            "spatialAllocatedBytes": .integer(spatialAllocatedBytes),
            "spatialGpuInFlight": .integer(Int64(spatialGpuInFlight)),
            "retiredBudgetPresentCount": .integer(retiredBudgetPresentCount),
            "invalidPresentationTimeCount": .integer(invalidPresentationTimeCount),
            "retiredScopePresentCount": .integer(retiredScopePresentCount),
        ]
    }
}
