import Foundation
import QuartzCore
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

struct StreamingPresentationTraceContext: Equatable, Sendable {
    let attemptID: String
    let generation: UInt64
    let peerEpoch: UInt64
    var videoGeneration: UInt64 = 0
}

struct StreamExecutionScope: Equatable, Sendable {
    var presentation: StreamingPresentationTraceContext?
    var inputEpoch: UInt64 = 0
    var renderEpoch: UInt64 = 0
    var surfaceRevision: UInt64 = 0
    var configurationRevision: UInt64 = 0
}

enum StreamingFrameFeedbackClock {
    static var nowMilliseconds: Double { CACurrentMediaTime() * 1_000 }
}

struct StreamingRenderResourceCounters: Equatable, Sendable {
    var pipelineLoadCount: Int64 = 0
    var pipelineCreateCount: Int64 = 0
    var textureImportCount: Int64 = 0
    var sameFrameTextureReuseCount: Int64 = 0
    var intermediateTextureCreateCount: Int64 = 0
    var uniformBuildCount: Int64 = 0
    var renderPassDescriptorCreateCount: Int64 = 2
    var cacheResetCount: Int64 = 0
    var cacheTrimCount: Int64 = 0
    var applicationHeldFrameCount: Int64 = 0
    var activeGpuTextureBytes: Int64 = 0

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        [
            "pipelineLoadCount": .integer(pipelineLoadCount),
            "pipelineCreateCount": .integer(pipelineCreateCount),
            "textureImportCount": .integer(textureImportCount),
            "sameFrameTextureReuseCount": .integer(sameFrameTextureReuseCount),
            "intermediateTextureCreateCount": .integer(intermediateTextureCreateCount),
            "uniformBuildCount": .integer(uniformBuildCount),
            "renderPassDescriptorCreateCount": .integer(renderPassDescriptorCreateCount),
            "cacheResetCount": .integer(cacheResetCount),
            "cacheTrimCount": .integer(cacheTrimCount),
            "applicationHeldFrameCount": .integer(applicationHeldFrameCount),
            "activeGpuTextureBytes": .integer(activeGpuTextureBytes),
        ]
    }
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

/// 启动预算使用候选实际完成与 drawable 获取耗时；首次采样按工作尺寸保守估算。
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

    mutating func observe(_ ms: Double, at nowMs: Double) {
        guard ms.isFinite, ms >= 0, nowMs.isFinite else { return }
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
        case none, thermal, memoryCooldown, sourceOnly, probeCooldown
    }
    private(set) var level = 0
    private(set) var thermalLevel = 0
    private var windowAtMs: Double = 0
    private var pressureCount = 0
    private var observedCount = 0
    private var pressureWindows = 0
    private var healthyWindows = 0
    private var suppressedUntilMs: Double = 0
    private var nextProbeAtMs: Double = 0
    private var probeUntilMs: Double = 0
    private var probeRemaining = 0
    private var healthyWarmProbes = 0
    private var levelChangedAtMs: Double = 0

    var allowsGeneratedSR: Bool { level == 0 && thermalLevel < 1 }
    var allowsOriginalSR: Bool { thermalLevel < 3 }

    func workResolution(_ preferred: MobileFrameInterpolationResolution)
        -> MobileFrameInterpolationResolution
    {
        let effectiveLevel = max(level, thermalLevel >= 1 ? 2 : 0)
        if effectiveLevel >= 3 { return .p540 }
        if effectiveLevel >= 2 { return preferred == .p1080 ? .p720 : .p540 }
        return preferred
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
                    levelChangedAtMs = nowMs
                    healthyWarmProbes = 0
                    pressureWindows = 0
                    if level == 4 { nextProbeAtMs = nowMs + 1_000 }
                }
            } else if pressureCount == 0, level < 4 {
                healthyWindows += 1
                pressureWindows = 0
                if healthyWindows >= 5 {
                    level = max(0, level - 1)
                    levelChangedAtMs = nowMs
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
        return level == 4 ? .sourceOnly : .none
    }

    func canProbe(at nowMs: Double) -> Bool {
        guard thermalLevel < 2, nowMs >= suppressedUntilMs else { return false }
        return (probeRemaining > 0 && nowMs <= probeUntilMs) || nowMs >= nextProbeAtMs
    }

    /// 只在候选真正开始时消费额度；3对短窗给金字塔连续复用一次机会。
    mutating func startProbe(at nowMs: Double) -> Bool {
        guard canProbe(at: nowMs) else { return false }
        if probeRemaining > 0 && nowMs <= probeUntilMs {
            probeRemaining -= 1
        } else {
            probeRemaining = 2
            probeUntilMs = nowMs + 125
            nextProbeAtMs = probeUntilMs + 2_000
            healthyWarmProbes = 0
        }
        return true
    }

    mutating func observeProbe(healthy: Bool, reused: Bool, at nowMs: Double) {
        guard healthy else {
            healthyWarmProbes = 0
            return
        }
        guard reused else { return }
        healthyWarmProbes = min(8, healthyWarmProbes + 1)
        if level == 4, healthyWarmProbes >= 2, nowMs - levelChangedAtMs >= 5_000 {
            level = 3
            levelChangedAtMs = nowMs
            pressureWindows = 0
            healthyWindows = 0
            healthyWarmProbes = 0
        }
    }

    mutating func resetProbes() {
        probeRemaining = 0
        probeUntilMs = 0
        nextProbeAtMs = 0
        healthyWarmProbes = 0
    }

    mutating func memoryPressure(at nowMs: Double) {
        level = max(3, level)
        levelChangedAtMs = nowMs
        suppressedUntilMs = nowMs + 3_000
        healthyWindows = 0
        resetProbes()
    }
}

struct StreamingVideoPipelineSnapshot: Equatable, Sendable {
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
    var probeActive = false
    var probeAttemptCount: Int64 = 0
    var probeCompletedCount: Int64 = 0
    var probeQualifiedCount: Int64 = 0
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
            "probeActive": .bool(probeActive), "probeAttemptCount": .integer(probeAttemptCount),
            "probeCompletedCount": .integer(probeCompletedCount),
            "probeQualifiedCount": .integer(probeQualifiedCount),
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

import Foundation

struct StreamingFrameInterpolationOriginalSubmission: Equatable, Sendable {
    let id: UInt64
    let targetMs: Double
    let requestedMs: Double

    init(id: UInt64, targetMs: Double, requestedMs: Double? = nil) {
        self.id = id
        self.targetMs = targetMs
        self.requestedMs = requestedMs ?? targetMs
    }
}

struct StreamingFrameInterpolationPairing: Equatable, Sendable {
    let previousID: UInt64
    let submitted: StreamingFrameInterpolationOriginalSubmission?
    let generatedTargetMs: Double
    var generatedRequestedMs: Double? = nil

    var rejection: StreamingFrameInterpolationTrace.Reason? {
        guard let submitted, submitted.id == previousID else {
            return .previousOriginalIdentityMismatch
        }
        guard submitted.targetMs.isFinite, generatedTargetMs.isFinite,
            submitted.targetMs < generatedTargetMs
        else { return .previousOriginalTargetUnordered }
        if let generatedRequestedMs {
            guard generatedRequestedMs.isFinite, submitted.requestedMs < generatedRequestedMs
            else { return .previousOriginalRequestUnordered }
        }
        return nil
    }
}

/// 用真实 request→present 延迟学习共同相位，排除堵塞长尾；小窗口保持有界。
struct StreamingFrameInterpolationPresentationClock: Sendable {
    private var samples: [Double] = []
    private var lastPresentedAtMs: Double = 0
    private var cachedAdvanceMs: Double = 0
    var sampleCount: Int { samples.count }

    var advanceMs: Double {
        guard samples.count >= 3 else { return 0 }
        return cachedAdvanceMs
    }

    func advanceMs(for mode: StreamingFrameInterpolationMode) -> Double {
        min(20, advanceMs)
    }

    mutating func observe(requestedAtMs: Double, presentedAtMs: Double) {
        let delay = presentedAtMs - requestedAtMs
        guard requestedAtMs.isFinite, presentedAtMs.isFinite,
            presentedAtMs > lastPresentedAtMs, delay >= 0, delay <= 20
        else { return }
        lastPresentedAtMs = presentedAtMs
        if samples.count == 8 { samples.removeFirst() }
        samples.append(delay)
        let ordered = samples.sorted()
        cachedAdvanceMs = ordered[ordered.count / 2]
    }
}

/// 单个有界源时间轴；原帧与中间帧共用同一目标时钟，自动适配 30→60 与 60→120。
struct StreamingFrameInterpolationTimeline: Sendable {
    struct Plan: Sendable {
        let sourceID: UInt64
        let mode: StreamingFrameInterpolationMode
        let originalAtMs: Double
        let generatedAtMs: Double
        let intervalMs: Double
        let reanchored: Bool
        let presentationAdvanceMs: Double

        var originalRequestAtMs: Double { originalAtMs - presentationAdvanceMs }
        var generatedRequestAtMs: Double { generatedAtMs - presentationAdvanceMs }
    }

    private var last:
        (
            id: UInt64, targetMs: Double, mode: StreamingFrameInterpolationMode, advanceMs: Double
        )?

    static func generatedSubmitLeadMs(for mode: StreamingFrameInterpolationMode) -> Double {
        mode.isHighFrameRate ? 1.8 : 2.5
    }

    static func originalSubmitLeadMs(for intervalMs: Double) -> Double {
        intervalMs * 1.5
    }

    mutating func schedule(
        previousID: UInt64, sourceID: UInt64, mode: StreamingFrameInterpolationMode,
        ticks: UInt32, arrivalMs: Double, displayAnchorMs: Double? = nil,
        presentationAdvanceMs: Double = 0,
        previousOriginal: StreamingFrameInterpolationOriginalSubmission? = nil,
        generationBudgetMs: Double? = nil, maximumPhysicalHoldMs: Double? = nil,
        displayIntervalMs: Double? = nil
    ) -> Plan {
        let interval = Double(ticks) / 90.0
        let advance =
            presentationAdvanceMs.isFinite
            ? min(20, max(0, presentationAdvanceMs)) : 0
        let half = interval / 2.0
        let processingLead =
            generationBudgetMs.flatMap { budget in
                budget.isFinite && budget >= 0
                    ? budget + Self.generatedSubmitLeadMs(for: mode) + 1 : nil
            } ?? half
        let previousTarget = previousOriginal.flatMap { submission in
            submission.id == previousID && submission.targetMs.isFinite
                ? submission.targetMs : nil
        }
        // 中点由已提交 A 和计划 B 决定；同时为实际生成请求留下处理预算。
        let upper = arrivalMs + (maximumPhysicalHoldMs ?? (advance + interval * 1.5))
        let requiredTarget =
            previousTarget.map {
                2 * (arrivalMs + advance + processingLead) - $0
            } ?? 0
        // 相位切换或突发交付使旧 A 的中点预算超出前瞻时，B 保持最早原帧计划。
        let budgetTarget = requiredTarget <= upper ? requiredTarget : 0
        let earliest = max(arrivalMs + half + advance + processingLead, budgetTarget)
        let anchor =
            displayAnchorMs.map { phase in
                phase + ceil((earliest - phase) / (displayIntervalMs ?? half) - 1e-9)
                    * (displayIntervalMs ?? half)
            } ?? earliest
        let predicted = last.flatMap {
            $0.id == previousID && $0.mode == mode
                ? $0.targetMs + interval + advance - $0.advanceMs : nil
        }
        // 前瞻限制实际请求；真实显示目标额外携带共同相位补偿。
        let reanchorTolerance = mode.isHighFrameRate ? 7.0 : 12.0
        let reanchored =
            predicted == nil || abs(predicted! - anchor) > reanchorTolerance
            || predicted! > upper + 0.001 || predicted! < budgetTarget - 0.001
        let target =
            reanchored ? min(upper, max(anchor, (last?.targetMs ?? 0) + half)) : predicted!
        // 重锚后的原帧间隔会变化；0.5插值对应两张实际排程原帧目标的中点。
        let generated =
            previousTarget.map { $0 < target ? $0 + (target - $0) / 2 : target - half }
            ?? target - half
        last = (sourceID, target, mode, advance)
        return .init(
            sourceID: sourceID, mode: mode, originalAtMs: target,
            generatedAtMs: generated, intervalMs: interval, reanchored: reanchored,
            presentationAdvanceMs: advance)
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(sourceID: UInt64, atMs: Double) {
        self.sourceID = sourceID
        self.atMs = atMs
    }

    init(
        sourceID: UInt64, targetPresentAtMs: Double, mode: StreamingFrameInterpolationMode,
        presentationAdvanceMs: Double = 0
    ) {
        self.sourceID = sourceID
        atMs =
            targetPresentAtMs - presentationAdvanceMs
            - StreamingFrameInterpolationTimeline.generatedSubmitLeadMs(for: mode)
    }

    func allows(_ candidateID: UInt64?, nowMs: Double) -> Bool {
        candidateID == sourceID && nowMs < atMs
    }
}

/// 由 render queue 唯一持有。计划、提交顺序、GPU 与真实 drawable 分别记账。
struct StreamingPresentationScheduler: Sendable {
    enum Kind: Equatable, Sendable { case original, generated }

    struct Reservation: Equatable, Sendable {
        let identifier: UInt64
        let generation: UInt64
    }

    struct Ticket: Equatable, Sendable {
        let reservation: Reservation
        let presentationEpoch: UInt64
        let kind: Kind
        let sourceID: UInt64
        let targetMs: Double?
        let requestedMs: Double
        let submittedMs: Double
        var deliveredAtMs: Double = 0
        var baselineEligible = false
        var ageCapMs: Double = 0
    }

    struct Timing: Sendable {
        let targetMs: Double?
        let requestedMs: Double
    }

    struct CandidateReceipt: Equatable, Sendable {
        let budgetEpoch: UInt64
        let sourceID: UInt64
        let workHeight: Int
        let probing: Bool
        let maximumCostMs: Double
    }

    struct CandidateCost: Sendable {
        let receipt: CandidateReceipt
        let ms: Double
        let gpuMs: Double
        let atMs: Double
        var reusedPyramid = false
        var succeeded = true
        var outputAvailable = true
        var deadlineMet = true
        var encodeMs: Double = 0
        var gpuQueueMs: Double = 0
        var completionDispatchMs: Double = 0
    }

    struct Snapshot: Equatable, Sendable {
        var drawableReservations = 0
        var originalGpuInFlight = 0
        var generatedGpuInFlight = 0
        var retiredDrawableReservations = 0
        var oldestDrawableSubmittedAtMs: Double?

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            [
                "drawableReservations": .integer(Int64(drawableReservations)),
                "originalGpuInFlight": .integer(Int64(originalGpuInFlight)),
                "generatedGpuInFlight": .integer(Int64(generatedGpuInFlight)),
                "retiredDrawableReservations": .integer(Int64(retiredDrawableReservations)),
                "oldestDrawableSubmittedAtMs": oldestDrawableSubmittedAtMs.map(
                    IOSRuntimeTraceValue.double) ?? .null,
            ]
        }
    }

    private struct Resource: Sendable {
        let reservation: Reservation
        var ticket: Ticket?
        var gpuInFlight = false
        var drawableHeld = true
        var gpuCompletedAtMs: Double?
        var presentedAtMs: Double?
    }

    private var timeline = StreamingFrameInterpolationTimeline()
    private(set) var clock = StreamingFrameInterpolationPresentationClock()
    private(set) var originalPlan: StreamingFrameInterpolationTimeline.Plan?
    private(set) var lastOriginalSubmission: StreamingFrameInterpolationOriginalSubmission?
    private var originalSubmitByMs: Double = 0
    private var generatedPostLeadMs: Double = 2.5
    private var displayAnchorMs: Double?
    private var lastCommittedRequestMs: Double?
    private var generation: UInt64 = 0
    private var presentationEpoch: UInt64 = 0
    private var nextReservationID: UInt64 = 0
    private var drawableCapacity = 3
    private var resources: [UInt64: Resource] = [:]
    private var displayClock = StreamingDisplayClockSnapshot()
    private var confirmedRefreshHz = 0
    private var profile = MobileEnhancementLatencyPolicy.balanced
    private var baseline = StreamingPipelineCostWindow()
    private var baselineFrozenMs: Double = 0
    private var originalGpu = StreamingPipelineCostWindow()
    private var generatedGpu = StreamingPipelineCostWindow()
    private var originalPreparation = StreamingPipelineCostWindow()
    private var generatedPreparation = StreamingPipelineCostWindow()
    private var candidate = StreamingPipelineCostWindow()
    private var candidateWarm = StreamingPipelineCostWindow()
    private var candidateGpu = StreamingPipelineCostWindow()
    private var acquire = StreamingPipelineCostWindow()
    private var governor = StreamingEnhancementGovernor()
    private var nowMs: Double = 0
    private var generationPermitted = false
    private var qualifiedProbeSourceID: UInt64?
    private var candidateStartedSourceID: UInt64?
    private var lastPairingReanchorAtMs: Double?
    private var pipeline = StreamingVideoPipelineSnapshot()

    var actualRefreshHz: Int { pipeline.actualRefreshHz }
    var originalGpuBudgetMs: Double { originalGpu.confirmedEstimate(initial: 2) }
    var pipelineSnapshot: StreamingVideoPipelineSnapshot {
        var result = pipeline
        result.budgetEpoch = generation
        result.baselineSampleCount = baseline.count
        result.baselineFrozenAgeMs = baselineFrozenMs
        return result
    }
    var allowsGeneratedSR: Bool { governor.allowsGeneratedSR }
    var allowsOriginalSR: Bool {
        governor.allowsOriginalSR && governor.denial(at: nowMs) != .memoryCooldown
    }
    var canStartGeneration: Bool { generationPermitted }
    var hasBaseline: Bool { baselineFrozenMs > 0 }
    var candidateProcessingBudgetMs: Double { pipeline.candidateEstimateMs }
    var isProbing: Bool { pipeline.probeActive }

    private func selectedCandidateCost(reusingPyramid: Bool) -> StreamingPipelineCostWindow {
        reusingPyramid && candidateWarm.count >= 2 ? candidateWarm : candidate
    }

    func workResolution(_ preferred: MobileFrameInterpolationResolution)
        -> MobileFrameInterpolationResolution
    { governor.workResolution(preferred) }

    mutating func updateDisplay(
        _ next: StreamingDisplayClockSnapshot, at now: Double,
        profile: MobileEnhancementLatencyPolicy
    ) -> Bool {
        let rate = next.refreshHz(at: now)
        let epochChanged = displayClock.epoch != next.epoch
        let changed =
            epochChanged || (rate > 0 && confirmedRefreshHz != rate)
            || self.profile != profile
        nowMs = now
        displayClock = next
        self.profile = profile
        pipeline.profile = profile
        pipeline.displayEpoch = next.epoch
        pipeline.actualRefreshHz = rate
        if epochChanged || rate > 0 { confirmedRefreshHz = rate }
        pipeline.confirmedRefreshHz = confirmedRefreshHz
        pipeline.clockSampleCount = next.sampleCount
        pipeline.clockSampleAgeMs = next.freshnessAtMs > 0 ? now - next.freshnessAtMs : nil
        pipeline.clockPhaseSampleAgeMs = next.sampledAtMs > 0 ? now - next.sampledAtMs : nil
        // 短暂失鲜只暂停生成；物理刷新/profile变化才重建预算与基线。
        if rate == 0 {
            if let sourceID = originalPlan?.sourceID {
                cancelGeneration(for: sourceID, reason: "clock-unavailable")
            }
            generationPermitted = false
            pipeline.probeActive = false
            pipeline.state = "clock-unavailable"
            pipeline.admissionReason = "clock-unavailable"
        }
        if changed {
            generation &+= 1
            beginSource()
            resetTimeline()
            baseline = .init()
            baselineFrozenMs = 0
            clock = .init()
            generationPermitted = false
        }
        return changed
    }

    mutating func resetEffectCosts() {
        resetCandidateCosts()
        originalPreparation = .init()
        generatedPreparation = .init()
        originalGpu = .init()
        generatedGpu = .init()
        generationPermitted = false
    }

    mutating func updateFormat(epoch: UInt64) {
        pipeline.formatEpoch = epoch
        generation &+= 1
        beginSource()
        resetTimeline()
        baseline = .init()
        baselineFrozenMs = 0
        resetCandidateCosts()
        originalPreparation = .init()
        generatedPreparation = .init()
        originalGpu = .init()
        generatedGpu = .init()
    }

    mutating func updateEnvironment(at now: Double, thermalLevel: Int) {
        governor.update(at: now, thermalLevel: thermalLevel)
        pipeline.qualityLevel = governor.level
        pipeline.thermalLevel = thermalLevel
        pipeline.governorReason = governor.denial(at: now).rawValue
    }

    mutating func missedCandidateDeadline() {
        pipeline.deadlineMissCount += 1
        governor.observe(overBudget: true)
    }

    mutating func memoryPressure(at now: Double) { governor.memoryPressure(at: now) }

    mutating func observeCandidate(_ costMs: Double, gpuMs: Double, at now: Double) {
        observeCandidate(
            .init(
                receipt: .init(
                    budgetEpoch: generation, sourceID: originalPlan?.sourceID ?? 0,
                    workHeight: pipeline.workHeight, probing: false,
                    maximumCostMs: .greatestFiniteMagnitude),
                ms: costMs, gpuMs: gpuMs, atMs: now))
    }

    mutating func observeCandidate(_ cost: CandidateCost) {
        guard cost.receipt.budgetEpoch == generation,
            cost.receipt.workHeight == pipeline.workHeight,
            cost.ms.isFinite, cost.ms >= 0, cost.atMs.isFinite
        else {
            pipeline.candidateCostDiscardCount += 1
            return
        }
        nowMs = max(nowMs, cost.atMs)
        if cost.succeeded {
            if cost.reusedPyramid {
                candidateWarm.observe(cost.ms, at: cost.atMs)
            } else {
                candidate.observe(cost.ms, at: cost.atMs)
            }
            if cost.gpuMs > 0 { candidateGpu.observe(cost.gpuMs, at: cost.atMs) }
        }
        pipeline.candidateMs = selectedCandidateCost(reusingPyramid: cost.reusedPyramid).p95
        pipeline.candidateWarmSampleCount = candidateWarm.count
        pipeline.candidateEncodeMs = cost.encodeMs
        pipeline.candidateGpuQueueMs = cost.gpuQueueMs
        pipeline.candidateCompletionDispatchMs = cost.completionDispatchMs
        let healthy =
            cost.succeeded && cost.deadlineMet && cost.ms <= cost.receipt.maximumCostMs
        if cost.receipt.probing {
            pipeline.probeCompletedCount += 1
            let qualified = healthy && cost.outputAvailable
            if originalPlan?.sourceID == cost.receipt.sourceID {
                qualifiedProbeSourceID = qualified ? cost.receipt.sourceID : nil
            }
            if qualified {
                pipeline.probeQualifiedCount += 1
            }
            governor.observeProbe(healthy: qualified, reused: cost.reusedPyramid, at: cost.atMs)
        }
        governor.observe(overBudget: !healthy)
        pipeline.qualityLevel = governor.level
        if !healthy || !cost.outputAvailable {
            cancelGeneration(
                for: cost.receipt.sourceID,
                reason: !cost.deadlineMet ? "candidate-deadline" : "candidate-unavailable")
        }
    }

    private mutating func resetCandidateCosts() {
        candidate = .init()
        candidateWarm = .init()
        candidateGpu = .init()
        qualifiedProbeSourceID = nil
        candidateStartedSourceID = nil
        governor.resetProbes()
    }

    mutating func observeSource(
        _ timing: StreamingVideoFrameTiming, replaced: Int64,
        workHeight: Int
    ) {
        pipeline.decodedCount = Int64(clamping: timing.decodeSequence)
        pipeline.deliveredCount += max(0, replaced) + 1
        pipeline.acceptedCount += 1
        pipeline.deliveryToAcceptMs = max(0, timing.acceptedAtMs - timing.deliveredAtMs)
        pipeline.decodeToDeliveryMs =
            timing.decodedAtMs.map { max(0, timing.deliveredAtMs - $0) } ?? 0
        if let mode = timing.cadence?.sourceMode {
            pipeline.sourceFPS = mode.isHighFrameRate ? 60 : 30
        }
        if pipeline.workHeight != workHeight {
            pipeline.workHeight = workHeight
            resetCandidateCosts()
            generatedPreparation = .init()
        }
    }

    mutating func observeAcquisition(_ costMs: Double, at now: Double) {
        acquire.observe(costMs, at: now)
        pipeline.drawableAcquireMs = acquire.p95
    }

    mutating func observePreparation(kind: Kind, costMs: Double, at now: Double) {
        if kind == .original {
            originalPreparation.observe(costMs, at: now)
            pipeline.preparedOriginalCount += 1
        } else {
            generatedPreparation.observe(costMs, at: now)
            pipeline.preparedGeneratedCount += 1
        }
    }

    mutating func discardPreparation() { pipeline.preparedDiscardCount += 1 }

    mutating func observeGpu(kind: Kind, gpuMs: Double, queueMs: Double, at now: Double) {
        let total = gpuMs + max(0, queueMs)
        if kind == .original {
            originalGpu.observe(total, at: now)
            pipeline.originalGpuMs = originalGpu.p95
            pipeline.originalGpuQueueMs = max(0, queueMs)
        } else {
            generatedGpu.observe(total, at: now)
            pipeline.generatedGpuMs = generatedGpu.p95
            pipeline.generatedGpuQueueMs = max(0, queueMs)
            if total > max(2, displayClock.intervalMs * 0.7) {
                governor.observe(overBudget: true)
            }
        }
    }

    func spatialDeadline(for frame: StreamingVideoFrameTiming, at now: Double) -> Double {
        let cap = pipeline.clientAgeCapMs > 0 ? pipeline.clientAgeCapMs : 50
        let ageDeadline = frame.deliveredAtMs + cap - originalGpuBudgetMs
        if originalPlan?.sourceID != nil,
            generationPermitted || pipeline.state == "phase-reanchor"
        {
            return min(ageDeadline, originalSubmitByMs)
        }
        return ageDeadline
    }

    func allowsSpatialPreparation(kind: Kind, frame: StreamingVideoFrameTiming, at now: Double)
        -> Bool
    {
        let cost =
            kind == .original
            ? originalPreparation.confirmedEstimate(initial: 3)
            : generatedPreparation.confirmedEstimate(initial: 3)
        let cap = pipeline.clientAgeCapMs > 0 ? pipeline.clientAgeCapMs : 50
        if kind == .original {
            return now + cost <= spatialDeadline(for: frame, at: now)
        }
        return now + cost + originalGpuBudgetMs <= frame.deliveredAtMs + cap
    }

    var snapshot: Snapshot {
        var result = Snapshot()
        for resource in resources.values {
            if resource.drawableHeld {
                result.drawableReservations += 1
                if resource.reservation.generation != generation {
                    result.retiredDrawableReservations += 1
                }
                if let submitted = resource.ticket?.submittedMs {
                    result.oldestDrawableSubmittedAtMs = min(
                        result.oldestDrawableSubmittedAtMs ?? submitted, submitted)
                }
            }
            if resource.gpuInFlight {
                if resource.ticket?.kind == .original {
                    result.originalGpuInFlight += 1
                } else {
                    result.generatedGpuInFlight += 1
                }
            }
        }
        return result
    }

    mutating func reset() {
        generation &+= 1
        presentationEpoch &+= 1
        beginSource()
        timeline = .init()
        clock = .init()
        displayAnchorMs = nil
        lastOriginalSubmission = nil
        baseline = .init()
        baselineFrozenMs = 0
        generationPermitted = false
        resetCandidateCosts()
        lastPairingReanchorAtMs = nil
        // 已提交的 SDK 票据继续持有实际资源，旧回调仅归还对应票据。
    }

    mutating func beginSource() {
        originalPlan = nil
        generationPermitted = false
        qualifiedProbeSourceID = nil
        candidateStartedSourceID = nil
        pipeline.probeActive = false
    }
    mutating func resetTimeline() { timeline = .init() }

    /// 快速原帧重入插值需要先建立共同相位；最多每2秒准备一次，预算沿用原计划。
    mutating func holdForPairingReanchor(sourceID: UInt64, at now: Double) -> Bool {
        guard generationPermitted, originalPlan?.sourceID == sourceID,
            pipeline.additionalHoldMs > 0,
            lastPairingReanchorAtMs.map({ now - $0 >= 2_000 }) ?? true,
            governor.denial(at: now) == .none || governor.denial(at: now) == .sourceOnly
        else { return false }
        lastPairingReanchorAtMs = now
        generationPermitted = false
        qualifiedProbeSourceID = nil
        pipeline.probeActive = false
        pipeline.state = "phase-reanchor"
        pipeline.admissionReason = "phase-reanchor"
        return true
    }

    /// 未提交的候选退出后立即交还原帧；已提交中间帧继续保持请求顺序。
    mutating func cancelGeneration(for sourceID: UInt64, reason: String, at now: Double? = nil) {
        guard let plan = originalPlan, plan.sourceID == sourceID else { return }
        nowMs = max(nowMs, now ?? nowMs)
        let generatedCommitted = resources.values.contains {
            $0.ticket?.kind == .generated && $0.ticket?.sourceID == sourceID
        }
        if !generatedCommitted {
            let request = max(nowMs, (lastCommittedRequestMs ?? -1) + 0.001)
            originalPlan = .init(
                sourceID: sourceID, mode: plan.mode,
                originalAtMs: request + plan.presentationAdvanceMs,
                generatedAtMs: plan.generatedAtMs, intervalMs: plan.intervalMs,
                reanchored: true, presentationAdvanceMs: plan.presentationAdvanceMs)
        }
        originalSubmitByMs = nowMs
        generationPermitted = false
        qualifiedProbeSourceID = nil
        pipeline.probeActive = false
        pipeline.state = "source-only"
        pipeline.admissionReason = reason
        timeline = .init()
    }

    @discardableResult
    mutating func schedule(
        previousID: UInt64, sourceID: UInt64, mode: StreamingFrameInterpolationMode,
        ticks: UInt32, arrivalMs: Double, generationBudgetMs: Double,
        originalGpuBudgetMs: Double, reusingPyramid: Bool = false
    ) -> StreamingFrameInterpolationTimeline.Plan {
        nowMs = max(nowMs, arrivalMs)
        let interval = Double(ticks) / 90
        let advance = clock.advanceMs(for: mode)
        let displayInterval = displayClock.intervalMs > 0 ? displayClock.intervalMs : interval / 2
        let additional = profile.additionalHoldMs(sourceIntervalMs: interval)
        let base =
            baselineFrozenMs > 0
            ? baselineFrozenMs : originalGpuBudgetMs + advance + displayInterval
        let cap = base + additional
        let initialCompute = max(0.25, generationBudgetMs - 0.75)
        let evidence = selectedCandidateCost(reusingPyramid: reusingPyramid)
        let confirmedCompute = evidence.confirmedEstimate(initial: initialCompute)
        let costFresh = evidence.count == 0 || evidence.isFresh(at: nowMs)
        let spatial =
            allowsGeneratedSR ? generatedPreparation.confirmedEstimate(initial: 0) : 0
        let postGpu = generatedGpu.confirmedEstimate(initial: 1.5)
        let post = postGpu + acquire.confirmedEstimate(initial: 0.5) + 0.25
        generatedPostLeadMs = post
        let gpuCompute = candidateGpu.confirmedEstimate(initial: initialCompute)
        let commonCost = spatial + post + advance
        let maximumCompute = cap - interval / 2 - commonCost - 1
        let physicalEligible =
            actualRefreshHz >= mode.requiredDisplayRefreshHz && baselineFrozenMs > 0
        let throughput = sourceFPSCost(
            interval: interval, candidateGpuMs: gpuCompute,
            originalGpuBudgetMs: originalGpuBudgetMs, postGpu: postGpu, spatial: spatial)
        let denial = governor.denial(at: nowMs)
        let regular =
            physicalEligible && costFresh && confirmedCompute <= maximumCompute
            && throughput <= 800 && denial == .none
        // 失鲜成本保留为事实；探测单独使用有界启动估计，最终提交再校验本次实测。
        let probeCompute = max(initialCompute, gpuCompute)
        let probing =
            !regular && physicalEligible && probeCompute <= maximumCompute
            && throughput <= 800 && governor.canProbe(at: nowMs)
        let compute = probing ? probeCompute : confirmedCompute
        let required = compute + spatial + post
        let gpuThroughput = throughput
        pipeline.estimatedGpuMsPerSecond = gpuThroughput
        let necessary = interval / 2 + required + advance + 1
        pipeline.sourceFPS = mode.isHighFrameRate ? 60 : 30
        pipeline.baselineAgeMs = base
        pipeline.additionalHoldMs = additional
        pipeline.clientAgeCapMs = cap + displayInterval
        pipeline.criticalPathMs = required + advance
        pipeline.candidateEstimateMs = compute
        pipeline.candidateMs = evidence.p95
        pipeline.candidateSampleAgeMs = evidence.count > 0 ? max(0, nowMs - evidence.lastAtMs) : nil
        pipeline.candidateEvidence =
            evidence.count == 0
            ? "none"
            : !costFresh
                ? "stale"
                : reusingPyramid && candidateWarm.count >= 2 ? "warm" : "cold"
        pipeline.requiredAgeMs = necessary
        pipeline.admissionCapMs = cap
        pipeline.governorReason = denial.rawValue
        pipeline.probeActive = probing
        generationPermitted = regular || probing
        pipeline.admissionReason =
            probing
            ? "probe"
            : regular
                ? "eligible"
                : actualRefreshHz == 0
                    ? "clock-unavailable"
                    : actualRefreshHz < mode.requiredDisplayRefreshHz
                        ? "display-limited"
                        : baselineFrozenMs == 0
                            ? "warming"
                            : gpuThroughput > 800
                                ? "gpu-throughput"
                                : !costFresh
                                    ? "cost-stale"
                                    : confirmedCompute > maximumCompute
                                        ? "latency-budget"
                                        : denial.rawValue
        if !generationPermitted {
            pipeline.state =
                actualRefreshHz == 0
                ? "clock-unavailable"
                : actualRefreshHz < mode.requiredDisplayRefreshHz
                    ? "display-limited"
                    : baselineFrozenMs == 0
                        ? "warming"
                        : governor.level == 4 ? "source-only" : "budget-limited"
            if baselineFrozenMs > 0, (costFresh && necessary > cap) || gpuThroughput > 800 {
                governor.observe(overBudget: true)
            }
            let target = arrivalMs + originalGpuBudgetMs + advance
            let plan = StreamingFrameInterpolationTimeline.Plan(
                sourceID: sourceID, mode: mode, originalAtMs: target,
                generatedAtMs: (lastOriginalSubmission?.targetMs ?? (target - interval)) + interval
                    / 2,
                intervalMs: interval, reanchored: true, presentationAdvanceMs: advance)
            originalPlan = plan
            originalSubmitByMs = arrivalMs
            return plan
        }
        pipeline.state = probing ? "probing" : "active"
        let plan = timeline.schedule(
            previousID: previousID, sourceID: sourceID, mode: mode, ticks: ticks,
            arrivalMs: arrivalMs, displayAnchorMs: displayAnchorMs,
            presentationAdvanceMs: clock.advanceMs(for: mode),
            previousOriginal: lastOriginalSubmission,
            generationBudgetMs: max(
                0, required - StreamingFrameInterpolationTimeline.generatedSubmitLeadMs(for: mode)),
            maximumPhysicalHoldMs: cap + displayInterval, displayIntervalMs: displayInterval)
        originalPlan = plan
        let cost =
            originalGpuBudgetMs.isFinite && originalGpuBudgetMs > 0
            ? originalGpuBudgetMs : 2
        originalSubmitByMs = max(
            arrivalMs,
            min(
                plan.originalRequestAtMs - cost,
                arrivalMs + pipeline.clientAgeCapMs - advance - cost))
        return plan
    }

    private func sourceFPSCost(
        interval: Double, candidateGpuMs: Double, originalGpuBudgetMs: Double,
        postGpu: Double, spatial: Double
    ) -> Double {
        1_000 / interval
            * (candidateGpuMs + originalGpuBudgetMs
                + originalPreparation.confirmedEstimate(initial: 0) + postGpu + spatial)
    }

    mutating func startCandidate(sourceID: UInt64, at now: Double? = nil) -> CandidateReceipt? {
        guard generationPermitted, let plan = originalPlan, plan.sourceID == sourceID,
            candidateStartedSourceID != sourceID
        else {
            return nil
        }
        candidateStartedSourceID = sourceID
        if pipeline.probeActive {
            guard governor.startProbe(at: now ?? nowMs) else {
                generationPermitted = false
                pipeline.probeActive = false
                pipeline.admissionReason = "probe-cooldown"
                return nil
            }
            pipeline.probeAttemptCount += 1
        }
        return .init(
            budgetEpoch: generation, sourceID: sourceID, workHeight: pipeline.workHeight,
            probing: pipeline.probeActive,
            maximumCostMs: pipeline.admissionCapMs - plan.intervalMs / 2
                - (pipeline.criticalPathMs - pipeline.candidateEstimateMs) - 1)
    }

    func acceptsCandidatePresentation(_ receipt: CandidateReceipt) -> Bool {
        let denial = governor.denial(at: nowMs)
        let environmentAllows = denial == .none || (receipt.probing && denial == .sourceOnly)
        return environmentAllows && receipt.budgetEpoch == generation
            && receipt.workHeight == pipeline.workHeight
            && originalPlan?.sourceID == receipt.sourceID && generationPermitted
            && (!receipt.probing || qualifiedProbeSourceID == receipt.sourceID)
    }

    func generatedDeadline(for plan: StreamingFrameInterpolationTimeline.Plan)
        -> StreamingFrameInterpolationDeadline
    {
        return .init(
            sourceID: plan.sourceID,
            atMs: min(plan.generatedRequestAtMs - generatedPostLeadMs, originalSubmitByMs))
    }

    func pairing(previousID: UInt64, targetMs: Double, requestedMs: Double)
        -> StreamingFrameInterpolationPairing
    {
        .init(
            previousID: previousID, submitted: lastOriginalSubmission,
            generatedTargetMs: targetMs, generatedRequestedMs: requestedMs)
    }

    func originalTiming(for sourceID: UInt64, nowMs: Double) -> Timing {
        let plan = originalPlan.flatMap { $0.sourceID == sourceID ? $0 : nil }
        let request = max(
            nowMs, plan?.originalRequestAtMs ?? nowMs, (lastCommittedRequestMs ?? -1) + 0.001)
        let advance = plan?.presentationAdvanceMs ?? clock.advanceMs
        return .init(
            targetMs: plan != nil || advance > 0 ? request + advance : nil, requestedMs: request)
    }

    func originalWaitMs(for sourceID: UInt64?, nowMs: Double) -> Double {
        guard let plan = originalPlan, plan.sourceID == sourceID else { return 0 }
        return max(
            0,
            originalSubmitByMs - nowMs)
    }

    func acceptsCost(_ ticket: Ticket) -> Bool {
        ticket.reservation.generation == generation
    }

    var canSubmitGenerated: Bool { snapshot.generatedGpuInFlight == 0 }

    mutating func reserveDrawable(capacity: Int) -> Reservation? {
        drawableCapacity = min(3, max(2, capacity))
        guard snapshot.drawableReservations < drawableCapacity else { return nil }
        nextReservationID &+= 1
        let reservation = Reservation(identifier: nextReservationID, generation: generation)
        resources[reservation.identifier] = .init(reservation: reservation)
        return reservation
    }

    /// 获取期间源格式/刷新时钟可能切换；同一真实drawable可转交当前代际。
    mutating func renewAcquisition(_ reservation: Reservation) -> Reservation? {
        guard let resource = resources[reservation.identifier],
            resource.reservation == reservation, resource.ticket == nil
        else { return nil }
        let renewed = Reservation(identifier: reservation.identifier, generation: generation)
        resources[renewed.identifier] = .init(reservation: renewed)
        return renewed
    }

    mutating func updateOriginalPolicy(generationConfigured: Bool, spatialConfigured: Bool) {
        guard !generationConfigured else { return }
        generationPermitted = false
        pipeline.state = spatialConfigured ? "spatial-only" : "source-only"
        pipeline.probeActive = false
        pipeline.admissionReason = pipeline.state
        pipeline.additionalHoldMs = 0
        pipeline.clientAgeCapMs = 50
    }

    // defer 只撤销获取/编码失败的预留；已提交票据由 completion/presented 归还。
    mutating func cancelAcquisition(_ reservation: Reservation) {
        guard let resource = resources[reservation.identifier],
            resource.reservation == reservation, resource.ticket == nil
        else { return }
        resources.removeValue(forKey: reservation.identifier)
    }

    mutating func commit(
        _ reservation: Reservation, kind: Kind, sourceID: UInt64,
        timing: Timing, submittedMs: Double, deliveredAtMs: Double = 0,
        baselineEligible: Bool = false
    ) -> Ticket? {
        guard var resource = resources[reservation.identifier], resource.ticket == nil,
            reservation.generation == generation, timing.requestedMs.isFinite,
            timing.requestedMs > (lastCommittedRequestMs ?? -1)
        else { return nil }
        if kind == .generated {
            guard generationPermitted, canSubmitGenerated, originalPlan?.sourceID == sourceID,
                timing.requestedMs < (originalPlan?.originalRequestAtMs ?? 0),
                allowsGenerated(using: reservation)
            else { return nil }
            if pipeline.probeActive, qualifiedProbeSourceID != sourceID { return nil }
        }
        let ticket = Ticket(
            reservation: reservation, presentationEpoch: presentationEpoch,
            kind: kind, sourceID: sourceID,
            targetMs: timing.targetMs, requestedMs: timing.requestedMs, submittedMs: submittedMs,
            deliveredAtMs: deliveredAtMs, baselineEligible: baselineEligible,
            ageCapMs: pipeline.clientAgeCapMs)
        resource.ticket = ticket
        resource.gpuInFlight = true
        resources[reservation.identifier] = resource
        lastCommittedRequestMs = ticket.requestedMs
        if kind == .original {
            lastOriginalSubmission = .init(
                id: sourceID, targetMs: timing.targetMs ?? timing.requestedMs,
                requestedMs: timing.requestedMs)
        }
        return ticket
    }

    func allowsGenerated(using reservation: Reservation) -> Bool {
        if snapshot.drawableReservations < drawableCapacity { return true }
        guard clock.sampleCount >= 3 else { return false }
        // 生成帧占满最后一个 drawable 时，B 必须仍能在下一源帧前获得提交机会。
        return resources.values.contains { resource in
            guard resource.reservation != reservation, resource.drawableHeld,
                let ticket = resource.ticket
            else { return false }
            return ticket.requestedMs + clock.advanceMs <= originalSubmitByMs
        }
    }

    mutating func completed(_ ticket: Ticket, succeeded: Bool, atMs: Double? = nil) {
        let id = ticket.reservation.identifier
        guard var resource = resources[id], resource.ticket == ticket, resource.gpuInFlight
        else { return }
        resource.gpuInFlight = false
        resource.gpuCompletedAtMs = atMs
        if succeeded, let presentedAt = resource.presentedAtMs {
            observePresentationClock(ticket, completedAt: atMs, presentedAt: presentedAt)
        }
        if !succeeded {
            resource.drawableHeld = false
            if ticket.reservation.generation == generation,
                ticket.kind == .original, lastOriginalSubmission?.id == ticket.sourceID
            {
                lastOriginalSubmission = nil
            }
        }
        resources[id] = resource
        releaseIfFinished(id)
    }

    @discardableResult
    mutating func presented(_ ticket: Ticket, atMs: Double?) -> Bool {
        let id = ticket.reservation.identifier
        guard var resource = resources[id], resource.ticket == ticket, resource.drawableHeld
        else { return false }
        let completedAt = resource.gpuCompletedAtMs
        resource.presentedAtMs = atMs
        resource.drawableHeld = false
        resources[id] = resource
        releaseIfFinished(id)
        guard ticket.presentationEpoch == presentationEpoch else {
            pipeline.retiredScopePresentCount += 1
            return false
        }
        guard let atMs, atMs.isFinite, atMs >= ticket.submittedMs else {
            pipeline.invalidPresentationTimeCount += 1
            return false
        }
        // 预算切换前提交的真实呈现继续计数，成本/基线学习仅接纳当前预算。
        guard ticket.reservation.generation == generation else {
            pipeline.retiredBudgetPresentCount += 1
            return true
        }
        displayAnchorMs = max(displayAnchorMs ?? atMs, atMs)
        observePresentationClock(ticket, completedAt: completedAt, presentedAt: atMs)
        if ticket.kind == .original, ticket.deliveredAtMs > 0 {
            let age = atMs - ticket.deliveredAtMs
            pipeline.clientAgeMs = age
            if ticket.baselineEligible, baselineFrozenMs == 0, age >= 0, age <= 100 {
                baseline.observe(age, at: atMs)
                if baseline.count >= 8 { baselineFrozenMs = baseline.p95 }
            }
            if ticket.ageCapMs > 0, age > ticket.ageCapMs {
                pipeline.deadlineMissCount += 1
                governor.observe(overBudget: true)
            }
        }
        return true
    }

    private mutating func observePresentationClock(
        _ ticket: Ticket, completedAt: Double?, presentedAt: Double
    ) {
        guard ticket.presentationEpoch == presentationEpoch,
            ticket.reservation.generation == generation,
            presentedAt.isFinite, presentedAt >= ticket.submittedMs,
            let completedAt, completedAt <= ticket.requestedMs + max(1, displayClock.intervalMs)
        else { return }
        clock.observe(requestedAtMs: ticket.requestedMs, presentedAtMs: presentedAt)
    }

    private mutating func releaseIfFinished(_ id: UInt64) {
        if let resource = resources[id], !resource.gpuInFlight, !resource.drawableHeld {
            resources.removeValue(forKey: id)
        }
    }
}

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
        case probeBudgetExceeded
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

enum MobileColorPreset: String, CaseIterable, Identifiable {
    case standard, clear, soft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "标准"
        case .clear: "清晰"
        case .soft: "柔和"
        }
    }
    var values: (Double, Double, Double) {
        switch self {
        case .standard: (100, 100, 100)
        case .clear: (105, 105, 100)
        case .soft: (96, 96, 102)
        }
    }
}

enum MobileFrameInterpolationResolution: Int, Codable, CaseIterable, Identifiable, Sendable {
    case p540 = 540
    case p720 = 720
    case p1080 = 1080
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .p540: "540p（省电 / 120 FPS）"
        case .p720: "720p（推荐）"
        case .p1080: "1080p（高画质）"
        }
    }
    var shortTitle: String { "\(rawValue)p" }
    var maxHeight: Int { rawValue }
}

enum MobileEnhancementLatencyPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case lowLatency, balanced, smooth
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lowLatency: "低延迟"
        case .balanced: "平衡（推荐）"
        case .smooth: "流畅优先"
        }
    }
    func additionalHoldMs(sourceIntervalMs: Double) -> Double {
        switch self {
        case .lowLatency: 0
        case .balanced: min(sourceIntervalMs / 2, 1_000 / 60)
        case .smooth: min(sourceIntervalMs, 1_000 / 30)
        }
    }
}

struct MobilePicturePreferences: Codable, Equatable, Sendable {
    var compatibilityMode = false
    var superResolution = false
    var debanding = false
    var frameInterpolation = false
    var frameInterpolationResolution = MobileFrameInterpolationResolution.p720
    var enhancementLatencyPolicy = MobileEnhancementLatencyPolicy.balanced
    var sharpness = 0
    var saturation = 100.0
    var contrast = 100.0
    var brightness = 100.0

    var colorPreset: MobileColorPreset? {
        MobileColorPreset.allCases.first {
            let v = $0.values
            return saturation == v.0 && contrast == v.1 && brightness == v.2
        }
    }

    mutating func apply(_ preset: MobileColorPreset) {
        (saturation, contrast, brightness) = preset.values
    }

    func normalized() -> Self {
        var value = self
        value.sharpness = sharpness <= 0 ? 0 : sharpness <= 2 ? 1 : 3
        value.saturation = Self.color(saturation)
        value.contrast = Self.color(contrast)
        value.brightness = Self.color(brightness)
        return value
    }

    private static func color(_ value: Double) -> Double {
        value.isFinite ? min(200, max(0, value.rounded())) : 100
    }
}

extension MobilePicturePreferences {
    init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        compatibilityMode =
            try values.decodeIfPresent(Bool.self, forKey: .compatibilityMode)
            ?? compatibilityMode
        superResolution =
            try values.decodeIfPresent(Bool.self, forKey: .superResolution)
            ?? superResolution
        debanding = try values.decodeIfPresent(Bool.self, forKey: .debanding) ?? debanding
        frameInterpolation =
            try values.decodeIfPresent(Bool.self, forKey: .frameInterpolation)
            ?? frameInterpolation
        frameInterpolationResolution =
            try values.decodeIfPresent(
                MobileFrameInterpolationResolution.self, forKey: .frameInterpolationResolution)
            ?? frameInterpolationResolution
        enhancementLatencyPolicy =
            try values.decodeIfPresent(
                MobileEnhancementLatencyPolicy.self, forKey: .enhancementLatencyPolicy)
            ?? enhancementLatencyPolicy
        sharpness = try values.decodeIfPresent(Int.self, forKey: .sharpness) ?? sharpness
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? saturation
        contrast = try values.decodeIfPresent(Double.self, forKey: .contrast) ?? contrast
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? brightness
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
            payload["frameInterpolation"] = .object(frameInterpolation.tracePayload())
        }
        return payload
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
        lastPresentDelta = 1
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
        requestedAtMs: Double? = nil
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
        _ event: StreamingFrameInterpolationTrace.Event, scope: StreamExecutionScope
    ) {
        lock.withLock {
            guard active, scopeEpoch == scope.renderEpoch, surfaceRevision == scope.surfaceRevision
            else { return }
            if frameInterpolationTrace == nil { frameInterpolationTrace = .init() }
            frameInterpolationTrace?.record(
                event, atMs: StreamingFrameFeedbackClock.nowMilliseconds)
            if case .presented = event { generatedDrawablePresentCount += 1 }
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
        epoch: UInt64, surfaceRevision: UInt64, active: Bool, surfaceReady: Bool
    ) {
        lock.withLock {
            if scopeEpoch != epoch || self.surfaceRevision != surfaceRevision || !active {
                frameInterpolationTrace = nil
            }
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
        lock.withLock { videoPipeline = snapshot }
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
                timingRevision: UInt64?
            )? = lock.withLock {
                guard now - lastPercentileAtMs >= 1_000 || lastPercentileAtMs == 0 else {
                    return nil
                }
                lastPercentileAtMs = now
                return (
                    scopeEpoch, surfaceRevision, submitToPresentSamples.values(),
                    drawableSamples.values(),
                    frameInterpolationTrace?.timingSamples(),
                    frameInterpolationTrace?.snapshot.timingRevision
                )
            }
        if let batch {
            let gpu = batch.gpu.map(\.ms).sorted()
            let drawable = batch.drawable.map(\.ms).sorted()
            let interpolation = batch.interpolation?.compactMapValues {
                StreamingFrameInterpolationTrace.Timing($0)
            }
            lock.withLock {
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



enum StreamingVideoFrameDropReason: String {
    case ingressCoalesced
    case unsupportedBufferType
    case unsupportedPixelFormat
    case textureImportFailed
    case drawableUnavailable
    case encoderUnavailable
    case pipelineUnavailable
}



struct StreamingFrameDecodeTiming: Equatable, Sendable {
    let serverDataKey: UInt32
    let submittedAtMilliseconds: Double
    let decodedAtMilliseconds: Double
    var decodeSequence: UInt64 = 0
    var sourceCadence: StreamingFrameInterpolationCadence.Observation? = nil
}

struct StreamingPresentedFrameFeedback: Equatable, Sendable {
    let timing: StreamingFrameDecodeTiming
    let renderedAtMilliseconds: Double

    var metadata: XboxStreamFrameFeedback {
        // SDK 的可观测接收边界是完整编码帧进入解码器，原始网络到包事实由 RTCP 统计保留。
        XboxStreamFrameFeedback(
            serverDataKey: timing.serverDataKey,
            arrivalTimeMs: timing.submittedAtMilliseconds,
            submittedTimeMs: timing.submittedAtMilliseconds,
            decodedTimeMs: timing.decodedAtMilliseconds,
            renderedTimeMs: renderedAtMilliseconds)
    }
}

struct StreamingFrameFeedbackTicket: Sendable {
    let session: StreamingFrameFeedbackSession
    let timing: StreamingFrameDecodeTiming
}

struct StreamingFrameFeedbackSnapshot: Equatable, Sendable {
    let isActive: Bool
    let preventResolutionDrops: Bool
    let decodeObservationCount: Int
    let pendingFrameCount: Int
    let discardedDecodeCount: Int
    let discardedFeedbackCount: Int
    let sentFrameCount: Int
    let lastDecodeDurationMilliseconds: Double?
    let lastDecodedToRenderMilliseconds: Double?
    let lastWireDecodeDurationMilliseconds: Double?
    let lastWireDecodedToRenderMilliseconds: Double?
    var decoderCreateCount = 0
    var decoderReleaseCount = 0
    var decoderImplementation: String?

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        [
            "preventResolutionDrops": .bool(preventResolutionDrops),
            "decoderCreateCount": .integer(Int64(decoderCreateCount)),
            "decoderReleaseCount": .integer(Int64(decoderReleaseCount)),
            "decoderImplementation": decoderImplementation.map(IOSRuntimeTraceValue.string)
                ?? .null,
            "arrivalSource": .string("encodedFrameIngress"),
            "renderSource": .string("commandBufferCompletion"),
            "decodeObservationCount": .integer(Int64(decodeObservationCount)),
            "pendingFrameCount": .integer(Int64(pendingFrameCount)),
            "discardedDecodeCount": .integer(Int64(discardedDecodeCount)),
            "discardedFeedbackCount": .integer(Int64(discardedFeedbackCount)),
            "sentFrameCount": .integer(Int64(sentFrameCount)),
            "rawDecodeMs": lastDecodeDurationMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
            "rawDecodedToRenderMs": lastDecodedToRenderMilliseconds.map(
                IOSRuntimeTraceValue.double) ?? .null,
            "wireDecodeMs": lastWireDecodeDurationMilliseconds.map(IOSRuntimeTraceValue.double)
                ?? .null,
            "wireDecodedToRenderMs": lastWireDecodedToRenderMilliseconds.map(
                IOSRuntimeTraceValue.double) ?? .null,
        ]
    }
}

/// 当前 peer 独占固定 timing 槽位和 feedback ring；SDK 回调只更新有界事实。
final class StreamingFrameFeedbackSession: @unchecked Sendable {
    let preventResolutionDrops: Bool
    static let maximumDecodeObservations = 128
    static let maximumPendingFrames = 32
    static let maximumFrameAgeMilliseconds: Double = 500

    private struct DecodeObservation {
        let key: UInt32
        let submittedAtMilliseconds: Double
        var decodedAtMilliseconds: Double?
        var sequence: UInt64 = 0
        var cadence: StreamingFrameInterpolationCadence.Observation?
    }

    private let lock = NSLock()
    private var active = true
    private var slots: [DecodeObservation?] = Array(
        repeating: nil, count: maximumDecodeObservations)
    private var indices: [UInt32: Int] = [:]
    private var freeSlots = Array((0..<maximumDecodeObservations).reversed())
    private var pending = StreamingBoundedRing<StreamingPresentedFrameFeedback>(
        capacity: maximumPendingFrames)
    private var discardedDecodeCount = 0
    private var discardedFeedbackCount = 0
    private var sentFrameCount = 0
    private var decoderCreateCount = 0
    private var decoderReleaseCount = 0
    private var lastDecoderImplementation: String?
    private var lastDecodeDurationMilliseconds: Double?
    private var lastDecodedToRenderMilliseconds: Double?
    private var lastWireDecodeDurationMilliseconds: Double?
    private var lastWireDecodedToRenderMilliseconds: Double?
    private var availableHandler: (@Sendable () -> Void)?
    private var sourceCadence = StreamingFrameInterpolationCadence()
    private var previousDecodedSource: (timestamp: UInt32, atMs: Double)?
    private var decodeSequence: UInt64 = 0
    private var lastExpiredAtMs: Double = 0

    init(preventResolutionDrops: Bool = false) {
        self.preventResolutionDrops = preventResolutionDrops
        indices.reserveCapacity(Self.maximumDecodeObservations)
        freeSlots.reserveCapacity(Self.maximumDecodeObservations)
    }

    func setAvailableHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { availableHandler = handler }
    }

    func recordDecoderCreated(implementation: String) {
        lock.withLock {
            decoderCreateCount += 1
            lastDecoderImplementation = implementation
        }
    }

    func recordDecoderReleased() { lock.withLock { decoderReleaseCount += 1 } }

    func decodeStarted(serverDataKey: UInt32, atMilliseconds: Double) {
        guard validTime(atMilliseconds) else { return }
        lock.withLock {
            guard active else { return }
            expire(atMilliseconds: atMilliseconds)
            if removeObservation(serverDataKey) != nil { discardedDecodeCount += 1 }
            if freeSlots.isEmpty {
                var oldest: Int?
                for index in slots.indices where slots[index] != nil {
                    if oldest == nil
                        || slots[index]!.submittedAtMilliseconds
                            < slots[oldest!]!.submittedAtMilliseconds
                    {
                        oldest = index
                    }
                }
                if let oldest {
                    _ = removeObservation(slots[oldest]!.key)
                    discardedDecodeCount += 1
                }
            }
            guard let index = freeSlots.popLast() else { return }
            indices[serverDataKey] = index
            slots[index] = DecodeObservation(
                key: serverDataKey, submittedAtMilliseconds: atMilliseconds)
        }
    }

    func decodeCompleted(serverDataKey: UInt32, atMilliseconds: Double) {
        guard validTime(atMilliseconds) else { return }
        lock.withLock {
            guard active, let index = indices[serverDataKey], var observation = slots[index],
                observation.decodedAtMilliseconds == nil,
                atMilliseconds >= observation.submittedAtMilliseconds,
                atMilliseconds - observation.submittedAtMilliseconds
                    <= Self.maximumFrameAgeMilliseconds
            else { return }
            observation.decodedAtMilliseconds = atMilliseconds
            decodeSequence &+= 1
            observation.sequence = decodeSequence
            if let previous = previousDecodedSource {
                _ = sourceCadence.observe(
                    previous: previous.timestamp, current: serverDataKey,
                    arrivalIntervalMs: atMilliseconds - previous.atMs,
                    maxDisplayRefreshHz: Int.max)
                observation.cadence = sourceCadence.observation
            }
            previousDecodedSource = (serverDataKey, atMilliseconds)
            slots[index] = observation
            lastDecodeDurationMilliseconds = atMilliseconds - observation.submittedAtMilliseconds
        }
    }

    func decodeFailed(serverDataKey: UInt32) {
        lock.withLock { if removeObservation(serverDataKey) != nil { discardedDecodeCount += 1 } }
    }

    func takeDecodedTiming(serverDataKey: UInt32, nowMilliseconds: Double)
        -> StreamingFrameDecodeTiming?
    {
        guard validTime(nowMilliseconds) else { return nil }
        return lock.withLock {
            guard active else { return nil }
            expire(atMilliseconds: nowMilliseconds)
            guard let index = indices[serverDataKey], let observation = slots[index],
                let decoded = observation.decodedAtMilliseconds, nowMilliseconds >= decoded,
                nowMilliseconds - observation.submittedAtMilliseconds
                    <= Self.maximumFrameAgeMilliseconds
            else { return nil }
            _ = removeObservation(serverDataKey)
            return .init(
                serverDataKey: serverDataKey,
                submittedAtMilliseconds: observation.submittedAtMilliseconds,
                decodedAtMilliseconds: decoded, decodeSequence: observation.sequence,
                sourceCadence: observation.cadence)
        }
    }

    func recordRendered(timing: StreamingFrameDecodeTiming, atMilliseconds: Double) {
        guard validTime(atMilliseconds), validTime(timing.submittedAtMilliseconds),
            validTime(timing.decodedAtMilliseconds),
            timing.decodedAtMilliseconds >= timing.submittedAtMilliseconds,
            atMilliseconds >= timing.decodedAtMilliseconds,
            atMilliseconds - timing.submittedAtMilliseconds <= Self.maximumFrameAgeMilliseconds
        else { return }
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            guard active else { return nil }
            expire(atMilliseconds: atMilliseconds)
            if pending.append(.init(timing: timing, renderedAtMilliseconds: atMilliseconds)) != nil
            {
                discardedFeedbackCount += 1
            }
            lastDecodeDurationMilliseconds =
                timing.decodedAtMilliseconds - timing.submittedAtMilliseconds
            lastDecodedToRenderMilliseconds = atMilliseconds - timing.decodedAtMilliseconds
            return availableHandler
        }
        handler?()
    }

    func copyPendingFrames(
        into result: inout [StreamingPresentedFrameFeedback], maximumCount: Int,
        nowMilliseconds: Double
    ) {
        result.removeAll(keepingCapacity: true)
        guard validTime(nowMilliseconds), maximumCount > 0 else { return }
        lock.withLock {
            guard active else { return }
            expire(atMilliseconds: nowMilliseconds)
            result.reserveCapacity(min(maximumCount, 29))
            pending.forEach(maximumCount: min(maximumCount, 29)) {
                if $0.renderedAtMilliseconds <= nowMilliseconds,
                    nowMilliseconds - $0.timing.submittedAtMilliseconds
                        <= Self.maximumFrameAgeMilliseconds
                {
                    result.append($0)
                }
            }
        }
    }

    func pendingFrames(maximumCount: Int, nowMilliseconds: Double)
        -> [StreamingPresentedFrameFeedback]
    {
        var result: [StreamingPresentedFrameFeedback] = []
        copyPendingFrames(
            into: &result, maximumCount: maximumCount, nowMilliseconds: nowMilliseconds)
        return result
    }

    func markSent(_ frames: [StreamingPresentedFrameFeedback], wirePayload: Data? = nil) {
        lock.withLock {
            guard active else { return }
            for _ in 0..<pending.count {
                guard let value = pending.removeFirst() else { break }
                if !frames.contains(value) { pending.append(value) }
            }
            sentFrameCount += frames.count
            if let frame = frames.last, let wirePayload, wirePayload.count >= 15 + frames.count * 28
            {
                let offset = 15 + (frames.count - 1) * 28
                func word(_ position: Int) -> UInt32 {
                    (0..<4).reduce(UInt32(0)) {
                        $0 | UInt32(wirePayload[position + $1]) << (8 * $1)
                    }
                }
                if word(offset) == frame.timing.serverDataKey {
                    lastWireDecodeDurationMilliseconds = Double(
                        word(offset + 12) &- word(offset + 8))
                    lastWireDecodedToRenderMilliseconds = Double(
                        word(offset + 16) &- word(offset + 12))
                }
            }
        }
    }

    func invalidate() {
        lock.withLock {
            active = false
            availableHandler = nil
            for index in slots.indices { slots[index] = nil }
            indices.removeAll(keepingCapacity: true)
            pending.removeAll()
        }
    }

    func snapshot() -> StreamingFrameFeedbackSnapshot {
        lock.withLock {
            var result = StreamingFrameFeedbackSnapshot(
                isActive: active, preventResolutionDrops: preventResolutionDrops,
                decodeObservationCount: indices.count, pendingFrameCount: pending.count,
                discardedDecodeCount: discardedDecodeCount,
                discardedFeedbackCount: discardedFeedbackCount,
                sentFrameCount: sentFrameCount,
                lastDecodeDurationMilliseconds: lastDecodeDurationMilliseconds,
                lastDecodedToRenderMilliseconds: lastDecodedToRenderMilliseconds,
                lastWireDecodeDurationMilliseconds: lastWireDecodeDurationMilliseconds,
                lastWireDecodedToRenderMilliseconds: lastWireDecodedToRenderMilliseconds)
            result.decoderCreateCount = decoderCreateCount
            result.decoderReleaseCount = decoderReleaseCount
            result.decoderImplementation = lastDecoderImplementation
            return result
        }
    }

    private func removeObservation(_ key: UInt32) -> DecodeObservation? {
        guard let index = indices.removeValue(forKey: key) else { return nil }
        let value = slots[index]
        slots[index] = nil
        freeSlots.append(index)
        return value
    }

    private func expire(atMilliseconds: Double) {
        // 128槽与32条反馈的到期扫描最多10Hz；单帧取出仍直接校验自身年龄。
        guard atMilliseconds - lastExpiredAtMs >= 100 else { return }
        lastExpiredAtMs = atMilliseconds
        for index in slots.indices {
            if let value = slots[index],
                atMilliseconds - value.submittedAtMilliseconds > Self.maximumFrameAgeMilliseconds
            {
                _ = removeObservation(value.key)
                discardedDecodeCount += 1
            }
        }
        for _ in 0..<pending.count {
            guard let value = pending.removeFirst() else { break }
            if atMilliseconds - value.timing.submittedAtMilliseconds
                > Self.maximumFrameAgeMilliseconds
            {
                discardedFeedbackCount += 1
            } else {
                pending.append(value)
            }
        }
    }

    private func validTime(_ time: Double) -> Bool { time.isFinite && time >= 0 }
}

/// 转发同一个默认解码器，持续观测当前 peer 的提交和解码回调。


struct XboxStreamFrameFeedback { var serverDataKey: UInt32; var arrivalTimeMs: Double; var submittedTimeMs: Double; var decodedTimeMs: Double; var renderedTimeMs: Double }

final class PipelineSmokeTests: XCTestCase {

    @objc func testPipelineClockFreshnessPreservesBaselineAndPresentationTicket() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        let clock = StreamingDisplayClockSnapshot(
            epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
            intervalMs: 8.333, sampleCount: 8, maximumHz: 120)
        XCTAssertFalse(scheduler.updateDisplay(clock, at: 500, profile: .balanced))
        let budgetEpoch = scheduler.pipelineSnapshot.budgetEpoch
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 532, requestedMs: 514), submittedMs: 500,
                deliveredAtMs: 500, baselineEligible: true))
        scheduler.completed(ticket, succeeded: true, atMs: 502)
        XCTAssertFalse(scheduler.updateDisplay(clock, at: 800, profile: .balanced))
        XCTAssertEqual(scheduler.actualRefreshHz, 0)
        XCTAssertEqual(scheduler.pipelineSnapshot.confirmedRefreshHz, 120)
        XCTAssertEqual(scheduler.pipelineSnapshot.clockSampleAgeMs, 300)
        XCTAssertEqual(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
        XCTAssertTrue(scheduler.hasBaseline)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 800, generationBudgetMs: 8, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "clock-unavailable")
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 800), 0)
        XCTAssertTrue(scheduler.presented(ticket, atMs: 532))
        XCTAssertTrue(scheduler.acceptsCost(ticket))
        XCTAssertEqual(scheduler.snapshot, .init())
        var recovered = clock
        recovered.sampledAtMs = 810
        XCTAssertFalse(scheduler.updateDisplay(recovered, at: 810, profile: .balanced))
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 810, generationBudgetMs: 8, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineFrozenAgeMs, 32)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 8)
        XCTAssertEqual(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
    }

    @objc func testPipelineConfirmedRefreshAndProfileRetireBudgetPreservingActualPresent() throws {
        for changeProfile in [false, true] {
            var scheduler = StreamingPresentationScheduler()
            try warmPipeline(&scheduler)
            let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
            let ticket = try XCTUnwrap(
                scheduler.commit(
                    reservation, kind: .original, sourceID: 1,
                    timing: .init(targetMs: 532, requestedMs: 514), submittedMs: 500,
                    deliveredAtMs: 500, baselineEligible: true))
            let budgetEpoch = scheduler.pipelineSnapshot.budgetEpoch
            let lastClientAge = scheduler.pipelineSnapshot.clientAgeMs
            XCTAssertTrue(
                scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: 510, nextDisplayAtMs: 526.667,
                        intervalMs: changeProfile ? 8.333 : 16.667,
                        sampleCount: 8, maximumHz: 120),
                    at: 510, profile: changeProfile ? .smooth : .balanced))
            XCTAssertGreaterThan(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
            XCTAssertFalse(scheduler.acceptsCost(ticket))
            scheduler.completed(ticket, succeeded: true, atMs: 502)
            XCTAssertTrue(scheduler.presented(ticket, atMs: 534))
            XCTAssertEqual(scheduler.pipelineSnapshot.retiredBudgetPresentCount, 1)
            XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 0)
            XCTAssertEqual(scheduler.clock.sampleCount, 0)
            XCTAssertEqual(scheduler.pipelineSnapshot.clientAgeMs, lastClientAge)
            XCTAssertEqual(scheduler.snapshot, .init())
            XCTAssertFalse(scheduler.presented(ticket, atMs: 532))
        }
    }

    @objc func testPipelineRetiredScopeAndInvalidTimeHaveSeparateCounters() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.reset()
        XCTAssertFalse(scheduler.presented(ticket, atMs: 30))
        scheduler.completed(ticket, succeeded: true, atMs: 4)
        XCTAssertEqual(scheduler.pipelineSnapshot.retiredScopePresentCount, 1)
        XCTAssertEqual(scheduler.pipelineSnapshot.invalidPresentationTimeCount, 0)
        let current = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let invalid = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: .init(targetMs: 60, requestedMs: 42), submittedMs: 32))
        scheduler.completed(invalid, succeeded: true, atMs: 34)
        XCTAssertFalse(scheduler.presented(invalid, atMs: nil))
        XCTAssertEqual(scheduler.pipelineSnapshot.invalidPresentationTimeCount, 1)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    private func warmPipeline(
        _ scheduler: inout StreamingPresentationScheduler, refreshHz: Int = 120,
        baseAgeMs: Double = 32
    ) throws {
        for index in 0..<8 {
            let arrival = 10 + Double(index) * 35
            _ = scheduler.updateDisplay(
                .init(
                    epoch: 1, sampledAtMs: arrival,
                    nextDisplayAtMs: arrival + 1_000 / Double(refreshHz),
                    intervalMs: 1_000 / Double(refreshHz),
                    sampleCount: 8, maximumHz: 120), at: arrival, profile: .balanced)
            let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
            let ticket = try XCTUnwrap(
                scheduler.commit(
                    reservation, kind: .original,
                    sourceID: UInt64(10_000 + index),
                    timing: .init(
                        targetMs: arrival + baseAgeMs, requestedMs: arrival + baseAgeMs - 18),
                    submittedMs: arrival, deliveredAtMs: arrival, baselineEligible: true))
            scheduler.completed(ticket, succeeded: true, atMs: arrival + 2)
            scheduler.presented(ticket, atMs: arrival + baseAgeMs)
        }
    }

    @objc func testPipelineRetiredEpochReleasesResourcesAndIsolatesCosts() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let old = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 130, requestedMs: 112), submittedMs: 100,
                deliveredAtMs: 100, baselineEligible: true))
        scheduler.updateFormat(epoch: 2)
        XCTAssertFalse(scheduler.acceptsCost(old))
        scheduler.completed(old, succeeded: true, atMs: 105)
        XCTAssertTrue(scheduler.presented(old, atMs: 130))
        XCTAssertEqual(scheduler.snapshot, .init())
        XCTAssertFalse(scheduler.hasBaseline)
        XCTAssertEqual(scheduler.pipelineSnapshot.retiredBudgetPresentCount, 1)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 0)
        XCTAssertEqual(scheduler.clock.sampleCount, 0)
    }

    @objc func testPipelineFormatChangeRenewsAcquiredDrawableWithoutRetry() throws {
        var scheduler = StreamingPresentationScheduler()
        let old = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        scheduler.updateFormat(epoch: 2)
        let current = try XCTUnwrap(scheduler.renewAcquisition(old))
        XCTAssertEqual(current.identifier, old.identifier)
        XCTAssertNotEqual(current.generation, old.generation)
        let ticket = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: .init(targetMs: 10, requestedMs: 10), submittedMs: 1))
        scheduler.completed(ticket, succeeded: true, atMs: 3)
        scheduler.presented(ticket, atMs: 10)
        XCTAssertEqual(scheduler.snapshot, .init())
        scheduler.updateOriginalPolicy(generationConfigured: false, spatialConfigured: true)
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "spatial-only")
        XCTAssertEqual(scheduler.pipelineSnapshot.clientAgeCapMs, 50)
    }

    @objc func testPipelineDisplayClockUsesActualRateAndExpires() {
        let bridge = StreamingDisplayClockBridge()
        bridge.reset(maximumHz: 120)
        for index in 0..<3 {
            bridge.observe(
                timestampMs: 100 + Double(index) * 8.333, targetMs: 108.333 + Double(index) * 8.333)
        }
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 125), 120)
        let epoch = bridge.snapshot.epoch
        for index in 0..<3 {
            bridge.observe(
                timestampMs: 150 + Double(index) * 16.667,
                targetMs: 166.667 + Double(index) * 16.667)
        }
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 190), 60)
        XCTAssertGreaterThan(bridge.snapshot.epoch, epoch)
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 500), 0)
    }

    @objc func testPipelineCostWindowBoundsAndExpiresSamples() {
        var costs = StreamingPipelineCostWindow()
        for index in 0..<200 { costs.observe(3, at: Double(index) * 10) }
        costs.observe(.infinity, at: 2_000)
        XCTAssertEqual(costs.count, 32)
        XCTAssertEqual(costs.estimate(at: 2_000, initial: 8), 3)
        XCTAssertEqual(costs.estimate(at: 4_000, initial: 8), 8)
    }

    @objc func testPipelineGovernorUsesWindowsAndThermalMemoryLimits() {
        var governor = StreamingEnhancementGovernor()
        for second in 0..<4 {
            governor.update(at: 100 + Double(second) * 1_000, thermalLevel: 0)
            for _ in 0..<60 { governor.observe(overBudget: true) }
        }
        XCTAssertEqual(governor.level, 1)
        XCTAssertFalse(governor.allowsGeneratedSR)
        governor.update(at: 5_100, thermalLevel: 2)
        XCTAssertFalse(governor.mayGenerate(at: 5_100))
        governor.memoryPressure(at: 5_100)
        governor.update(at: 6_100, thermalLevel: 0)
        XCTAssertFalse(governor.mayGenerate(at: 6_100))
        XCTAssertTrue(governor.mayGenerate(at: 8_200))
        XCTAssertEqual(governor.workResolution(.p1080), .p540)
    }

    @objc func testPipelineSpatialMemoryIncludesRetiredLeases() {
        let memory = StreamingSpatialMemoryBudget(capacity: 100)
        var original: StreamingSpatialMemoryLease? = memory.reserve(60)
        var generated: StreamingSpatialMemoryLease? = memory.reserve(40)
        XCTAssertNotNil(original)
        XCTAssertNotNil(generated)
        XCTAssertNil(memory.reserve(1))
        XCTAssertEqual(memory.allocatedBytes, 100)
        original = nil
        XCTAssertEqual(memory.allocatedBytes, 40)
        generated = nil
        XCTAssertEqual(memory.allocatedBytes, 0)
    }

    @objc func testPipelineLatencyPolicyPersistenceAndBudget() throws {
        let legacy = try JSONDecoder().decode(MobilePicturePreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.enhancementLatencyPolicy, .balanced)
        var value = legacy
        value.enhancementLatencyPolicy = .smooth
        XCTAssertEqual(
            try JSONDecoder().decode(
                MobilePicturePreferences.self, from: JSONEncoder().encode(value)),
            value)
        XCTAssertEqual(
            MobileEnhancementLatencyPolicy.lowLatency.additionalHoldMs(sourceIntervalMs: 33.333), 0)
        XCTAssertEqual(
            MobileEnhancementLatencyPolicy.balanced.additionalHoldMs(sourceIntervalMs: 16.666),
            8.333,
            accuracy: 0.001)
    }

    @objc func testPipelineBaselineFreezeFormatAndRefreshIsolation() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 500, generationBudgetMs: 4.25, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineAgeMs, 32)
        XCTAssertLessThanOrEqual(scheduler.pipelineSnapshot.additionalHoldMs, 8.334)
        scheduler.updateFormat(epoch: 2)
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 516.667, generationBudgetMs: 4.25, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.formatEpoch, 2)
        XCTAssertEqual(scheduler.actualRefreshHz, 120)
    }

    @objc func testPipelineThroughputAndInsufficientRefreshProtectOriginal() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 500, profile: .balanced)
        scheduler.observeCandidate(20, gpuMs: 20, at: 500)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 500, generationBudgetMs: 4, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertGreaterThan(scheduler.pipelineSnapshot.estimatedGpuMsPerSecond, 800)
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 500), 0)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 2, sampledAtMs: 520, nextDisplayAtMs: 536.667,
                intervalMs: 16.667, sampleCount: 8, maximumHz: 120), at: 520, profile: .balanced)
        XCTAssertEqual(scheduler.actualRefreshHz, 60)
        XCTAssertFalse(scheduler.canStartGeneration)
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

    @objc func testInterpolationPairingRequiresSubmittedIdentityAndOrderedTarget() {
        let missing = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: nil, generatedTargetMs: 120)
        XCTAssertEqual(missing.rejection, .previousOriginalIdentityMismatch)
        let replaced = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 2, targetMs: 100), generatedTargetMs: 120)
        XCTAssertEqual(replaced.rejection, .previousOriginalIdentityMismatch)
        let unordered = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 120), generatedTargetMs: 120)
        XCTAssertEqual(unordered.rejection, .previousOriginalTargetUnordered)
        let admitted = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 100), generatedTargetMs: 120)
        XCTAssertNil(admitted.rejection)
    }

    @objc func testInterpolationReanchoredPairUsesCommittedOriginalMidpoint() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let interval = Double(ticks) / 90
            let first = timeline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 100,
                presentationAdvanceMs: 16)
            let submitted = StreamingFrameInterpolationOriginalSubmission(
                id: 2, targetMs: first.originalAtMs)
            let plan = timeline.schedule(
                previousID: 2, sourceID: 3, mode: mode, ticks: ticks,
                arrivalMs: 100 + interval * 0.2, presentationAdvanceMs: 16,
                previousOriginal: submitted)
            // 重锚沿两张已排程原帧的逻辑目标取中点。
            XCTAssertGreaterThan(plan.generatedAtMs, submitted.targetMs)
            XCTAssertLessThan(plan.generatedAtMs, plan.originalAtMs)
            XCTAssertEqual(
                plan.generatedAtMs, (submitted.targetMs + plan.originalAtMs) / 2, accuracy: 0.001)
            XCTAssertNil(
                StreamingFrameInterpolationPairing(
                    previousID: 2, submitted: submitted,
                    generatedTargetMs: plan.generatedAtMs
                ).rejection)
            XCTAssertLessThanOrEqual(
                plan.originalRequestAtMs - (100 + interval * 0.2), interval * 1.5 + 0.001)
        }
    }

    @objc func testInterpolationMidpointKeepsIdentityAndCapacityGates() {
        var timeline = StreamingFrameInterpolationTimeline()
        let plan = timeline.schedule(
            previousID: 3, sourceID: 4, mode: .fps30To60, ticks: 3_000, arrivalMs: 100,
            previousOriginal: .init(id: 2, targetMs: 110))
        XCTAssertEqual(plan.originalAtMs - plan.generatedAtMs, 50.0 / 3, accuracy: 0.001)
        XCTAssertEqual(
            StreamingFrameInterpolationPairing(
                previousID: 3, submitted: .init(id: 2, targetMs: 110),
                generatedTargetMs: plan.generatedAtMs
            ).rejection, .previousOriginalIdentityMismatch)
        let full = timeline.schedule(
            previousID: 4, sourceID: 5, mode: .fps30To60, ticks: 3_000, arrivalMs: 101,
            previousOriginal: .init(id: 4, targetMs: 200))
        XCTAssertLessThanOrEqual(full.originalAtMs, 151.001)
        XCTAssertEqual(
            StreamingFrameInterpolationPairing(
                previousID: 4, submitted: .init(id: 4, targetMs: 200),
                generatedTargetMs: full.generatedAtMs
            ).rejection, .previousOriginalTargetUnordered)
    }

    @objc func testInterpolationMeasuredBudgetReducesLookaheadWithUsableDeadline() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let advance = mode.isHighFrameRate ? 6.0 : 12.0
            let budget = mode.isHighFrameRate ? 2.0 : 4.0
            var baseline = StreamingFrameInterpolationTimeline()
            let old = baseline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks,
                arrivalMs: 100, presentationAdvanceMs: advance)
            var measured = StreamingFrameInterpolationTimeline()
            let plan = measured.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 100,
                presentationAdvanceMs: advance, generationBudgetMs: budget)
            let deadline = StreamingFrameInterpolationDeadline(
                sourceID: 2, targetPresentAtMs: plan.generatedAtMs, mode: mode,
                presentationAdvanceMs: plan.presentationAdvanceMs)
            XCTAssertLessThan(plan.originalAtMs, old.originalAtMs)
            XCTAssertGreaterThan(deadline.atMs - 100, budget)
            XCTAssertLessThanOrEqual(plan.originalRequestAtMs - 100, Double(ticks) / 90 * 1.5)
        }
    }

    @objc func testInterpolationOriginalSubmitWindowSurvivesBurstDelivery() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let interval = Double(ticks) / 90
            var arrival = 100.0
            for index in 1...120 {
                arrival += index.isMultiple(of: 2) ? interval * 2 - 1 : 1
                let plan = timeline.schedule(
                    previousID: UInt64(index), sourceID: UInt64(index + 1), mode: mode,
                    ticks: ticks, arrivalMs: arrival, presentationAdvanceMs: 16)
                XCTAssertLessThanOrEqual(
                    plan.originalRequestAtMs - arrival, interval * 1.5 + 0.001)
                XCTAssertLessThanOrEqual(
                    plan.originalRequestAtMs
                        - StreamingFrameInterpolationTimeline.originalSubmitLeadMs(for: interval)
                        - arrival, 0.001)
                XCTAssertGreaterThan(plan.generatedAtMs - plan.presentationAdvanceMs, arrival)
                XCTAssertLessThanOrEqual(plan.presentationAdvanceMs, 20)
            }
        }
    }

    @objc func testInterpolationPresentationClockLearnsSharedDelayAndRejectsLongTail() {
        var clock = StreamingFrameInterpolationPresentationClock()
        for index in 0..<12 {
            let requested = Double(index) * 33
            clock.observe(requestedAtMs: requested, presentedAtMs: requested + 16)
        }
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs(for: .fps30To60), 16, accuracy: 0.001)
        XCTAssertEqual(clock.advanceMs(for: .fps60To120), 16, accuracy: 0.001)
        clock.observe(requestedAtMs: 400, presentedAtMs: 900)
        clock.observe(requestedAtMs: 10, presentedAtMs: 26)
        clock.observe(requestedAtMs: .nan, presentedAtMs: 1_000)
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs, 16, accuracy: 0.001)
    }

    @objc func testInterpolationCalibratedRequestHasRealProcessingDeadline() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var clock = StreamingFrameInterpolationPresentationClock()
            let delay = mode.isHighFrameRate ? 6.0 : 16.0
            for index in 0..<3 {
                let requested = Double(index) * 100
                clock.observe(requestedAtMs: requested, presentedAtMs: requested + delay)
            }
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let plan = timeline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 400,
                presentationAdvanceMs: clock.advanceMs(for: mode))
            let request = plan.generatedAtMs - plan.presentationAdvanceMs
            let deadline = StreamingFrameInterpolationDeadline(
                sourceID: 2, targetPresentAtMs: plan.generatedAtMs, mode: mode,
                presentationAdvanceMs: plan.presentationAdvanceMs)
            XCTAssertGreaterThan(deadline.atMs - 400, 5)
            XCTAssertTrue(deadline.allows(2, nowMs: 405))
            XCTAssertFalse(deadline.allows(2, nowMs: request))
            XCTAssertFalse(deadline.allows(3, nowMs: 405))
            XCTAssertEqual(request + delay, plan.generatedAtMs, accuracy: 0.001)
        }
    }

    @objc func testInterpolationTelemetryProjectsClockAndResetsWithSurface() throws {
        let telemetry = StreamingDisplayTelemetry()
        let scope = StreamExecutionScope(renderEpoch: 1, surfaceRevision: 2)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 2, active: true, surfaceReady: true)
        telemetry.recordFrameInterpolation(.attempted, scope: scope)
        _ = telemetry.recordDrawablePresent(
            submittedAt: 70, presentedAt: 100, frameID: 1, targetAtMs: 100, requestedAtMs: 84)
        telemetry.recordFrameInterpolation(
            .presented(
                .init(
                    sourceFrameID: 2, targetAtMs: 117, submittedAtMs: 99,
                    presentedAtMs: 117, requestedAtMs: 101)), scope: scope)
        _ = telemetry.recordDrawablePresent(
            submittedAt: 102, presentedAt: 133, frameID: 2, targetAtMs: 133, requestedAtMs: 117)
        telemetry.recordFrameInterpolation(
            .presentationClock(advanceMs: 16, sampleCount: 3), scope: scope)
        let snapshot = telemetry.currentSnapshot()
        XCTAssertEqual(snapshot.drawablePresentCount, 2)
        XCTAssertEqual(snapshot.generatedDrawablePresentCount, 1)
        XCTAssertEqual(snapshot.lastDisplayedFrameID, 2)
        XCTAssertEqual(snapshot.frameInterpolation?.presentationClockSampleCount, 3)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 3, active: true, surfaceReady: true)
        XCTAssertNil(telemetry.currentSnapshot().frameInterpolation)
    }

    @objc func testPresentationSchedulerContinuousCadenceWithMeasuredPhase() throws {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var scheduler = StreamingPresentationScheduler()
            try warmPipeline(&scheduler, refreshHz: mode.requiredDisplayRefreshHz)
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let interval = Double(ticks) / 90
            let budget = mode.isHighFrameRate ? 6.25 : 4.25
            let phase = 18.53
            var events: [(atMs: Double, ticket: StreamingPresentationScheduler.Ticket, gpu: Bool)] =
                []
            var admitted = 0
            var originals = 0
            func drain(until atMs: Double) {
                events.sort { $0.atMs < $1.atMs }
                while let event = events.first, event.atMs <= atMs {
                    events.removeFirst()
                    if event.gpu {
                        scheduler.completed(event.ticket, succeeded: true, atMs: event.atMs)
                    } else {
                        scheduler.presented(event.ticket, atMs: event.atMs)
                    }
                }
            }
            for index in 1...180 {
                let arrival = 500 + Double(index) * interval
                _ = scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: arrival, nextDisplayAtMs: arrival + interval / 2,
                        intervalMs: interval / 2, sampleCount: 8, maximumHz: 120), at: arrival,
                    profile: .balanced)
                drain(until: arrival + 0.4)
                let plan = scheduler.schedule(
                    previousID: UInt64(index - 1), sourceID: UInt64(index), mode: mode,
                    ticks: ticks, arrivalMs: arrival, generationBudgetMs: budget,
                    originalGpuBudgetMs: 4.5)
                XCTAssertLessThanOrEqual(
                    plan.originalAtMs - arrival, scheduler.pipelineSnapshot.clientAgeCapMs + 0.001)
                let deadline = scheduler.generatedDeadline(for: plan)
                let pairing = scheduler.pairing(
                    previousID: UInt64(index - 1), targetMs: plan.generatedAtMs,
                    requestedMs: plan.generatedRequestAtMs)
                var submittedAt = arrival + budget + 0.4
                drain(until: submittedAt)
                if pairing.rejection == nil, deadline.atMs - (arrival + 0.4) > budget,
                    scheduler.canSubmitGenerated
                {
                    var candidate = scheduler.reserveDrawable(capacity: 3)
                    while candidate == nil, let next = events.min(by: { $0.atMs < $1.atMs }),
                        next.atMs < deadline.atMs
                    {
                        submittedAt = max(submittedAt, next.atMs)
                        drain(until: submittedAt)
                        candidate = scheduler.reserveDrawable(capacity: 3)
                    }
                    if let reservation = candidate {
                        if let ticket = scheduler.commit(
                            reservation, kind: .generated, sourceID: UInt64(index),
                            timing: .init(
                                targetMs: plan.generatedAtMs, requestedMs: plan.generatedRequestAtMs
                            ),
                            submittedMs: submittedAt)
                        {
                            events.append((submittedAt + 1, ticket, true))
                            events.append((ticket.requestedMs + phase, ticket, false))
                            if index > 20 { admitted += 1 }
                        } else {
                            scheduler.cancelAcquisition(reservation)
                        }
                    }
                }
                submittedAt += 0.1
                drain(until: submittedAt)
                var originalReservation = scheduler.reserveDrawable(capacity: 3)
                while originalReservation == nil, let next = events.min(by: { $0.atMs < $1.atMs }) {
                    submittedAt = max(submittedAt, next.atMs)
                    drain(until: submittedAt)
                    originalReservation = scheduler.reserveDrawable(capacity: 3)
                }
                let reservation = try XCTUnwrap(originalReservation)
                XCTAssertLessThan(
                    submittedAt + 4.5, plan.originalRequestAtMs + 0.001,
                    "original GPU ready before request, frame \(index), mode \(mode)")
                let timing = scheduler.originalTiming(for: UInt64(index), nowMs: submittedAt)
                let ticket = try XCTUnwrap(
                    scheduler.commit(
                        reservation, kind: .original, sourceID: UInt64(index), timing: timing,
                        submittedMs: submittedAt))
                events.append((submittedAt + 4.5, ticket, true))
                events.append((ticket.requestedMs + phase, ticket, false))
                XCTAssertLessThanOrEqual(
                    ticket.requestedMs + phase - arrival,
                    scheduler.pipelineSnapshot.clientAgeCapMs + 0.001)
                originals += 1
                XCTAssertLessThanOrEqual(scheduler.snapshot.drawableReservations, 3)
            }
            drain(until: 10_000)
            XCTAssertEqual(scheduler.snapshot, .init())
            XCTAssertEqual(originals, 180)
            XCTAssertGreaterThanOrEqual(admitted, 150, "mode \(mode)")
            print(
                "CONTINUOUS_SCHEDULER mode=\(mode) originals=\(originals) generatedSteady=\(admitted)/160"
            )
            XCTAssertEqual(scheduler.clock.advanceMs(for: mode), phase, accuracy: 0.001)
        }
    }

    @objc func testPresentationSchedulerSeparatesGpuAndDrawableCapacity() throws {
        var scheduler = StreamingPresentationScheduler()
        let first = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                first, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        let acquiring = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        XCTAssertNil(scheduler.reserveDrawable(capacity: 2))
        scheduler.completed(ticket, succeeded: true)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 0)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 2)
        scheduler.presented(ticket, atMs: 30)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 1)
        scheduler.cancelAcquisition(acquiring)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    @objc func testPresentationSchedulerReservesOriginalOpportunityAtCapacity() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let original = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 130, requestedMs: 112), submittedMs: 100))
        scheduler.completed(original, succeeded: true)
        let plan = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 110, generationBudgetMs: 6.25, originalGpuBudgetMs: 4.5)
        let candidate = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        XCTAssertFalse(scheduler.allowsGenerated(using: candidate))
        XCTAssertNil(
            scheduler.commit(
                candidate, kind: .generated, sourceID: 2,
                timing: .init(targetMs: plan.generatedAtMs, requestedMs: plan.generatedRequestAtMs),
                submittedMs: 117))
        XCTAssertNotNil(
            scheduler.commit(
                candidate, kind: .original, sourceID: 2,
                timing: scheduler.originalTiming(for: 2, nowMs: 117), submittedMs: 117))
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 2)
        XCTAssertEqual(scheduler.lastOriginalSubmission?.id, 2)
    }

    @objc func testPresentationSchedulerPresentedBeforeCompletionAndFailure() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.presented(ticket, atMs: 30)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 0)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 1)
        scheduler.completed(ticket, succeeded: true)
        scheduler.completed(ticket, succeeded: true)
        XCTAssertEqual(scheduler.snapshot, .init())
        let failed = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let failedTicket = try XCTUnwrap(
            scheduler.commit(
                failed, kind: .original, sourceID: 2,
                timing: .init(targetMs: 60, requestedMs: 42), submittedMs: 32))
        scheduler.completed(failedTicket, succeeded: false)
        XCTAssertNil(scheduler.lastOriginalSubmission)
        XCTAssertFalse(scheduler.presented(failedTicket, atMs: 60))
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    @objc func testPresentationSchedulerResetKeepsOldResourcesAndIsolatesClock() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let old = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.reset()
        XCTAssertEqual(scheduler.snapshot.retiredDrawableReservations, 1)
        let current = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let new = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: scheduler.originalTiming(for: 2, nowMs: 15), submittedMs: 15))
        scheduler.completed(old, succeeded: false)
        XCTAssertFalse(scheduler.presented(old, atMs: 30))
        XCTAssertEqual(scheduler.lastOriginalSubmission?.id, 2)
        XCTAssertEqual(scheduler.clock.sampleCount, 0)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 1)
        scheduler.presented(new, atMs: 32)
        scheduler.completed(new, succeeded: true)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    @objc func testPresentationSchedulerRequestOrderAndImmutableTicket() throws {
        var scheduler = StreamingPresentationScheduler()
        let first = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let original = try XCTUnwrap(
            scheduler.commit(
                first, kind: .original, sourceID: 1,
                timing: .init(targetMs: 120, requestedMs: 102), submittedMs: 95))
        let plan = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 110, generationBudgetMs: 6.25, originalGpuBudgetMs: 4.5)
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        XCTAssertNil(
            scheduler.commit(
                reservation, kind: .generated, sourceID: 2,
                timing: .init(targetMs: plan.generatedAtMs, requestedMs: 101), submittedMs: 111))
        scheduler.beginSource()
        XCTAssertNil(
            scheduler.commit(
                reservation, kind: .generated, sourceID: 2,
                timing: .init(targetMs: plan.generatedAtMs, requestedMs: 121), submittedMs: 111))
        let next = scheduler.originalTiming(for: 3, nowMs: 100)
        XCTAssertGreaterThan(next.requestedMs, original.requestedMs)
        XCTAssertEqual(original.targetMs, 120)
        XCTAssertEqual(original.requestedMs, 102)
        scheduler.cancelAcquisition(reservation)
    }

    @objc func testPresentationSchedulerDeadlineProtectsOriginalOpportunity() {
        var scheduler = StreamingPresentationScheduler()
        let plan = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 100, generationBudgetMs: 14, originalGpuBudgetMs: 4.5)
        let deadline = scheduler.generatedDeadline(for: plan)
        XCTAssertLessThan(deadline.atMs - 100, 14)
        XCTAssertLessThanOrEqual(deadline.atMs, 100 + 100.0 / 6 - 4.5 - 1)
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 100), 0)
        XCTAssertNotNil(scheduler.originalTiming(for: 2, nowMs: 100).targetMs)
    }

    @objc func testInterpolationPairingChecksActualRequestOrder() {
        let pairing = StreamingFrameInterpolationPairing(
            previousID: 1, submitted: .init(id: 1, targetMs: 100, requestedMs: 92),
            generatedTargetMs: 110, generatedRequestedMs: 91)
        XCTAssertEqual(pairing.rejection, .previousOriginalRequestUnordered)
    }

    @objc func testInterpolationTraceCarriesPairingAndRequestedPresentation() throws {
        var trace = StreamingFrameInterpolationTrace()
        let pairing = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 100), generatedTargetMs: 120)
        trace.record(.pairingChecked(pairing))
        trace.record(.presentationClock(advanceMs: 16, sampleCount: 8))
        trace.record(
            .originalPresentation(
                .init(
                    sourceFrameID: 3, targetAtMs: 100, submittedAtMs: 70,
                    presentedAtMs: 100, requestedAtMs: 84)))
        trace.record(
            .presented(
                .init(
                    sourceFrameID: 4, targetAtMs: 120, submittedAtMs: 100,
                    presentedAtMs: 120, requestedAtMs: 104)))
        XCTAssertEqual(trace.snapshot.lastPairing, pairing)
        XCTAssertEqual(trace.snapshot.presentationClockSampleCount, 8)
        XCTAssertEqual(trace.snapshot.lastOriginalPresentation?.requestedAtMs, 84)
        XCTAssertEqual(trace.snapshot.lastPresentation?.requestedAtMs, 104)
        XCTAssertEqual(trace.snapshot.onTimePresentCount, 1)
        XCTAssertEqual(
            trace.snapshot.tracePayload()["estimatedRequestToPresentDelayMs"], .double(16))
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

    @objc func testDecodeCadenceSurvivesRendererCoalescing() throws {
        let session = StreamingFrameFeedbackSession()
        var last: StreamingFrameDecodeTiming?
        for index in 0..<16 {
            let timestamp = UInt32(index * 1_500)
            let at = 100 + Double(index) * 1_000 / 60
            session.decodeStarted(serverDataKey: timestamp, atMilliseconds: at)
            session.decodeCompleted(serverDataKey: timestamp, atMilliseconds: at + 2)
            // 模拟仅每四张图像进入render；decoder观测持续消费所有RTP。
            if index % 4 == 3 {
                last = session.takeDecodedTiming(serverDataKey: timestamp, nowMilliseconds: at + 3)
            }
        }
        XCTAssertEqual(try XCTUnwrap(last).decodeSequence, 16)
        XCTAssertEqual(last?.sourceCadence?.sourceMode, .fps60To120)
        XCTAssertEqual(last?.sourceCadence?.rtpDeltaTicks, 1_500)
    }


#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/UIDesignContractTests.swift", line: 177)

    @objc func testLocalizableStringCatalogHasCompleteEnglishTranslationsForAllCJKKeys() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let catalogURL = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("XBXRC/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])

        var missing: [String] = []
        for (key, value) in strings {
            let hasCJK = key.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            guard hasCJK else { continue }
            let localizations = value["localizations"] as? [String: Any]
            let en = localizations?["en"] as? [String: Any]
            let unit = en?["stringUnit"] as? [String: Any]
            let translated = unit?["value"] as? String
            if translated?.isEmpty ?? true {
                missing.append(key)
            }
        }
        XCTAssertTrue(missing.isEmpty, "Missing English translations in Localizable.xcstrings: \(missing.sorted())")
    }



#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 234)
    @objc func testPipelineClockFreshnessUsesCallbackReceiptWithFuturePhysicalTimestamp() {
        let bridge = StreamingDisplayClockBridge()
        bridge.reset(maximumHz: 120)
        for index in 0..<3 {
            let received = 1_000 + Double(index) * 8.333
            bridge.observe(
                timestampMs: received + 0.819, targetMs: received + 9.152,
                receivedAtMs: received)
        }
        let snapshot = bridge.snapshot
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs), 120)
        XCTAssertGreaterThan(snapshot.sampledAtMs, snapshot.freshnessAtMs)
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs + 251), 0)
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs - 1), 0)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 250)
    @objc func testPipelineStaleCandidateKeepsMeasuredCostAndUsesExplicitProbe() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler, baseAgeMs: 25.885)
        scheduler.observeCandidate(9.83, gpuMs: 2.43, at: 500)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 1_600, nextDisplayAtMs: 1_608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 1_600, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 1_600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        let snapshot = scheduler.pipelineSnapshot
        XCTAssertEqual(snapshot.candidateMs, 9.83)
        XCTAssertEqual(snapshot.candidateEvidence, "stale")
        XCTAssertEqual(snapshot.candidateSampleAgeMs, 1_100)
        XCTAssertTrue(snapshot.probeActive)
        XCTAssertEqual(snapshot.admissionReason, "probe")
        XCTAssertEqual(snapshot.state, "probing")
        XCTAssertLessThan(snapshot.candidateEstimateMs, snapshot.candidateMs)
        XCTAssertEqual(snapshot.baselineFrozenAgeMs, 25.885, accuracy: 0.001)
        XCTAssertEqual(snapshot.additionalHoldMs, 16.667, accuracy: 0.001)
        XCTAssertLessThanOrEqual(snapshot.requiredAgeMs, snapshot.admissionCapMs)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 275)
    @objc func testPipelineProbeBurstIsBoundedAndRequiresActualRecoveryEvidence() {
        var governor = StreamingEnhancementGovernor()
        for second in 0...12 {
            governor.update(at: 100 + Double(second) * 1_000, thermalLevel: 0)
            for _ in 0..<30 { governor.observe(overBudget: true) }
        }
        XCTAssertEqual(governor.level, 4)
        for second in 13...19 {
            governor.update(at: 100 + Double(second) * 1_000, thermalLevel: 0)
            for _ in 0..<30 { governor.observe(overBudget: true) }
        }
        XCTAssertEqual(governor.level, 4)
        XCTAssertFalse(governor.mayGenerate(at: 19_100))
        XCTAssertTrue(governor.startProbe(at: 19_100))
        XCTAssertTrue(governor.startProbe(at: 19_133))
        XCTAssertTrue(governor.startProbe(at: 19_166))
        XCTAssertFalse(governor.startProbe(at: 19_199))
        XCTAssertFalse(governor.startProbe(at: 21_000))
        XCTAssertTrue(governor.startProbe(at: 21_225))
        governor.observeProbe(healthy: true, reused: false, at: 21_226)
        XCTAssertEqual(governor.level, 4)
        governor.observeProbe(healthy: true, reused: true, at: 21_260)
        XCTAssertEqual(governor.level, 4)
        governor.observeProbe(healthy: true, reused: true, at: 21_294)
        XCTAssertEqual(governor.level, 3)
        governor.memoryPressure(at: 22_000)
        XCTAssertFalse(governor.startProbe(at: 24_999))
        governor.update(at: 25_000, thermalLevel: 2)
        XCTAssertFalse(governor.startProbe(at: 25_000))
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 306)
    @objc func testPipelineWarmCostsSeparateColdSamplesAndPreserveAdmission() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler, baseAgeMs: 25.885)
        scheduler.observeCandidate(9.83, gpuMs: 2.43, at: 500)
        let receipt = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: scheduler.pipelineSnapshot.workHeight, probing: false, maximumCostMs: 4)
        for index in 0..<2 {
            scheduler.observeCandidate(
                .init(
                    receipt: receipt, ms: 3, gpuMs: 1, atMs: 533 + Double(index) * 33,
                    reusedPyramid: true))
        }
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 600, nextDisplayAtMs: 608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 600, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2,
            reusingPyramid: true)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateWarmSampleCount, 2)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateEstimateMs, 3)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateEvidence, "warm")
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "active")
        XCTAssertFalse(scheduler.isProbing)
        scheduler.observeCandidate(
            .init(
                receipt: receipt, ms: 9.83, gpuMs: 2.43, atMs: 633,
                reusedPyramid: true, deadlineMet: false))
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 650, nextDisplayAtMs: 658.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 650, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 650, generationBudgetMs: 2.75, originalGpuBudgetMs: 2,
            reusingPyramid: true)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateMs, 9.83)
        XCTAssertTrue(scheduler.isProbing)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 346)
    @objc func testPipelineCandidateCostEpochAndWorkSizeRejectOldEvidence() throws {
        var scheduler = StreamingPresentationScheduler()
        let old = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: scheduler.pipelineSnapshot.workHeight, probing: true, maximumCostMs: 4)
        scheduler.updateFormat(epoch: 2)
        scheduler.observeCandidate(
            .init(receipt: old, ms: 1, gpuMs: 0.5, atMs: 100, reusedPyramid: true))
        let wrongSize = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: 540, probing: true, maximumCostMs: 4)
        scheduler.observeCandidate(
            .init(receipt: wrongSize, ms: 1, gpuMs: 0.5, atMs: 100, reusedPyramid: true))
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateCostDiscardCount, 2)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateWarmSampleCount, 0)
        XCTAssertEqual(scheduler.pipelineSnapshot.probeQualifiedCount, 0)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 364)
    @objc func testPipelineProbePresentationRequiresMeasuredBudgetAndDeadline() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler, baseAgeMs: 25.885)
        scheduler.observeCandidate(9.83, gpuMs: 2.43, at: 500)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 1_600, nextDisplayAtMs: 1_608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 1_600, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 1_600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        let receipt = try XCTUnwrap(scheduler.startCandidate(sourceID: 2))
        XCTAssertNil(scheduler.startCandidate(sourceID: 2))
        var overBudget = scheduler
        overBudget.observeCandidate(
            .init(receipt: receipt, ms: 9.83, gpuMs: 2.43, atMs: 1_610))
        XCTAssertFalse(overBudget.acceptsCandidatePresentation(receipt))
        XCTAssertEqual(overBudget.originalWaitMs(for: 2, nowMs: 1_610), 0)
        var missedDeadline = scheduler
        missedDeadline.observeCandidate(
            .init(receipt: receipt, ms: 3, gpuMs: 1, atMs: 1_611, deadlineMet: false))
        XCTAssertFalse(missedDeadline.acceptsCandidatePresentation(receipt))
        var cut = scheduler
        cut.observeCandidate(
            .init(
                receipt: receipt, ms: 3, gpuMs: 1, atMs: 1_611,
                reusedPyramid: true, outputAvailable: false))
        XCTAssertFalse(cut.acceptsCandidatePresentation(receipt))
        scheduler.observeCandidate(
            .init(receipt: receipt, ms: 3, gpuMs: 1, atMs: 1_612, reusedPyramid: true))
        XCTAssertTrue(scheduler.acceptsCandidatePresentation(receipt))
        XCTAssertEqual(scheduler.pipelineSnapshot.probeAttemptCount, 1)
        var hot = scheduler
        hot.updateEnvironment(at: 1_612, thermalLevel: 2)
        XCTAssertFalse(hot.acceptsCandidatePresentation(receipt))
        var pressured = scheduler
        pressured.memoryPressure(at: 1_612)
        XCTAssertFalse(pressured.acceptsCandidatePresentation(receipt))
        XCTAssertFalse(pressured.allowsOriginalSR)
        scheduler.beginSource()
        XCTAssertFalse(scheduler.acceptsCandidatePresentation(receipt))
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 397)
    @objc func testPipelineThermalAndLatencyBudgetDisableProbeHolding() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler, baseAgeMs: 25.885)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 500, profile: .balanced)
        scheduler.updateEnvironment(at: 500, thermalLevel: 2)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.admissionReason, "thermal")
        XCTAssertEqual(scheduler.pipelineSnapshot.thermalLevel, 2)
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 500), 0)
        scheduler.updateEnvironment(at: 600, thermalLevel: 0)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 600, nextDisplayAtMs: 608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: 600, profile: .lowLatency)
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.isProbing)
        XCTAssertEqual(scheduler.pipelineSnapshot.additionalHoldMs, 0)
        XCTAssertEqual(scheduler.originalWaitMs(for: 3, nowMs: 600), 0)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 431)
    @objc func testReviewPresentationClockLearnsEitherCallbackOrder() throws {
        var gpuFirst = StreamingPresentationScheduler()
        var displayFirst = StreamingPresentationScheduler()
        for index in 0..<3 {
            let at = 100 + Double(index) * 35
            for order in 0..<2 {
                var scheduler = order == 0 ? gpuFirst : displayFirst
                _ = scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: at, nextDisplayAtMs: at + 8.333,
                        intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
                    at: at, profile: .balanced)
                let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
                let ticket = try XCTUnwrap(
                    scheduler.commit(
                        reservation, kind: .original, sourceID: UInt64(index),
                        timing: .init(targetMs: at + 10, requestedMs: at), submittedMs: at))
                if order == 0 {
                    scheduler.completed(ticket, succeeded: true, atMs: at + 2)
                    XCTAssertTrue(scheduler.presented(ticket, atMs: at + 10))
                    gpuFirst = scheduler
                } else {
                    XCTAssertTrue(scheduler.presented(ticket, atMs: at + 10))
                    scheduler.completed(ticket, succeeded: true, atMs: at + 2)
                    displayFirst = scheduler
                }
                XCTAssertEqual(scheduler.snapshot, .init())
            }
        }
        XCTAssertEqual(gpuFirst.clock.sampleCount, 3)
        XCTAssertEqual(displayFirst.clock.sampleCount, 3)
        XCTAssertEqual(displayFirst.clock.advanceMs, gpuFirst.clock.advanceMs)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 465)
    @objc func testReviewClockLossReleasesOriginalBeforePlannedWindow() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertGreaterThan(scheduler.originalWaitMs(for: 2, nowMs: 500), 0)
        _ = scheduler.updateDisplay(
            .init(epoch: 1, maximumHz: 120), at: 501, profile: .balanced)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 501), 0)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 483)
    @objc func testReviewProbeRecoveryRequiresOneSuccessfulBurst() {
        var governor = StreamingEnhancementGovernor()
        for second in 0...12 {
            governor.update(at: 100 + Double(second) * 1_000, thermalLevel: 0)
            for _ in 0..<30 { governor.observe(overBudget: true) }
        }
        XCTAssertEqual(governor.level, 4)
        XCTAssertTrue(governor.startProbe(at: 18_100))
        governor.observeProbe(healthy: true, reused: true, at: 18_133)
        governor.observeProbe(healthy: false, reused: false, at: 18_166)
        XCTAssertTrue(governor.startProbe(at: 20_225))
        governor.observeProbe(healthy: true, reused: true, at: 20_258)
        XCTAssertEqual(governor.level, 4)
        governor.observeProbe(healthy: true, reused: true, at: 20_291)
        XCTAssertEqual(governor.level, 3)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 500)
    @objc func testReviewExpiredSpatialCostKeepsOriginalBudgetProtection() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        scheduler.observePreparation(kind: .original, costMs: 60, at: 500)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 1_600, nextDisplayAtMs: 1_608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 1_600, profile: .balanced)
        XCTAssertFalse(
            scheduler.allowsSpatialPreparation(
                kind: .original, frame: .init(deliveredAtMs: 1_600), at: 1_600))
        scheduler.observePreparation(kind: .generated, costMs: 60, at: 500)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 1_600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 1_600), 0)
    }

#sourceLocation(file: "/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift", line: 520)
    @objc func testReviewColdPairUsesColdEvidenceAfterSuccessfulWarmPairs() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler, baseAgeMs: 25.885)
        scheduler.observeCandidate(9.83, gpuMs: 2.43, at: 500)
        let receipt = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: scheduler.pipelineSnapshot.workHeight, probing: false, maximumCostMs: 4)
        for index in 0..<2 {
            scheduler.observeCandidate(
                .init(
                    receipt: receipt, ms: 3, gpuMs: 1, atMs: 533 + Double(index) * 33,
                    reusedPyramid: true))
        }
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 600, nextDisplayAtMs: 608.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 600, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 600, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateMs, 9.83)
        XCTAssertTrue(scheduler.isProbing)
    }
    @objc func testReviewCancelledCandidateImmediatelyReleasesOriginal() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        let receipt = try XCTUnwrap(scheduler.startCandidate(sourceID: 2))
        XCTAssertGreaterThan(scheduler.originalWaitMs(for: 2, nowMs: 500), 0)
        scheduler.observeCandidate(
            .init(
                receipt: receipt, ms: 5, gpuMs: 0, atMs: 505, succeeded: false,
                outputAvailable: false))
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 505), 0)
        XCTAssertEqual(scheduler.originalTiming(for: 2, nowMs: 505).requestedMs, 505)
        XCTAssertFalse(scheduler.acceptsCandidatePresentation(receipt))
        XCTAssertTrue(scheduler.hasBaseline)
    }

    @objc func testReviewLateCandidateFailureLeavesNewerOriginalIntact() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        let old = try XCTUnwrap(scheduler.startCandidate(sourceID: 2))
        scheduler.beginSource()
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 533, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        let target = scheduler.originalPlan?.originalAtMs
        scheduler.observeCandidate(
            .init(
                receipt: old, ms: 35, gpuMs: 0, atMs: 535, succeeded: false,
                outputAvailable: false))
        XCTAssertEqual(scheduler.originalPlan?.sourceID, 3)
        XCTAssertEqual(scheduler.originalPlan?.originalAtMs, target)
        XCTAssertTrue(scheduler.canStartGeneration)
    }

    @objc func testReviewPairingReanchorIsBoundedAndFallbackIsImmediate() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.holdForPairingReanchor(sourceID: 2, at: 500))
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "phase-reanchor")
        XCTAssertLessThanOrEqual(
            scheduler.spatialDeadline(for: .init(deliveredAtMs: 500), at: 500),
            500 + scheduler.originalWaitMs(for: 2, nowMs: 500))
        XCTAssertLessThanOrEqual(
            scheduler.originalWaitMs(for: 2, nowMs: 500),
            scheduler.pipelineSnapshot.clientAgeCapMs)
        scheduler.beginSource()
        _ = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 533, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.holdForPairingReanchor(sourceID: 3, at: 533))
        scheduler.cancelGeneration(for: 3, reason: "candidate-unavailable", at: 535)
        XCTAssertEqual(scheduler.originalWaitMs(for: 3, nowMs: 535), 0)
        XCTAssertEqual(scheduler.originalTiming(for: 3, nowMs: 535).requestedMs, 535)
    }

    @objc func testReviewPairingReanchorRejoinsCausalGeneration() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 500, profile: .balanced)
        _ = scheduler.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 500, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.holdForPairingReanchor(sourceID: 2, at: 500))
        let submit = 500 + scheduler.originalWaitMs(for: 2, nowMs: 500)
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let original = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 2,
                timing: scheduler.originalTiming(for: 2, nowMs: submit), submittedMs: submit))
        scheduler.completed(original, succeeded: true, atMs: submit + 2)
        scheduler.beginSource()
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 533.333, nextDisplayAtMs: 541.666,
                intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
            at: 533.333, profile: .balanced)
        let plan = scheduler.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 533.333, generationBudgetMs: 2.75, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.canStartGeneration)
        XCTAssertNil(
            scheduler.pairing(
                previousID: 2, targetMs: plan.generatedAtMs,
                requestedMs: plan.generatedRequestAtMs
            ).rejection)
        XCTAssertGreaterThan(scheduler.generatedDeadline(for: plan).atMs, 533.333 + 2)
        XCTAssertLessThanOrEqual(
            plan.originalAtMs - 533.333, scheduler.pipelineSnapshot.clientAgeCapMs)
        XCTAssertTrue(scheduler.presented(original, atMs: original.targetMs))
        XCTAssertEqual(scheduler.snapshot, .init())
    }

#sourceLocation()

}

let suite = XCTestSuite(forTestCaseClass: PipelineSmokeTests.self)
suite.run()
guard let run = suite.testRun, run.executionCount == 50, run.hasSucceeded else { exit(1) }
print("PRODUCTION_PIPELINE_SMOKE_PASS tests=50")