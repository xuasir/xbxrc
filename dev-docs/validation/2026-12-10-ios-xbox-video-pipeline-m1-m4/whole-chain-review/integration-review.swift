import Foundation
import QuartzCore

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


import CoreVideo
@preconcurrency import Metal
import simd
struct ProbeColor: Sendable, Equatable { var conversion: (matrix: simd_float3x3, offset: SIMD3<Float>) { (matrix_identity_float3x3, .zero) } }
enum StreamingDecodedFrameStorage: @unchecked Sendable { case pixelBuffer(CVPixelBuffer) }
struct StreamingDecodedFrameRef: Sendable {
    let identifier: UInt64; let storage: StreamingDecodedFrameStorage
    var width = 960; var height = 540; var rotationDegrees = 0
    var colorConfiguration = ProbeColor(); var timing = StreamingVideoFrameTiming()
}
struct StreamingRenderPipelines: Sendable { let device: any MTLDevice }
enum IOSRuntimeTrace {
    enum Dimension { case presentation }; enum Importance { case key }
    static func state(domain: String, event: String, payload: [String: IOSRuntimeTraceValue], dimension: Dimension, importance: Importance, operationID: String?) {}
}
func streamingPresentationTracePayload(_ payload: [String: IOSRuntimeTraceValue], context: StreamingPresentationTraceContext) -> [String: IOSRuntimeTraceValue] { payload }
final class StreamingDisplayTelemetry: @unchecked Sendable {
    let prepared = DispatchSemaphore(value: 0)
    private let lock = NSLock(); private var value = StreamingFrameInterpolationTrace()
    var snapshot: StreamingFrameInterpolationTrace.Snapshot { lock.withLock { value.snapshot } }
    func recordFrameInterpolation(_ event: StreamingFrameInterpolationTrace.Event, scope: StreamExecutionScope) {
        lock.withLock { value.record(event) }
        if case .prepared = event { prepared.signal() }
    }
    func recordCandidateCompletion(_ cost: StreamingPresentationScheduler.CandidateCost, timing: StreamingFrameGenerationTiming?, scope: StreamExecutionScope) {}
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
    var allowsOriginalSR: Bool { governor.allowsOriginalSR }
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
        if originalPlan?.sourceID != nil, generationPermitted {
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
import CoreVideo
import Foundation
@preconcurrency import Metal
import QuartzCore
import simd

struct StreamingFrameGenerationTiming: Sendable {
    let pyramidMs: Double
    let opticalFlowMs: Double
    let warpMs: Double
    let reusedPyramid: Bool
    let sceneCut: Bool
    var gpuTotalMs: Double? = nil
    var stageTimingsAvailable = true
    var cpuEncodeMs: Double = 0
    var gpuQueueMs: Double = 0

    var totalGPUMs: Double { gpuTotalMs ?? (pyramidMs + opticalFlowMs + warpMs) }
}

#if !targetEnvironment(simulator)
    /// 候选与呈现票据共同持有 lease，最后一个引用释放时归还私密纹理。
    final class StreamingGeneratedTextureLease: @unchecked Sendable {
        let texture: any MTLTexture
        let width: Int
        let height: Int
        private let release: @Sendable () -> Void

        init(texture: any MTLTexture, release: @escaping @Sendable () -> Void) {
            self.texture = texture
            width = texture.width
            height = texture.height
            self.release = release
        }

        deinit { release() }
    }

    final class StreamingGeneratedTexturePool: @unchecked Sendable {
        private let lock = NSLock()
        private let textures: [any MTLTexture]
        private var occupied: UInt8 = 0

        init(textures: [any MTLTexture]) {
            precondition(textures.count <= 8)
            self.textures = textures
        }

        func acquire() -> StreamingGeneratedTextureLease? {
            lock.withLock {
                for index in textures.indices {
                    let bit: UInt8 = 1 << index
                    guard occupied & bit == 0 else { continue }
                    occupied |= bit
                    return StreamingGeneratedTextureLease(texture: textures[index]) { [self] in
                        lock.withLock { occupied &= ~bit }
                    }
                }
                return nil
            }
        }
    }

    struct StreamingFrameGenerationResult: Sendable {
        let output: StreamingGeneratedTextureLease?
        let timing: StreamingFrameGenerationTiming
    }

    /// 纯 Metal 轻量双向光流插帧处理器。
    /// 直接消费硬件解码 NV12（或 BGRA）帧，在独立工作分辨率上完成金字塔、双向光流与直接 Warp 输出。
    final class StreamingOpticalFlowFrameProcessor: @unchecked Sendable {
        enum Failure: Int, Error {
            case library = 1
            case commandQueue
            case textureAllocation
            case textureCache
            case textureImport
            case commandBuffer
            case encoder
            case outputPoolExhausted
            case invalidStorage
            case gpuFailed
        }

        private struct OpticalFlowParams {
            var coarseToFineScale: SIMD2<Float>
            var radius: Int32
            var hasCoarse: Int32
        }

        private struct OpticalFlowSceneCutState {
            var meanAbsDiff: Float
            var changedRatio: Float
            var isSceneCut: UInt32
            var padding: UInt32
        }

        private struct OpticalFlowWarpUniforms {
            var colorMatrix: simd_float3x3
            var colorOffsetAndPhase: SIMD4<Float>
            var flowToUvScale: SIMD2<Float>
            var isBgra: UInt32
            var padding: UInt32
        }

        /// 最多缓存一张解码源映射；CV引用与帧共同持有IOSurface，连续对直接复用。
        private struct ImportedSource: @unchecked Sendable {
            let frame: StreamingDecodedFrameRef
            let primary: any MTLTexture
            let chroma: (any MTLTexture)?
            let isBgra: Bool
            let references: [CVMetalTexture]
        }

        let workWidth: Int
        let workHeight: Int
        private let commandQueue: any MTLCommandQueue
        private let textureCache: CVMetalTextureCache
        private let pyramidFromNV12: any MTLComputePipelineState
        private let pyramidFromBGRA: any MTLComputePipelineState
        private let pyramidDownsample: any MTLComputePipelineState
        private let sceneCutReduce: any MTLComputePipelineState
        private let flowCoarse: any MTLComputePipelineState
        private let flowRefineLK: any MTLComputePipelineState
        private let flowSmooth: any MTLComputePipelineState
        private let warpPipeline: any MTLComputePipelineState
        private var prevPyramid: [any MTLTexture]
        private var currPyramid: [any MTLTexture]
        private let flowFwd: [any MTLTexture]
        private let flowBwd: [any MTLTexture]
        private let flowFwdSmooth: any MTLTexture
        private let flowBwdSmooth: any MTLTexture
        private let sceneCutBuffer: any MTLBuffer
        private let outputPool: StreamingGeneratedTexturePool
        private var cachedFrameID: UInt64?
        private var cachedSource: ImportedSource?

        init(device: any MTLDevice, workWidth: Int, workHeight: Int) throws {
            self.workWidth = workWidth
            self.workHeight = workHeight
            let library = ProbeLibrary.value
            guard let commandQueue = device.makeCommandQueue() else { throw Failure.commandQueue }
            self.commandQueue = commandQueue

            func compute(_ name: String) throws -> any MTLComputePipelineState {
                guard let fn = library.makeFunction(name: name) else { throw Failure.library }
                return try device.makeComputePipelineState(function: fn)
            }
            pyramidFromNV12 = try compute("streamingPyramidFromNV12")
            pyramidFromBGRA = try compute("streamingPyramidFromBGRA")
            pyramidDownsample = try compute("streamingPyramidDownsample")
            sceneCutReduce = try compute("streamingSceneCutReduce")
            flowCoarse = try compute("streamingOpticalFlowCoarse")
            flowRefineLK = try compute("streamingOpticalFlowRefineLK")
            flowSmooth = try compute("streamingOpticalFlowSmooth")
            warpPipeline = try compute("streamingOpticalFlowWarp")

            var cache: CVMetalTextureCache?
            guard
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
                    == kCVReturnSuccess, let cache
            else { throw Failure.textureCache }
            textureCache = cache

            func makeTexture(
                format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage
            ) throws -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: max(1, width), height: max(1, height),
                    mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = usage
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw Failure.textureAllocation
                }
                return texture
            }

            // 4 级亮度/流场金字塔（1/4, 1/8, 1/16, 1/32 工作尺寸），与原帧分辨率完全解耦。
            let divisors = [4, 8, 16, 32]
            func makePyramid(_ format: MTLPixelFormat) throws -> [any MTLTexture] {
                try divisors.map { div in
                    try makeTexture(
                        format: format,
                        width: max(8, workWidth / div),
                        height: max(8, workHeight / div),
                        usage: [.shaderRead, .shaderWrite])
                }
            }
            prevPyramid = try makePyramid(.r16Float)
            currPyramid = try makePyramid(.r16Float)
            flowFwd = try makePyramid(.rg16Float)
            flowBwd = try makePyramid(.rg16Float)
            flowFwdSmooth = try makeTexture(
                format: .rg16Float, width: flowFwd[0].width, height: flowFwd[0].height,
                usage: [.shaderRead, .shaderWrite])
            flowBwdSmooth = try makeTexture(
                format: .rg16Float, width: flowBwd[0].width, height: flowBwd[0].height,
                usage: [.shaderRead, .shaderWrite])

            guard
                let sceneCutBuffer = device.makeBuffer(
                    length: MemoryLayout<OpticalFlowSceneCutState>.stride,
                    options: .storageModeShared)
            else { throw Failure.textureAllocation }
            self.sceneCutBuffer = sceneCutBuffer

            // 3 槽私密输出纹理池，适配 60/120Hz 呈现流水线并防止持帧覆盖。
            let outputs = try (0..<3).map { _ in
                try makeTexture(
                    format: .bgra8Unorm, width: workWidth, height: workHeight,
                    usage: [.shaderRead, .shaderWrite])
            }
            outputPool = StreamingGeneratedTexturePool(textures: outputs)
        }

        func invalidateHistory() {
            cachedFrameID = nil
            cachedSource = nil
        }

        /// 异步编码并在单一专用 Metal 队列提交一个 CommandBuffer，零阻塞等待 GPU。
        func generateAsync(
            previous: StreamingDecodedFrameRef,
            current: StreamingDecodedFrameRef,
            isHighFrameRate: Bool,
            phase: Float = 0.5,
            completion: @escaping @Sendable (Result<StreamingFrameGenerationResult, Error>) -> Void
        ) {
            let encodeStartedAt = CACurrentMediaTime() * 1_000
            guard let output = outputPool.acquire() else {
                completion(.failure(Failure.outputPoolExhausted))
                return
            }
            let reused = cachedFrameID == previous.identifier
            if reused { swap(&prevPyramid, &currPyramid) }

            do {
                let prevImported: ImportedSource
                if reused, let cachedSource {
                    prevImported = cachedSource
                } else {
                    prevImported = try importPlanes(previous)
                }
                let currImported = try importPlanes(current)

                guard let pyramidCB = commandQueue.makeCommandBuffer()
                else { throw Failure.commandBuffer }

                // 1. 构建亮度金字塔（连续帧复用前帧金字塔，仅建当前帧）
                guard let pyrEncoder = pyramidCB.makeComputeCommandEncoder() else {
                    throw Failure.encoder
                }
                if !reused {
                    encodePyramid(
                        encoder: pyrEncoder, source: prevImported.primary,
                        isBgra: prevImported.isBgra, levels: prevPyramid)
                }
                encodePyramid(
                    encoder: pyrEncoder, source: currImported.primary,
                    isBgra: currImported.isBgra, levels: currPyramid)
                // 在 L3 上顺带完成场景切换归约，0 额外 CPU 往返
                pyrEncoder.setComputePipelineState(sceneCutReduce)
                pyrEncoder.setTexture(prevPyramid[3], index: 0)
                pyrEncoder.setTexture(currPyramid[3], index: 1)
                pyrEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 0)
                pyrEncoder.dispatchThreadgroups(
                    MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pyrEncoder.memoryBarrier(scope: [.textures, .buffers])

                // 2. 双向粗到细光流估计 + L0 双边空间平滑（单 ComputeEncoder 顺序编码）
                let flowEncoder = pyrEncoder
                // 60->120 帧间位移减半，粗层搜索半径收缩以进一步压低 GPU 耗时。
                let coarseRadii: [Int32] = isHighFrameRate ? [0, 1, 1, 2] : [0, 1, 2, 3]
                // Forward: curr -> prev
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: currPyramid, targetLevels: prevPyramid,
                    flowLevels: flowFwd, smoothOutput: flowFwdSmooth, coarseRadii: coarseRadii)
                // Backward: prev -> curr
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: prevPyramid, targetLevels: currPyramid,
                    flowLevels: flowBwd, smoothOutput: flowBwdSmooth, coarseRadii: coarseRadii)
                flowEncoder.memoryBarrier(scope: [.textures, .buffers])

                // 3. 单 Pass 双向 NV12/BGRA 直接 Warp + 遮挡融合 + 静态 HUD 保护
                let warpEncoder = flowEncoder
                let conversion = current.colorConfiguration.conversion
                var uniforms = OpticalFlowWarpUniforms(
                    colorMatrix: conversion.matrix,
                    colorOffsetAndPhase: SIMD4<Float>(
                        conversion.offset.x, conversion.offset.y, conversion.offset.z, phase),
                    flowToUvScale: SIMD2<Float>(
                        1.0 / Float(flowFwdSmooth.width), 1.0 / Float(flowFwdSmooth.height)),
                    isBgra: currImported.isBgra ? 1 : 0,
                    padding: 0)
                warpEncoder.setComputePipelineState(warpPipeline)
                warpEncoder.setTexture(prevImported.primary, index: 0)
                warpEncoder.setTexture(prevImported.chroma ?? prevImported.primary, index: 1)
                warpEncoder.setTexture(currImported.primary, index: 2)
                warpEncoder.setTexture(currImported.chroma ?? currImported.primary, index: 3)
                warpEncoder.setTexture(flowFwdSmooth, index: 4)
                warpEncoder.setTexture(flowBwdSmooth, index: 5)
                warpEncoder.setTexture(output.texture, index: 6)
                warpEncoder.setBytes(
                    &uniforms, length: MemoryLayout<OpticalFlowWarpUniforms>.stride, index: 0)
                warpEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 1)
                dispatch2D(encoder: warpEncoder, width: workWidth, height: workHeight)
                warpEncoder.endEncoding()

                cachedFrameID = current.identifier
                cachedSource = currImported
                let retainedRefs = (prevImported, currImported)
                let submittedAt = CACurrentMediaTime() * 1_000
                let encodeMs = submittedAt - encodeStartedAt

                pyramidCB.addCompletedHandler { [self] finalBuffer in
                    withExtendedLifetime(retainedRefs) {}
                    guard finalBuffer.status == .completed
                    else {
                        let error =
                            finalBuffer.error
                            ?? Failure.gpuFailed
                        completion(.failure(error))
                        return
                    }
                    let isSceneCut =
                        sceneCutBuffer.contents()
                        .assumingMemoryBound(to: OpticalFlowSceneCutState.self).pointee.isSceneCut
                        != 0
                    let timing = StreamingFrameGenerationTiming(
                        pyramidMs: 0, opticalFlowMs: 0, warpMs: 0,
                        reusedPyramid: reused, sceneCut: isSceneCut,
                        gpuTotalMs: Self.gpuDurationMs(finalBuffer), stageTimingsAvailable: false,
                        cpuEncodeMs: encodeMs,
                        gpuQueueMs: finalBuffer.gpuStartTime > 0
                            ? max(0, finalBuffer.gpuStartTime * 1_000 - submittedAt) : 0)
                    completion(
                        .success(
                            .init(output: isSceneCut ? nil : output, timing: timing)))
                }

                pyramidCB.commit()
            } catch {
                invalidateHistory()
                completion(.failure(error))
            }
        }

        private func encodePyramid(
            encoder: any MTLComputeCommandEncoder,
            source: any MTLTexture,
            isBgra: Bool,
            levels: [any MTLTexture]
        ) {
            encoder.setComputePipelineState(isBgra ? pyramidFromBGRA : pyramidFromNV12)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(levels[0], index: 1)
            dispatch2D(encoder: encoder, width: levels[0].width, height: levels[0].height)

            encoder.setComputePipelineState(pyramidDownsample)
            for level in 1..<levels.count {
                encoder.setTexture(levels[level - 1], index: 0)
                encoder.setTexture(levels[level], index: 1)
                dispatch2D(
                    encoder: encoder, width: levels[level].width, height: levels[level].height)
            }
        }

        private func encodeFlowDirection(
            encoder: any MTLComputeCommandEncoder,
            sourceLevels: [any MTLTexture],
            targetLevels: [any MTLTexture],
            flowLevels: [any MTLTexture],
            smoothOutput: any MTLTexture,
            coarseRadii: [Int32]
        ) {
            // L3 -> L2 -> L1 粗层搜索 + 亚像素抛物线拟合
            encoder.setComputePipelineState(flowCoarse)
            for level in stride(from: 3, through: 1, by: -1) {
                let hasCoarse: Int32 = level == 3 ? 0 : 1
                let coarseTex = level == 3 ? flowLevels[0] : flowLevels[level + 1]
                let scale =
                    level == 3
                    ? SIMD2<Float>(1, 1)
                    : SIMD2<Float>(
                        Float(flowLevels[level].width) / Float(coarseTex.width),
                        Float(flowLevels[level].height) / Float(coarseTex.height))
                var params = OpticalFlowParams(
                    coarseToFineScale: scale, radius: coarseRadii[level], hasCoarse: hasCoarse)
                encoder.setTexture(sourceLevels[level], index: 0)
                encoder.setTexture(targetLevels[level], index: 1)
                encoder.setTexture(coarseTex, index: 2)
                encoder.setTexture(flowLevels[level], index: 3)
                encoder.setBytes(
                    &params, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
                dispatchThreadgroups2D(
                    encoder: encoder, width: flowLevels[level].width,
                    height: flowLevels[level].height)
            }
            // L0 细层采用 2 步亚像素 Lucas-Kanade 精化
            let scale0 = SIMD2<Float>(
                Float(flowLevels[0].width) / Float(flowLevels[1].width),
                Float(flowLevels[0].height) / Float(flowLevels[1].height))
            var refineParams = OpticalFlowParams(
                coarseToFineScale: scale0, radius: 0, hasCoarse: 1)
            encoder.setComputePipelineState(flowRefineLK)
            encoder.setTexture(sourceLevels[0], index: 0)
            encoder.setTexture(targetLevels[0], index: 1)
            encoder.setTexture(flowLevels[1], index: 2)
            encoder.setTexture(flowLevels[0], index: 3)
            encoder.setBytes(
                &refineParams, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
            dispatchThreadgroups2D(
                encoder: encoder, width: flowLevels[0].width, height: flowLevels[0].height)

            // L0 3x3 边缘保持空间平滑
            encoder.setComputePipelineState(flowSmooth)
            encoder.setTexture(flowLevels[0], index: 0)
            encoder.setTexture(sourceLevels[0], index: 1)
            encoder.setTexture(smoothOutput, index: 2)
            dispatch2D(encoder: encoder, width: smoothOutput.width, height: smoothOutput.height)
        }

        private func importPlanes(
            _ frame: StreamingDecodedFrameRef
        ) throws -> ImportedSource {
            guard case .pixelBuffer(let buffer) = frame.storage else {
                throw Failure.invalidStorage
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
            let isBgra = pixelFormat == kCVPixelFormatType_32BGRA
            var retained: [CVMetalTexture] = []
            retained.reserveCapacity(isBgra ? 1 : 2)
            let primary = try importTexture(
                buffer, format: isBgra ? .bgra8Unorm : .r8Unorm, plane: 0, retained: &retained)
            let chroma =
                isBgra
                ? nil
                : try importTexture(buffer, format: .rg8Unorm, plane: 1, retained: &retained)
            return .init(
                frame: frame, primary: primary, chroma: chroma, isBgra: isBgra, references: retained
            )
        }

        private func importTexture(
            _ buffer: CVPixelBuffer, format: MTLPixelFormat, plane: Int,
            retained: inout [CVMetalTexture]
        ) throws -> any MTLTexture {
            let planar = CVPixelBufferIsPlanar(buffer)
            let width =
                planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
            let height =
                planar
                ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
            var reference: CVMetalTexture?
            guard
                CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault, textureCache, buffer, nil, format, width, height, plane,
                    &reference) == kCVReturnSuccess,
                let reference, let texture = CVMetalTextureGetTexture(reference)
            else { throw Failure.textureImport }
            retained.append(reference)
            return texture
        }

        private func dispatch2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private func dispatchThreadgroups2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            // 使用显式 threadgroup 网格，确保 threadgroup_barrier 在所有线程组内对全部 64 个线程一致执行。
            let groups = MTLSize(
                width: (width + 7) / 8, height: (height + 7) / 8, depth: 1)
            encoder.dispatchThreadgroups(
                groups, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private static func gpuDurationMs(_ buffer: any MTLCommandBuffer) -> Double {
            guard buffer.gpuEndTime > buffer.gpuStartTime else { return 0 }
            return (buffer.gpuEndTime - buffer.gpuStartTime) * 1_000
        }
    }
#endif
import CoreVideo
import Foundation

#if !targetEnvironment(simulator)
    @preconcurrency import Metal
#endif

/// 解耦源分辨率与中间帧工作分辨率：支持 720p / 1080p / 1440p（任意合法偶数尺寸）输入，
/// 中间帧按用户所选 540p / 720p / 1080p 档位等比缩放并受源尺寸封顶，绝不反向放大。
enum StreamingFrameInterpolationPolicy {
    static let minSourceWidth = 320
    static let minSourceHeight = 180
    static let maxSourceWidth = 3_840
    static let maxSourceHeight = 2_160
    static let supportedPixelFormats: [OSType] = [
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA,
    ]

    static func accepts(width: Int, height: Int) -> Bool {
        width >= minSourceWidth && height >= minSourceHeight
            && width <= maxSourceWidth && height <= maxSourceHeight
            && width.isMultiple(of: 2) && height.isMultiple(of: 2)
    }

    static func workSize(
        sourceWidth: Int, sourceHeight: Int, preference: MobileFrameInterpolationResolution
    ) -> SIMD2<Int> {
        guard sourceWidth > 0, sourceHeight > 0 else { return .init(1280, 720) }
        if sourceHeight <= preference.maxHeight {
            return .init(sourceWidth, sourceHeight)
        }
        let targetHeight = (preference.maxHeight / 2) * 2
        let scaledWidth = Int(
            (Double(sourceWidth) * Double(targetHeight) / Double(sourceHeight)).rounded())
        let evenWidth = max(16, (scaledWidth / 2) * 2)
        return .init(min(sourceWidth, evenWidth), targetHeight)
    }
}

/// RTP 窗口独立确认源节奏；解码交付抖动归候选 deadline 与诊断处理。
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

final class StreamingFrameInterpolator: Sendable {
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
            false
        #else
            defaultDeviceSupported
        #endif
    }

    #if !targetEnvironment(simulator)
        private static let defaultDeviceSupported: Bool = {
            MTLCreateSystemDefaultDevice() != nil
        }()

        struct Generated: Sendable {
            let followingFrame: StreamingDecodedFrameRef
            let previousID: UInt64
            let output: StreamingGeneratedTextureLease
            let attempt: Attempt
        }

        struct Attempt: Sendable {
            let receipt: StreamingPresentationScheduler.CandidateReceipt
            let scope: StreamExecutionScope
            let mode: StreamingFrameInterpolationMode
            let deadline: StreamingFrameInterpolationDeadline
            let arrivalMs: Double
            let enqueuedAtMs: Double
            let targetPresentAtMs: Double
            let requestedPresentAtMs: Double
        }

        private struct Format: Equatable, Sendable {
            let sourceWidth: Int
            let sourceHeight: Int
            let workWidth: Int
            let workHeight: Int
            let pixelFormat: OSType

            func matchesWorkSize(_ other: Format) -> Bool {
                workWidth == other.workWidth && workHeight == other.workHeight
            }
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
            var output: StreamingGeneratedTextureLease?
        }

        private struct Session {
            let processor: StreamingOpticalFlowFrameProcessor
        }

        private let renderQueue: DispatchQueue
        private let telemetry: StreamingDisplayTelemetry
        private let processingQueue = DispatchQueue(
            label: "xbxrc.ios.streaming.frameInterpolate", qos: .userInteractive)
        // 候选像素历史归 renderQueue，纯 Metal 处理器与金字塔状态归 processingQueue。
        private nonisolated(unsafe) var previous: Source?
        private nonisolated(unsafe) var cadence = StreamingFrameInterpolationCadence()
        private nonisolated(unsafe) var pending: Pending?
        private nonisolated(unsafe) var requestedFormat: Format?
        private nonisolated(unsafe) var ready = false
        private nonisolated(unsafe) var working = false
        private nonisolated(unsafe) var revision: UInt64 = 0
        private nonisolated(unsafe) var session: Session?
        private nonisolated(unsafe) var lastSourceTraceAtMs: Double = 0
        private nonisolated(unsafe) var lastCandidateCost:
            StreamingPresentationScheduler.CandidateCost?
        private nonisolated(unsafe) var lastCompletedPyramidSourceID: UInt64?

        func takeCandidateCost() -> StreamingPresentationScheduler.CandidateCost? {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            defer { lastCandidateCost = nil }
            return lastCandidateCost
        }

        init(renderQueue: DispatchQueue, telemetry: StreamingDisplayTelemetry) {
            self.renderQueue = renderQueue
            self.telemetry = telemetry
        }

        func reset() {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            previous = nil
            cadence = .init()
            lastSourceTraceAtMs = 0
            lastCandidateCost = nil
            lastCompletedPyramidSourceID = nil
            discardPending(.scopeChanged)
            revision &+= 1
            ready = false
            working = false
            if requestedFormat != nil {
                requestedFormat = nil
                processingQueue.async { [self] in session = nil }
            }
        }

        func offer(
            _ frame: StreamingDecodedFrameRef, timestamp: UInt32, arrivalMs: Double,
            scope: StreamExecutionScope, scheduler: inout StreamingPresentationScheduler,
            originalGpuBudgetMs: Double,
            maxDisplayRefreshHz: Int,
            pipelines: StreamingRenderPipelines,
            resolutionPreference: MobileFrameInterpolationResolution,
            wake: @escaping @Sendable () -> Void
        ) {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            scheduler.beginSource()
            var preservePlan = false
            defer {
                if !preservePlan {
                    scheduler.cancelGeneration(
                        for: frame.identifier, reason: "candidate-unavailable",
                        at: StreamingFrameFeedbackClock.nowMilliseconds)
                }
            }
            if let pending {
                discardPending(
                    arrivalMs >= pending.attempt.deadline.atMs ? .deadline : .newerOriginal)
            }
            guard case .pixelBuffer(let buffer) = frame.storage,
                CVPixelBufferGetIOSurface(buffer) != nil,
                StreamingFrameInterpolationPolicy.supportedPixelFormats.contains(
                    CVPixelBufferGetPixelFormatType(buffer))
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(.sourceFormat), scope: scope)
                return
            }
            let srcW = CVPixelBufferGetWidth(buffer)
            let srcH = CVPixelBufferGetHeight(buffer)
            guard StreamingFrameInterpolationPolicy.accepts(width: srcW, height: srcH)
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(.sourceSize), scope: scope)
                return
            }
            let work = StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: srcW, sourceHeight: srcH, preference: resolutionPreference)
            let format = Format(
                sourceWidth: srcW, sourceHeight: srcH, workWidth: work.x, workHeight: work.y,
                pixelFormat: CVPixelBufferGetPixelFormatType(buffer))

            let current = Source(
                frame: frame, format: format, timestamp: timestamp, arrivalMs: arrivalMs)
            let before = previous
            previous = current
            var observation: StreamingFrameInterpolationCadence.Observation
            if let decodedObservation = frame.timing.cadence {
                observation = decodedObservation
                observation.maxDisplayRefreshHz = maxDisplayRefreshHz
                if let sourceMode = observation.sourceMode,
                    maxDisplayRefreshHz < sourceMode.requiredDisplayRefreshHz
                {
                    observation.eligibleMode = nil
                    observation.reason = .displayRateInsufficient
                }
                if let before, let sourceMode = observation.sourceMode {
                    let pairTicks = timestamp &- before.timestamp
                    let expected: UInt32 = sourceMode.isHighFrameRate ? 1_500 : 3_000
                    if pairTicks < expected * 4 / 5 || pairTicks > expected * 6 / 5 {
                        observation.eligibleMode = nil
                        observation.reason = .sourceGap
                    }
                }
            } else {
                if let before {
                    _ = cadence.observe(
                        previous: before.timestamp, current: timestamp,
                        arrivalIntervalMs: arrivalMs - before.arrivalMs,
                        maxDisplayRefreshHz: maxDisplayRefreshHz)
                }
                observation = cadence.observation
            }
            let mode = observation.eligibleMode
            telemetry.recordFrameInterpolation(.cadenceObserved(observation), scope: scope)
            let historyChanged =
                before.map {
                    $0.format != format || $0.frame.timing.formatEpoch != frame.timing.formatEpoch
                        || $0.frame.rotationDegrees != frame.rotationDegrees
                        || $0.frame.colorConfiguration != frame.colorConfiguration
                } ?? true
            if historyChanged {
                lastCompletedPyramidSourceID = nil
                scheduler.resetTimeline()
                recordSourceChange(before: before, current: current, scope: scope)
                // 像素历史退役独立于 RTP 模式；专用队列上的帧身份缓存随之失效。
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }
            if observation.reason == .clockDiscontinuity {
                lastCompletedPyramidSourceID = nil
                scheduler.resetTimeline()
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }

            if requestedFormat?.matchesWorkSize(format) != true {
                guard !working else {
                    telemetry.recordFrameInterpolation(.skipped(.processorBusy), scope: scope)
                    return
                }
                telemetry.recordFrameInterpolation(.skipped(.warmingUp), scope: scope)
                prepare(format, scope: scope, pipelines: pipelines)
                return
            }
            guard ready else {
                telemetry.recordFrameInterpolation(
                    .skipped(working ? .warmingUp : .processorUnavailable), scope: scope)
                return
            }
            guard !historyChanged, let before else {
                telemetry.recordFrameInterpolation(.skipped(.historyChanged), scope: scope)
                return
            }
            guard let mode else {
                telemetry.recordFrameInterpolation(.skipped(.cadence), scope: scope)
                return
            }
            guard !working else {
                telemetry.recordFrameInterpolation(.skipped(.processorBusy), scope: scope)
                return
            }
            telemetry.recordFrameInterpolation(.modeChanged(mode), scope: scope)
            let initial = StreamingFrameInterpolationBudget.requiredMilliseconds(
                workHeight: format.workHeight, candidateP95Ms: nil, drawableAcquireP95Ms: nil)
            let plan = scheduler.schedule(
                previousID: before.frame.identifier, sourceID: frame.identifier, mode: mode,
                ticks: timestamp &- before.timestamp, arrivalMs: arrivalMs,
                generationBudgetMs: initial, originalGpuBudgetMs: originalGpuBudgetMs,
                reusingPyramid: lastCompletedPyramidSourceID == before.frame.identifier)
            guard scheduler.canStartGeneration else {
                telemetry.recordFrameInterpolation(.skipped(.latencyBudget), scope: scope)
                return
            }
            let pairing = scheduler.pairing(
                previousID: before.frame.identifier, targetMs: plan.generatedAtMs,
                requestedMs: plan.generatedRequestAtMs)
            telemetry.recordFrameInterpolation(.pairingChecked(pairing), scope: scope)
            // 前原帧已经提交才启动候选；当前原帧随即获得提交机会。
            if let rejection = pairing.rejection {
                preservePlan = scheduler.holdForPairingReanchor(
                    sourceID: frame.identifier, at: StreamingFrameFeedbackClock.nowMilliseconds)
                telemetry.recordFrameInterpolation(.skipped(rejection), scope: scope)
                return
            }
            let deadline = scheduler.generatedDeadline(for: plan)
            let required = scheduler.candidateProcessingBudgetMs
            let enqueuedAt = StreamingFrameFeedbackClock.nowMilliseconds
            let remaining = deadline.atMs - enqueuedAt
            telemetry.recordFrameInterpolation(
                .budgetConsidered(.init(remainingMs: remaining, requiredMs: required)), scope: scope
            )
            guard remaining > 0 else {
                telemetry.recordFrameInterpolation(.skipped(.deadline), scope: scope)
                return
            }
            guard remaining > required else {
                telemetry.recordFrameInterpolation(.skipped(.budgetInsufficient), scope: scope)
                return
            }
            guard let receipt = scheduler.startCandidate(sourceID: frame.identifier, at: enqueuedAt)
            else {
                telemetry.recordFrameInterpolation(.skipped(.latencyBudget), scope: scope)
                return
            }
            let attempt = Attempt(
                receipt: receipt, scope: scope, mode: mode, deadline: deadline,
                arrivalMs: arrivalMs,
                enqueuedAtMs: enqueuedAt, targetPresentAtMs: plan.generatedAtMs,
                requestedPresentAtMs: plan.generatedRequestAtMs)
            pending = .init(
                followingFrame: frame, previousID: before.frame.identifier, attempt: attempt)
            working = true
            preservePlan = true
            let currentRevision = revision
            telemetry.recordFrameInterpolation(.attempted, scope: scope)
            processingQueue.async { [self] in
                process(
                    previous: before, current: current, attempt: attempt,
                    expectedRevision: currentRevision, wake: wake)
            }
            renderQueue.asyncAfter(
                deadline: .now() + .nanoseconds(Int(remaining * 1_000_000)), execute: wake)
        }

        func isWaiting(for frameID: UInt64?) -> Bool {
            guard let pending else { return false }
            return pending.output == nil
                && pending.attempt.deadline.allows(
                    frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
        }

        func readyAttempt(for frameID: UInt64?) -> Attempt? {
            guard let pending, pending.output != nil, pending.attempt.deadline.sourceID == frameID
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
            guard let output = pending.output,
                pending.attempt.deadline.allows(
                    frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
            else {
                discardPending(.deadline)
                return nil
            }
            self.pending = nil
            return .init(
                followingFrame: pending.followingFrame, previousID: pending.previousID,
                output: output, attempt: pending.attempt)
        }

        private func recordSourceChange(
            before: Source?, current: Source, scope: StreamExecutionScope
        ) {
            func describe(_ source: Source) -> StreamingFrameInterpolationTrace.SourceDescription {
                .init(
                    width: source.format.sourceWidth, height: source.format.sourceHeight,
                    workWidth: source.format.workWidth, workHeight: source.format.workHeight,
                    pixelFormatCode: source.format.pixelFormat,
                    rotationDegrees: source.frame.rotationDegrees)
            }
            let description = describe(current)
            telemetry.recordFrameInterpolation(.sourceChanged(description), scope: scope)
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            guard before == nil || now - lastSourceTraceAtMs >= 1_000,
                let context = scope.presentation
            else { return }
            lastSourceTraceAtMs = now
            var payload = description.tracePayload()
            if let before { payload["previousSource"] = .object(describe(before).tracePayload()) }
            payload["colorConfigurationChanged"] = .bool(
                before.map { $0.frame.colorConfiguration != current.frame.colorConfiguration }
                    ?? false)
            payload["renderEpoch"] = .integer(Int64(clamping: scope.renderEpoch))
            payload["surfaceRevision"] = .integer(Int64(clamping: scope.surfaceRevision))
            IOSRuntimeTrace.state(
                domain: "ios-streaming", event: "frameInterpolationSourceChanged",
                payload: streamingPresentationTracePayload(payload, context: context),
                dimension: .presentation, importance: .key, operationID: context.attemptID)
        }

        private func prepare(
            _ format: Format, scope: StreamExecutionScope, pipelines: StreamingRenderPipelines
        ) {
            requestedFormat = format
            lastCompletedPyramidSourceID = nil
            ready = false
            working = true
            let currentRevision = revision
            processingQueue.async { [self] in
                session = nil
                let result = makeSession(for: format, device: pipelines.device)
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
                    guard self.revision == currentRevision else { return }
                    working = false
                    ready = available
                    telemetry.recordFrameInterpolation(.prepared(preparation), scope: scope)
                }
            }
        }

        private func makeSession(for format: Format, device: any MTLDevice)
            -> (session: Session?, preparation: StreamingFrameInterpolationTrace.Preparation)
        {
            var preparation = StreamingFrameInterpolationTrace.Preparation(
                width: format.sourceWidth, height: format.sourceHeight,
                workWidth: format.workWidth, workHeight: format.workHeight,
                pixelFormat: format.pixelFormat)
            preparation.stage = .sourcePixelFormat
            let supportedFormats = StreamingFrameInterpolationPolicy.supportedPixelFormats
            preparation.supportedPixelFormats = supportedFormats
            guard supportedFormats.contains(format.pixelFormat) else { return (nil, preparation) }

            preparation.stage = .metalResources
            do {
                let processor = try StreamingOpticalFlowFrameProcessor(
                    device: device, workWidth: format.workWidth, workHeight: format.workHeight)
                preparation.stage = .ready
                return (.init(processor: processor), preparation)
            } catch {
                let nsError = error as NSError
                preparation.statusCode = Int64(nsError.code)
                preparation.errorDomain = nsError.domain
                return (nil, preparation)
            }
        }

        private func process(
            previous: Source, current: Source, attempt: Attempt, expectedRevision: UInt64,
            wake: @escaping @Sendable () -> Void
        ) {
            let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
            telemetry.recordFrameInterpolation(
                .timing(.processingQueue, startedAt - attempt.enqueuedAtMs), scope: attempt.scope)
            guard startedAt < attempt.deadline.atMs else {
                finish(
                    attempt, output: nil, failure: .deadline,
                    expectedRevision: expectedRevision, wake: wake)
                return
            }
            guard let session else {
                finish(
                    attempt, output: nil, failure: .processorResources,
                    expectedRevision: expectedRevision, wake: wake)
                return
            }
            // 零阻塞编码并提交 GPU，由 Metal 完成回调异步派回 renderQueue。
            session.processor.generateAsync(
                previous: previous.frame, current: current.frame,
                isHighFrameRate: attempt.mode.isHighFrameRate
            ) { [self] result in
                switch result {
                case .success(let generated):
                    let timing = generated.timing
                    if timing.sceneCut || generated.output == nil {
                        finish(
                            attempt, output: nil, failure: .sceneCut,
                            expectedRevision: expectedRevision, wake: wake, timing: timing)
                    } else {
                        finish(
                            attempt, output: generated.output, failure: .processorError,
                            expectedRevision: expectedRevision, wake: wake, timing: timing
                        )
                    }
                case .failure(let error):
                    let nsError = error as NSError
                    telemetry.recordFrameInterpolation(
                        .processingFailed(code: Int64(nsError.code), domain: nsError.domain),
                        scope: attempt.scope)
                    processingQueue.async { [self] in session.processor.invalidateHistory() }
                    finish(
                        attempt, output: nil, failure: .processorError,
                        expectedRevision: expectedRevision, wake: wake)
                }
            }
        }

        private func finish(
            _ attempt: Attempt, output: StreamingGeneratedTextureLease?,
            failure: StreamingFrameInterpolationTrace.Reason, expectedRevision: UInt64,
            wake: @escaping @Sendable () -> Void, timing: StreamingFrameGenerationTiming? = nil
        ) {
            let completedAt = StreamingFrameFeedbackClock.nowMilliseconds
            renderQueue.async { [self] in
                defer { wake() }
                guard self.revision == expectedRevision else { return }
                working = false
                lastCompletedPyramidSourceID = timing != nil ? attempt.receipt.sourceID : nil
                let finishedAt = StreamingFrameFeedbackClock.nowMilliseconds
                let cost = StreamingPresentationScheduler.CandidateCost(
                    receipt: attempt.receipt, ms: finishedAt - attempt.enqueuedAtMs,
                    gpuMs: timing?.totalGPUMs ?? 0, atMs: finishedAt,
                    reusedPyramid: timing?.reusedPyramid ?? false, succeeded: timing != nil,
                    outputAvailable: output != nil,
                    deadlineMet: finishedAt < attempt.deadline.atMs,
                    encodeMs: timing?.cpuEncodeMs ?? 0, gpuQueueMs: timing?.gpuQueueMs ?? 0,
                    completionDispatchMs: max(0, finishedAt - completedAt))
                lastCandidateCost = cost
                telemetry.recordCandidateCompletion(cost, timing: timing, scope: attempt.scope)
                let id = attempt.deadline.sourceID
                guard pending?.attempt.deadline.sourceID == id,
                    pending?.attempt.scope == attempt.scope
                else { return }
                let now = StreamingFrameFeedbackClock.nowMilliseconds
                if now >= attempt.deadline.atMs {
                    discardPending(.deadline)
                } else if let output {
                    pending?.output = output
                    telemetry.recordFrameInterpolation(
                        .ready(now - attempt.arrivalMs), scope: attempt.scope)
                } else {
                    discardPending(failure)
                }
            }
        }
    #endif
}

final class BeforeStreamingFrameInterpolator: Sendable {
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
            false
        #else
            defaultDeviceSupported
        #endif
    }

    #if !targetEnvironment(simulator)
        private static let defaultDeviceSupported: Bool = {
            MTLCreateSystemDefaultDevice() != nil
        }()

        struct Generated: Sendable {
            let followingFrame: StreamingDecodedFrameRef
            let previousID: UInt64
            let output: StreamingGeneratedTextureLease
            let attempt: Attempt
        }

        struct Attempt: Sendable {
            let receipt: StreamingPresentationScheduler.CandidateReceipt
            let scope: StreamExecutionScope
            let mode: StreamingFrameInterpolationMode
            let deadline: StreamingFrameInterpolationDeadline
            let arrivalMs: Double
            let enqueuedAtMs: Double
            let targetPresentAtMs: Double
            let requestedPresentAtMs: Double
        }

        private struct Format: Equatable, Sendable {
            let sourceWidth: Int
            let sourceHeight: Int
            let workWidth: Int
            let workHeight: Int
            let pixelFormat: OSType

            func matchesWorkSize(_ other: Format) -> Bool {
                workWidth == other.workWidth && workHeight == other.workHeight
            }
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
            var output: StreamingGeneratedTextureLease?
        }

        private struct Session {
            let processor: StreamingOpticalFlowFrameProcessor
        }

        private let renderQueue: DispatchQueue
        private let telemetry: StreamingDisplayTelemetry
        private let processingQueue = DispatchQueue(
            label: "xbxrc.ios.streaming.frameInterpolate", qos: .userInteractive)
        // 候选像素历史归 renderQueue，纯 Metal 处理器与金字塔状态归 processingQueue。
        private nonisolated(unsafe) var previous: Source?
        private nonisolated(unsafe) var cadence = StreamingFrameInterpolationCadence()
        private nonisolated(unsafe) var pending: Pending?
        private nonisolated(unsafe) var requestedFormat: Format?
        private nonisolated(unsafe) var ready = false
        private nonisolated(unsafe) var working = false
        private nonisolated(unsafe) var revision: UInt64 = 0
        private nonisolated(unsafe) var session: Session?
        private nonisolated(unsafe) var lastSourceTraceAtMs: Double = 0
        private nonisolated(unsafe) var lastCandidateCost:
            StreamingPresentationScheduler.CandidateCost?

        func takeCandidateCost() -> StreamingPresentationScheduler.CandidateCost? {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            defer { lastCandidateCost = nil }
            return lastCandidateCost
        }

        init(renderQueue: DispatchQueue, telemetry: StreamingDisplayTelemetry) {
            self.renderQueue = renderQueue
            self.telemetry = telemetry
        }

        func reset() {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            previous = nil
            cadence = .init()
            lastSourceTraceAtMs = 0
            lastCandidateCost = nil
            discardPending(.scopeChanged)
            revision &+= 1
            ready = false
            working = false
            if requestedFormat != nil {
                requestedFormat = nil
                processingQueue.async { [self] in session = nil }
            }
        }

        func offer(
            _ frame: StreamingDecodedFrameRef, timestamp: UInt32, arrivalMs: Double,
            scope: StreamExecutionScope, scheduler: inout StreamingPresentationScheduler,
            originalGpuBudgetMs: Double,
            maxDisplayRefreshHz: Int,
            pipelines: StreamingRenderPipelines,
            resolutionPreference: MobileFrameInterpolationResolution,
            wake: @escaping @Sendable () -> Void
        ) {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            scheduler.beginSource()
            if let pending {
                discardPending(
                    arrivalMs >= pending.attempt.deadline.atMs ? .deadline : .newerOriginal)
            }
            guard case .pixelBuffer(let buffer) = frame.storage,
                CVPixelBufferGetIOSurface(buffer) != nil,
                StreamingFrameInterpolationPolicy.supportedPixelFormats.contains(
                    CVPixelBufferGetPixelFormatType(buffer))
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(.sourceFormat), scope: scope)
                return
            }
            let srcW = CVPixelBufferGetWidth(buffer)
            let srcH = CVPixelBufferGetHeight(buffer)
            guard StreamingFrameInterpolationPolicy.accepts(width: srcW, height: srcH)
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(.sourceSize), scope: scope)
                return
            }
            let work = StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: srcW, sourceHeight: srcH, preference: resolutionPreference)
            let format = Format(
                sourceWidth: srcW, sourceHeight: srcH, workWidth: work.x, workHeight: work.y,
                pixelFormat: CVPixelBufferGetPixelFormatType(buffer))

            let current = Source(
                frame: frame, format: format, timestamp: timestamp, arrivalMs: arrivalMs)
            let before = previous
            previous = current
            var observation: StreamingFrameInterpolationCadence.Observation
            if let decodedObservation = frame.timing.cadence {
                observation = decodedObservation
                observation.maxDisplayRefreshHz = maxDisplayRefreshHz
                if let sourceMode = observation.sourceMode,
                    maxDisplayRefreshHz < sourceMode.requiredDisplayRefreshHz
                {
                    observation.eligibleMode = nil
                    observation.reason = .displayRateInsufficient
                }
                if let before, let sourceMode = observation.sourceMode {
                    let pairTicks = timestamp &- before.timestamp
                    let expected: UInt32 = sourceMode.isHighFrameRate ? 1_500 : 3_000
                    if pairTicks < expected * 4 / 5 || pairTicks > expected * 6 / 5 {
                        observation.eligibleMode = nil
                        observation.reason = .sourceGap
                    }
                }
            } else {
                if let before {
                    _ = cadence.observe(
                        previous: before.timestamp, current: timestamp,
                        arrivalIntervalMs: arrivalMs - before.arrivalMs,
                        maxDisplayRefreshHz: maxDisplayRefreshHz)
                }
                observation = cadence.observation
            }
            let mode = observation.eligibleMode
            telemetry.recordFrameInterpolation(.cadenceObserved(observation), scope: scope)
            let historyChanged =
                before.map {
                    $0.format != format || $0.frame.timing.formatEpoch != frame.timing.formatEpoch
                        || $0.frame.rotationDegrees != frame.rotationDegrees
                        || $0.frame.colorConfiguration != frame.colorConfiguration
                } ?? true
            if historyChanged {
                scheduler.resetTimeline()
                recordSourceChange(before: before, current: current, scope: scope)
                // 像素历史退役独立于 RTP 模式；专用队列上的帧身份缓存随之失效。
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }
            if observation.reason == .clockDiscontinuity {
                scheduler.resetTimeline()
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }

            if requestedFormat?.matchesWorkSize(format) != true {
                guard !working else {
                    telemetry.recordFrameInterpolation(.skipped(.processorBusy), scope: scope)
                    return
                }
                telemetry.recordFrameInterpolation(.skipped(.warmingUp), scope: scope)
                prepare(format, scope: scope, pipelines: pipelines)
                return
            }
            guard ready else {
                telemetry.recordFrameInterpolation(
                    .skipped(working ? .warmingUp : .processorUnavailable), scope: scope)
                return
            }
            guard !historyChanged, let before else {
                telemetry.recordFrameInterpolation(.skipped(.historyChanged), scope: scope)
                return
            }
            guard let mode else {
                telemetry.recordFrameInterpolation(.skipped(.cadence), scope: scope)
                return
            }
            telemetry.recordFrameInterpolation(.modeChanged(mode), scope: scope)
            let initial = StreamingFrameInterpolationBudget.requiredMilliseconds(
                workHeight: format.workHeight, candidateP95Ms: nil, drawableAcquireP95Ms: nil)
            let plan = scheduler.schedule(
                previousID: before.frame.identifier, sourceID: frame.identifier, mode: mode,
                ticks: timestamp &- before.timestamp, arrivalMs: arrivalMs,
                generationBudgetMs: initial, originalGpuBudgetMs: originalGpuBudgetMs)
            guard scheduler.canStartGeneration else {
                telemetry.recordFrameInterpolation(.skipped(.latencyBudget), scope: scope)
                return
            }
            let pairing = scheduler.pairing(
                previousID: before.frame.identifier, targetMs: plan.generatedAtMs,
                requestedMs: plan.generatedRequestAtMs)
            telemetry.recordFrameInterpolation(.pairingChecked(pairing), scope: scope)
            // 前原帧已经提交才启动候选；当前原帧随即获得提交机会。
            if let rejection = pairing.rejection {
                telemetry.recordFrameInterpolation(.skipped(rejection), scope: scope)
                return
            }
            guard !working else {
                telemetry.recordFrameInterpolation(.skipped(.processorBusy), scope: scope)
                return
            }
            let deadline = scheduler.generatedDeadline(for: plan)
            let required = scheduler.candidateProcessingBudgetMs
            let enqueuedAt = StreamingFrameFeedbackClock.nowMilliseconds
            let remaining = deadline.atMs - enqueuedAt
            telemetry.recordFrameInterpolation(
                .budgetConsidered(.init(remainingMs: remaining, requiredMs: required)), scope: scope
            )
            guard remaining > 0 else {
                telemetry.recordFrameInterpolation(.skipped(.deadline), scope: scope)
                return
            }
            guard remaining > required else {
                telemetry.recordFrameInterpolation(.skipped(.budgetInsufficient), scope: scope)
                return
            }
            guard let receipt = scheduler.startCandidate(sourceID: frame.identifier, at: enqueuedAt)
            else {
                telemetry.recordFrameInterpolation(.skipped(.latencyBudget), scope: scope)
                return
            }
            let attempt = Attempt(
                receipt: receipt, scope: scope, mode: mode, deadline: deadline,
                arrivalMs: arrivalMs,
                enqueuedAtMs: enqueuedAt, targetPresentAtMs: plan.generatedAtMs,
                requestedPresentAtMs: plan.generatedRequestAtMs)
            pending = .init(
                followingFrame: frame, previousID: before.frame.identifier, attempt: attempt)
            working = true
            let currentRevision = revision
            telemetry.recordFrameInterpolation(.attempted, scope: scope)
            processingQueue.async { [self] in
                process(
                    previous: before, current: current, attempt: attempt,
                    expectedRevision: currentRevision, wake: wake)
            }
            renderQueue.asyncAfter(
                deadline: .now() + .nanoseconds(Int(remaining * 1_000_000)), execute: wake)
        }

        func isWaiting(for frameID: UInt64?) -> Bool {
            guard let pending else { return false }
            return pending.output == nil
                && pending.attempt.deadline.allows(
                    frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
        }

        func readyAttempt(for frameID: UInt64?) -> Attempt? {
            guard let pending, pending.output != nil, pending.attempt.deadline.sourceID == frameID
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
            guard let output = pending.output,
                pending.attempt.deadline.allows(
                    frameID, nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
            else {
                discardPending(.deadline)
                return nil
            }
            self.pending = nil
            return .init(
                followingFrame: pending.followingFrame, previousID: pending.previousID,
                output: output, attempt: pending.attempt)
        }

        private func recordSourceChange(
            before: Source?, current: Source, scope: StreamExecutionScope
        ) {
            func describe(_ source: Source) -> StreamingFrameInterpolationTrace.SourceDescription {
                .init(
                    width: source.format.sourceWidth, height: source.format.sourceHeight,
                    workWidth: source.format.workWidth, workHeight: source.format.workHeight,
                    pixelFormatCode: source.format.pixelFormat,
                    rotationDegrees: source.frame.rotationDegrees)
            }
            let description = describe(current)
            telemetry.recordFrameInterpolation(.sourceChanged(description), scope: scope)
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            guard before == nil || now - lastSourceTraceAtMs >= 1_000,
                let context = scope.presentation
            else { return }
            lastSourceTraceAtMs = now
            var payload = description.tracePayload()
            if let before { payload["previousSource"] = .object(describe(before).tracePayload()) }
            payload["colorConfigurationChanged"] = .bool(
                before.map { $0.frame.colorConfiguration != current.frame.colorConfiguration }
                    ?? false)
            payload["renderEpoch"] = .integer(Int64(clamping: scope.renderEpoch))
            payload["surfaceRevision"] = .integer(Int64(clamping: scope.surfaceRevision))
            IOSRuntimeTrace.state(
                domain: "ios-streaming", event: "frameInterpolationSourceChanged",
                payload: streamingPresentationTracePayload(payload, context: context),
                dimension: .presentation, importance: .key, operationID: context.attemptID)
        }

        private func prepare(
            _ format: Format, scope: StreamExecutionScope, pipelines: StreamingRenderPipelines
        ) {
            requestedFormat = format
            ready = false
            working = true
            let currentRevision = revision
            processingQueue.async { [self] in
                session = nil
                let result = makeSession(for: format, device: pipelines.device)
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
                    guard self.revision == currentRevision else { return }
                    working = false
                    ready = available
                    telemetry.recordFrameInterpolation(.prepared(preparation), scope: scope)
                }
            }
        }

        private func makeSession(for format: Format, device: any MTLDevice)
            -> (session: Session?, preparation: StreamingFrameInterpolationTrace.Preparation)
        {
            var preparation = StreamingFrameInterpolationTrace.Preparation(
                width: format.sourceWidth, height: format.sourceHeight,
                workWidth: format.workWidth, workHeight: format.workHeight,
                pixelFormat: format.pixelFormat)
            preparation.stage = .sourcePixelFormat
            let supportedFormats = StreamingFrameInterpolationPolicy.supportedPixelFormats
            preparation.supportedPixelFormats = supportedFormats
            guard supportedFormats.contains(format.pixelFormat) else { return (nil, preparation) }

            preparation.stage = .metalResources
            do {
                let processor = try StreamingOpticalFlowFrameProcessor(
                    device: device, workWidth: format.workWidth, workHeight: format.workHeight)
                preparation.stage = .ready
                return (.init(processor: processor), preparation)
            } catch {
                let nsError = error as NSError
                preparation.statusCode = Int64(nsError.code)
                preparation.errorDomain = nsError.domain
                return (nil, preparation)
            }
        }

        private func process(
            previous: Source, current: Source, attempt: Attempt, expectedRevision: UInt64,
            wake: @escaping @Sendable () -> Void
        ) {
            let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
            telemetry.recordFrameInterpolation(
                .timing(.processingQueue, startedAt - attempt.enqueuedAtMs), scope: attempt.scope)
            guard startedAt < attempt.deadline.atMs else {
                finish(
                    attempt, output: nil, failure: .deadline,
                    expectedRevision: expectedRevision, wake: wake)
                return
            }
            guard let session else {
                finish(
                    attempt, output: nil, failure: .processorResources,
                    expectedRevision: expectedRevision, wake: wake)
                return
            }
            // 零阻塞编码并提交 GPU，由 Metal 完成回调异步派回 renderQueue。
            session.processor.generateAsync(
                previous: previous.frame, current: current.frame,
                isHighFrameRate: attempt.mode.isHighFrameRate
            ) { [self] result in
                switch result {
                case .success(let generated):
                    let timing = generated.timing
                    if timing.sceneCut || generated.output == nil {
                        finish(
                            attempt, output: nil, failure: .sceneCut,
                            expectedRevision: expectedRevision, wake: wake, timing: timing)
                    } else {
                        finish(
                            attempt, output: generated.output, failure: .processorError,
                            expectedRevision: expectedRevision, wake: wake, timing: timing
                        )
                    }
                case .failure(let error):
                    let nsError = error as NSError
                    telemetry.recordFrameInterpolation(
                        .processingFailed(code: Int64(nsError.code), domain: nsError.domain),
                        scope: attempt.scope)
                    processingQueue.async { [self] in session.processor.invalidateHistory() }
                    finish(
                        attempt, output: nil, failure: .processorError,
                        expectedRevision: expectedRevision, wake: wake)
                }
            }
        }

        private func finish(
            _ attempt: Attempt, output: StreamingGeneratedTextureLease?,
            failure: StreamingFrameInterpolationTrace.Reason, expectedRevision: UInt64,
            wake: @escaping @Sendable () -> Void, timing: StreamingFrameGenerationTiming? = nil
        ) {
            let completedAt = StreamingFrameFeedbackClock.nowMilliseconds
            renderQueue.async { [self] in
                defer { wake() }
                guard self.revision == expectedRevision else { return }
                working = false
                let finishedAt = StreamingFrameFeedbackClock.nowMilliseconds
                let cost = StreamingPresentationScheduler.CandidateCost(
                    receipt: attempt.receipt, ms: finishedAt - attempt.enqueuedAtMs,
                    gpuMs: timing?.totalGPUMs ?? 0, atMs: finishedAt,
                    reusedPyramid: timing?.reusedPyramid ?? false, succeeded: timing != nil,
                    outputAvailable: output != nil,
                    deadlineMet: finishedAt < attempt.deadline.atMs,
                    encodeMs: timing?.cpuEncodeMs ?? 0, gpuQueueMs: timing?.gpuQueueMs ?? 0,
                    completionDispatchMs: max(0, finishedAt - completedAt))
                lastCandidateCost = cost
                telemetry.recordCandidateCompletion(cost, timing: timing, scope: attempt.scope)
                let id = attempt.deadline.sourceID
                guard pending?.attempt.deadline.sourceID == id,
                    pending?.attempt.scope == attempt.scope
                else { return }
                let now = StreamingFrameFeedbackClock.nowMilliseconds
                if now >= attempt.deadline.atMs {
                    discardPending(.deadline)
                } else if let output {
                    pending?.output = output
                    telemetry.recordFrameInterpolation(
                        .ready(now - attempt.arrivalMs), scope: attempt.scope)
                } else {
                    discardPending(failure)
                }
            }
        }
    #endif
}

@main struct IntegrationReview {
    static func frame(_ id: UInt64, _ ticks: UInt32) -> StreamingDecodedFrameRef {
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(kCFAllocatorDefault, 960, 540, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer) == kCVReturnSuccess)
        var result = StreamingDecodedFrameRef(identifier: id, storage: .pixelBuffer(buffer!))
        result.timing.cadence = .init(sourceMode: .fps30To60, eligibleMode: .fps30To60, reason: nil, rtpDeltaTicks: 3000, maxDisplayRefreshHz: 120)
        result.timing.rtpTimestamp = ticks
        return result
    }
    static func warm(_ scheduler: inout StreamingPresentationScheduler) {
        let start = StreamingFrameFeedbackClock.nowMilliseconds - 1000
        for index in 0..<8 {
            let at = start + Double(index)*35
            _ = scheduler.updateDisplay(.init(epoch: 1, sampledAtMs: at, nextDisplayAtMs: at+8.333, intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: at, profile: .balanced)
            let r = scheduler.reserveDrawable(capacity: 3)!
            let t = scheduler.commit(r, kind: .original, sourceID: UInt64(10000+index), timing: .init(targetMs: at+32, requestedMs: at+14), submittedMs: at, deliveredAtMs: at, baselineEligible: true)!
            scheduler.completed(t, succeeded: true, atMs: at+2)
            _ = scheduler.presented(t, atMs: at+32)
        }
    }
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Metal unavailable") }
        let pipelines = StreamingRenderPipelines(device: device)
        var rows: [[String:Any]] = []
        for before in [true, false] {
            let q = DispatchQueue(label: before ? "review.before" : "review.after")
            let telemetry = StreamingDisplayTelemetry()
            let old = BeforeStreamingFrameInterpolator(renderQueue: q, telemetry: telemetry)
            let current = StreamingFrameInterpolator(renderQueue: q, telemetry: telemetry)
            var scheduler = StreamingPresentationScheduler()
            func offer(_ id: UInt64, ticks: UInt32) {
                let at = StreamingFrameFeedbackClock.nowMilliseconds
                _ = scheduler.updateDisplay(.init(epoch: 1, sampledAtMs: at, nextDisplayAtMs: at+8.333, intervalMs: 8.333, sampleCount: 8, maximumHz: 120), at: at, profile: .balanced)
                scheduler.observeSource(.init(), replaced: 0, workHeight: 540)
                if before { old.offer(frame(id,ticks), timestamp: ticks, arrivalMs: at, scope: .init(), scheduler: &scheduler, originalGpuBudgetMs: 2, maxDisplayRefreshHz: 120, pipelines: pipelines, resolutionPreference: .p540, wake: {}) }
                else { current.offer(frame(id,ticks), timestamp: ticks, arrivalMs: at, scope: .init(), scheduler: &scheduler, originalGpuBudgetMs: 2, maxDisplayRefreshHz: 120, pipelines: pipelines, resolutionPreference: .p540, wake: {}) }
            }
            q.sync { offer(1, ticks: 0) }
            precondition(telemetry.prepared.wait(timeout: .now()+10) == .success)
            precondition(telemetry.snapshot.lastPreparation?.stage == .ready)
            var first: [String:Any] = [:], second: [String:Any] = [:]
            q.sync {
                warm(&scheduler)
                offer(2, ticks: 3000)
                first = ["waitMs":scheduler.originalWaitMs(for: 2, nowMs: StreamingFrameFeedbackClock.nowMilliseconds), "state":scheduler.pipelineSnapshot.state, "generationPermitted":scheduler.canStartGeneration]
                offer(3, ticks: 6000)
                second = ["waitMs":scheduler.originalWaitMs(for: 3, nowMs: StreamingFrameFeedbackClock.nowMilliseconds), "state":scheduler.pipelineSnapshot.state, "generationPermitted":scheduler.canStartGeneration]
                if before { old.reset() } else { current.reset() }
            }
            if before { precondition((second["waitMs"] as! Double) > 0) }
            else { precondition(first["state"] as! String == "phase-reanchor"); precondition(second["waitMs"] as! Double == 0); precondition(!(second["generationPermitted"] as! Bool)) }
            precondition(telemetry.snapshot.attemptedCount == 0)
            rows.append(["before":before,"firstMismatch":first,"secondMismatch":second,"attemptedCount":telemetry.snapshot.attemptedCount,"skipIdentityCount":telemetry.snapshot.skipped[.previousOriginalIdentityMismatch] ?? 0])
        }
        let result: [String:Any] = ["productionInterpolatorAndScheduler":true,"metalProcessorPreparation":"real GPU resources and production shaders", "pixelGeneration":"not invoked: identity mismatch", "cases":rows]
        print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]), encoding: .utf8)!)
    }
}

enum ProbeLibrary { static let value: any MTLLibrary = try! MTLCreateSystemDefaultDevice()!.makeLibrary(source: #"""
#include <metal_stdlib>
using namespace metal;

// MARK: - 纯 Metal 轻量光流帧生成管线

struct OpticalFlowParams {
    float2 coarseToFineScale;
    int radius;
    int hasCoarse;
};

struct OpticalFlowSceneCutState {
    float meanAbsDiff;
    float changedRatio;
    uint isSceneCut;
    uint padding;
};

struct OpticalFlowWarpUniforms {
    float3x3 colorMatrix;
    float4 colorOffsetAndPhase;
    float2 flowToUvScale;
    uint isBgra;
    uint padding;
};
// 直接从 NV12 Plane 0 (Y) 做 2x2 硬件双线性抗混叠降采样，生成金字塔 L0，跳过全尺寸 BGRA 转换。
kernel void streamingPyramidFromNV12(
    texture2d<float, access::sample> sourceY [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        sourceY.sample(s, base + float2(-d.x, -d.y)).r +
        sourceY.sample(s, base + float2( d.x, -d.y)).r +
        sourceY.sample(s, base + float2(-d.x,  d.y)).r +
        sourceY.sample(s, base + float2( d.x,  d.y)).r);
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 兼容 BGRA 源帧直接生成金字塔 L0。
kernel void streamingPyramidFromBGRA(
    texture2d<float, access::sample> sourceBGRA [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    constexpr float3 kLuma = float3(0.2126, 0.7152, 0.0722);
    float y = 0.25 * (
        dot(sourceBGRA.sample(s, base + float2(-d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2(-d.x,  d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x,  d.y)).rgb, kLuma));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 金字塔逐级 4-tap 抗混叠降采样（L0->L1->L2->L3）。
kernel void streamingPyramidDownsample(
    texture2d<half, access::sample> source [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        float(source.sample(s, base + float2(-d.x, -d.y)).r) +
        float(source.sample(s, base + float2( d.x, -d.y)).r) +
        float(source.sample(s, base + float2(-d.x,  d.y)).r) +
        float(source.sample(s, base + float2( d.x,  d.y)).r));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 在最粗层 L3 上单线程组归约检测场景切换（切镜/黑屏/菜单瞬切），零 CPU 往返。
kernel void streamingSceneCutReduce(
    texture2d<half, access::read> prevL3 [[texture(0)]],
    texture2d<half, access::read> currL3 [[texture(1)]],
    device OpticalFlowSceneCutState* state [[buffer(0)]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tsize [[threads_per_threadgroup]]) {
    threadgroup float diffAccum[64];
    threadgroup float changeAccum[64];
    uint width = currL3.get_width();
    uint height = currL3.get_height();
    uint tid = lid.y * tsize.x + lid.x;
    float sumDiff = 0.0;
    float sumChanged = 0.0;
    for (uint y = lid.y; y < height; y += tsize.y) {
        for (uint x = lid.x; x < width; x += tsize.x) {
            float d = abs(float(currL3.read(uint2(x, y)).r) - float(prevL3.read(uint2(x, y)).r));
            sumDiff += d;
            sumChanged += (d > 0.14) ? 1.0 : 0.0;
        }
    }
    diffAccum[tid] = sumDiff;
    changeAccum[tid] = sumChanged;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32; stride > 0; stride >>= 1) {
        if (tid < stride) {
            diffAccum[tid] += diffAccum[tid + stride];
            changeAccum[tid] += changeAccum[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) {
        float total = max(1.0, float(width * height));
        float meanDiff = diffAccum[0] / total;
        float changed = changeAccum[0] / total;
        state->meanAbsDiff = meanDiff;
        state->changedRatio = changed;
        state->isSceneCut = (meanDiff > 0.24 && changed > 0.55) ? 1u : 0u;
        state->padding = 0u;
    }
}

inline float opticalFlowPatchCost(
    thread const float patch[9],
    texture2d<half, access::sample> target,
    sampler s,
    float2 center,
    float2 invSize) {
    float c = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            float b = float(target.sample(s, (center + float2(px, py)) * invSize).r);
            float d = patch[k++] - b;
            c += d * d;
        }
    }
    return c;
}

// 粗层（L3/L2/L1）使用 threadgroup 缓存参考块，执行局部搜索并附带亚像素抛物线拟合。
// 计算从 source 指向 target 的位移 flow：target(p + flow) ≈ source(p)。
kernel void streamingOpticalFlowCoarse(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 四周 1 像素光环 = 10x10 共享亮度块，避免内层 3x3 patch 重复读取全局纹理。
    threadgroup half tile[10][10];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(1, 1);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 100; idx += 64) {
        int ty = int(idx / 10);
        int tx = int(idx % 10);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 seed = float2(0.0);
    if (params.hasCoarse != 0) {
        float2 uv = (float2(gid) + 0.5) * invSize;
        seed = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;
    }

    int lx = int(lid.x) + 1;
    int ly = int(lid.y) + 1;
    // 预取本像素 3x3 patch 到寄存器
    float patch[9];
    patch[0] = float(tile[ly - 1][lx - 1]);
    patch[1] = float(tile[ly - 1][lx]);
    patch[2] = float(tile[ly - 1][lx + 1]);
    patch[3] = float(tile[ly][lx - 1]);
    patch[4] = float(tile[ly][lx]);
    patch[5] = float(tile[ly][lx + 1]);
    patch[6] = float(tile[ly + 1][lx - 1]);
    patch[7] = float(tile[ly + 1][lx]);
    patch[8] = float(tile[ly + 1][lx + 1]);

    float2 basePos = float2(gid) + seed + 0.5;
    float bestCost = 1e9;
    int bestDx = 0;
    int bestDy = 0;
    int radius = params.radius;
    for (int dy = -radius; dy <= radius; ++dy) {
        for (int dx = -radius; dx <= radius; ++dx) {
            float2 cand = basePos + float2(dx, dy);
            float cost = 0.0;
            int k = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float b = float(target.sample(s, (cand + float2(px, py)) * invSize).r);
                    float d = patch[k++] - b;
                    cost += d * d;
                }
            }
            float2 totalFlow = seed + float2(dx, dy);
            // 低纹理区偏向小位移，减少静态/平滑背景误漂移。
            cost += dot(totalFlow, totalFlow) * 1e-5;
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = dx;
                bestDy = dy;
            }
        }
    }

    // 3x3 中心做单步亚像素抛物线拟合（仅额外采样左右上下 4 个半像素残差）
    float2 bestPos = basePos + float2(bestDx, bestDy);
    float c0 = opticalFlowPatchCost(patch, target, s, bestPos, invSize);
    float cxL = opticalFlowPatchCost(patch, target, s, bestPos + float2(-0.5, 0.0), invSize);
    float cxR = opticalFlowPatchCost(patch, target, s, bestPos + float2( 0.5, 0.0), invSize);
    float cyU = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0, -0.5), invSize);
    float cyD = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0,  0.5), invSize);
    float subX = 0.0;
    float subY = 0.0;
    float denomX = cxL + cxR - 2.0 * c0;
    if (denomX > 1e-5) subX = clamp(0.25 * (cxL - cxR) / denomX, -0.5, 0.5);
    float denomY = cyU + cyD - 2.0 * c0;
    if (denomY > 1e-5) subY = clamp(0.25 * (cyU - cyD) / denomY, -0.5, 0.5);

    float2 flow = seed + float2(float(bestDx) + subX, float(bestDy) + subY);
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 细层（L0）采用 2 次迭代式亚像素 Lucas-Kanade 精化，比暴力块匹配快 4~8 倍。
kernel void streamingOpticalFlowRefineLK(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 2 像素光环 = 12x12（支持 3x3 窗口内每个像素算中心差分梯度）。
    threadgroup half tile[12][12];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(2, 2);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 144; idx += 64) {
        int ty = int(idx / 12);
        int tx = int(idx % 12);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 uv = (float2(gid) + 0.5) * invSize;
    float2 flow = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;

    int lx = int(lid.x) + 2;
    int ly = int(lid.y) + 2;
    // 预计算 source 3x3 邻域的像素值与结构张量 (Ix, Iy)
    float srcVal[9];
    float ixVal[9];
    float iyVal[9];
    float sxx = 1e-4;
    float syy = 1e-4;
    float sxy = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            int cx = lx + px;
            int cy = ly + py;
            float c = float(tile[cy][cx]);
            float gx = 0.5 * (float(tile[cy][cx + 1]) - float(tile[cy][cx - 1]));
            float gy = 0.5 * (float(tile[cy + 1][cx]) - float(tile[cy - 1][cx]));
            srcVal[k] = c;
            ixVal[k] = gx;
            iyVal[k] = gy;
            sxx += gx * gx;
            syy += gy * gy;
            sxy += gx * gy;
            k++;
        }
    }
    float det = sxx * syy - sxy * sxy;
    if (det > 1e-6) {
        float invDet = 1.0 / det;
        // 2 次逆向合成高斯-牛顿迭代，每次更新限幅防止奇异发散。
        for (int iter = 0; iter < 2; ++iter) {
            float bx = 0.0;
            float by = 0.0;
            float2 center = float2(gid) + flow + 0.5;
            int idx = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float t = float(target.sample(s, (center + float2(px, py)) * invSize).r);
                    float it = srcVal[idx] - t;
                    bx += ixVal[idx] * it;
                    by += iyVal[idx] * it;
                    idx++;
                }
            }
            float2 delta = float2(
                (syy * bx - sxy * by) * invDet,
                (sxx * by - sxy * bx) * invDet);
            float mag = length(delta);
            if (mag > 1.5) delta *= (1.5 / mag);
            flow += delta;
            if (mag < 0.05) break;
        }
    }
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 3x3 边缘保持空间平滑（向量中值近似），抑制流场噪点与边缘孤立异常向量。
kernel void streamingOpticalFlowSmooth(
    texture2d<half, access::read> flowIn [[texture(0)]],
    texture2d<half, access::read> luma [[texture(1)]],
    texture2d<half, access::write> flowOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]) {
    int w = int(flowIn.get_width());
    int h = int(flowIn.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float centerLuma = float(luma.read(gid).r);
    float2 centerFlow = float2(flowIn.read(gid).xy);
    float2 sumFlow = centerFlow * 1.5;
    float sumWeight = 1.5;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            if (dx == 0 && dy == 0) continue;
            uint2 p = uint2(clamp(int2(gid) + int2(dx, dy), int2(0), int2(w - 1, h - 1)));
            float dl = abs(float(luma.read(p).r) - centerLuma);
            float2 nf = float2(flowIn.read(p).xy);
            float df = length(nf - centerFlow);
            // 亮度和运动向量双边权重，既抹平内部噪点又保护物体边界不粘连。
            float weight = exp(-dl * 14.0 - df * 0.45);
            sumFlow += nf * weight;
            sumWeight += weight;
        }
    }
    flowOut.write(half4(half2(sumFlow / sumWeight), 0, 0), gid);
}

// 辅助函数：按 NV12 或 BGRA 统一采样 RGB 与亮度。
inline float4 sampleSourceFrame(
    float2 uv,
    texture2d<float, access::sample> primary,
    texture2d<float, access::sample> chroma,
    constant OpticalFlowWarpUniforms& u,
    sampler s) {
    if (u.isBgra != 0) {
        float3 rgb = primary.sample(s, uv).rgb;
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        return float4(rgb, luma);
    }
    float y = primary.sample(s, uv).r;
    float2 cbcr = chroma.sample(s, uv).rg;
    float3 yuv = float3(y, cbcr.x, cbcr.y) + u.colorOffsetAndPhase.xyz;
    float3 rgb = saturate(u.colorMatrix * yuv);
    return float4(rgb, y);
}

// 单 Pass 双向 NV12/BGRA 直接 Warp + 前后向一致性遮挡加权 + 静态 HUD 保护。
// flowFwd: curr -> prev；flowBwd: prev -> curr。
kernel void streamingOpticalFlowWarp(
    texture2d<float, access::sample> prevPrimary [[texture(0)]],
    texture2d<float, access::sample> prevChroma [[texture(1)]],
    texture2d<float, access::sample> currPrimary [[texture(2)]],
    texture2d<float, access::sample> currChroma [[texture(3)]],
    texture2d<half, access::sample> flowFwd [[texture(4)]],
    texture2d<half, access::sample> flowBwd [[texture(5)]],
    texture2d<half, access::write> output [[texture(6)]],
    constant OpticalFlowWarpUniforms& u [[buffer(0)]],
    device const OpticalFlowSceneCutState* sceneCut [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(outW, outH);

    if (sceneCut->isSceneCut != 0) {
        float4 fallback = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        output.write(half4(half3(fallback.rgb), 1.0h), gid);
        return;
    }

    // 1. 中点一步回查，将定义在 prev/curr 上的双向流对齐到中间帧时刻 t = phase (0.5)。
    float2 f0 = float2(flowFwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 b0 = float2(flowBwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 v0 = 0.5 * (b0 - f0);
    float t = u.colorOffsetAndPhase.w;
    float2 bMid = float2(flowBwd.sample(s, clamp(uv - t * v0, 0.0, 1.0)).xy) * u.flowToUvScale;
    float2 fMid = float2(flowFwd.sample(s, clamp(uv + (1.0 - t) * v0, 0.0, 1.0)).xy) * u.flowToUvScale;

    // 2. 分别沿对称流、前向假设和后向假设评估遮挡与一致性。
    float2 vSym = 0.5 * (bMid - fMid);
    float2 uvPrevSym = clamp(uv - t * vSym, 0.0, 1.0);
    float2 uvCurrSym = clamp(uv + (1.0 - t) * vSym, 0.0, 1.0);

    float4 prevSample = sampleSourceFrame(uvPrevSym, prevPrimary, prevChroma, u, s);
    float4 currSample = sampleSourceFrame(uvCurrSym, currPrimary, currChroma, u, s);

    // 前后向流一致性误差（以 L0 像素为单位）
    float2 fbDiffPx = (fMid + bMid) / max(u.flowToUvScale, float2(1e-6));
    float fbErr = length(fbDiffPx);
    float photoErr = abs(prevSample.a - currSample.a);

    // 3. 静态 HUD/字幕保护：若流场提出较大位移但原位两帧几乎一致而 warp 后光度误差反增，回退静止采样。
    float motionPx = length(vSym / max(u.flowToUvScale, float2(1e-6)));
    float3 blended = mix(prevSample.rgb, currSample.rgb, t);
    if (motionPx > 0.75 && (photoErr > 0.08 || fbErr > 1.6)) {
        float4 prevStatic = sampleSourceFrame(uv, prevPrimary, prevChroma, u, s);
        float4 currStatic = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        float staticErr = abs(prevStatic.a - currStatic.a);
        if (staticErr + 0.03 < photoErr) {
            float keepStatic = smoothstep(0.03, 0.14, photoErr - staticErr);
            blended = mix(blended, mix(prevStatic.rgb, currStatic.rgb, t), keepStatic);
        } else if (fbErr > 1.6) {
            // 强遮挡边缘：根据单侧流场的光度残差偏向可见性更好的一侧，减少双影。
            float4 prevB = sampleSourceFrame(clamp(uv - t * bMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currB = sampleSourceFrame(clamp(uv + (1.0 - t) * bMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float4 prevF = sampleSourceFrame(clamp(uv + t * fMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currF = sampleSourceFrame(clamp(uv - (1.0 - t) * fMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float errB = abs(prevB.a - currB.a);
            float errF = abs(prevF.a - currF.a);
            float3 occColor = (errB <= errF) ? prevB.rgb : currF.rgb;
            float occWeight = smoothstep(1.6, 4.0, fbErr) * 0.75;
            blended = mix(blended, occColor, occWeight);
        }
    }

    output.write(half4(half3(blended), 1.0h), gid);
}

struct VertexUniforms {
    float2 scale;
    float2 padding;
    float3x3 texCoordTransform;
};

struct FragmentUniforms {
    float3x3 colorMatrix;
    float3 colorOffset;
    uint pictureFlags;
    float4 effects;
};

constant uint kSmoothBanding = 1u << 0;
constant uint kDitherOutput = 1u << 1;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex VertexOut streamingVertex(
    uint vertexID [[vertex_id]],
    constant VertexUniforms& uniforms [[buffer(0)]]
) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2(1.0, -1.0),
        float2(-1.0, 1.0),
        float2(1.0, 1.0)
    };
    constexpr float2 texCoords[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID] * uniforms.scale, 0.0, 1.0);
    float3 transformed = uniforms.texCoordTransform * float3(texCoords[vertexID], 1.0);
    out.texCoord = transformed.xy;
    return out;
}

float3 adjustedColor(float3 rgb, constant FragmentUniforms& uniforms) {
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    rgb = mix(float3(luma), rgb, uniforms.effects.x);
    rgb = (rgb - 0.5) * uniforms.effects.y + 0.5;
    return saturate(rgb * uniforms.effects.z);
}

float3 smoothBanding(texture2d<float> texture, float2 uv, float3 center, float3 sharpened) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 radius = 2.0 / float2(texture.get_width(), texture.get_height());
    float3 left = texture.sample(s, uv - float2(radius.x, 0)).rgb;
    float3 right = texture.sample(s, uv + float2(radius.x, 0)).rgb;
    float3 top = texture.sample(s, uv - float2(0, radius.y)).rgb;
    float3 bottom = texture.sample(s, uv + float2(0, radius.y)).rgb;
    float3 lo = min(center, min(min(left, right), min(top, bottom)));
    float3 hi = max(center, max(max(left, right), max(top, bottom)));
    float3 range = hi - lo;
    float contrast = max(range.r, max(range.g, range.b));
    // 低对比区域取平滑值并衰减锐化，保持边缘和纹理。
    float weight = 0.8 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, contrast));
    return mix(sharpened, (left + right + top + bottom) * 0.25, weight);
}

float4 outputColor(float3 rgb, float2 position, constant FragmentUniforms& uniforms) {
    rgb = adjustedColor(rgb, uniforms);
    if ((uniforms.pictureFlags & kDitherOutput) != 0) {
        // 固定在输出像素上的半级量化抖动，避免暗部逐帧闪烁。
        uint2 pixel = uint2(position);
        uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
        noise ^= noise >> 16;
        noise *= 0x7feb352du;
        noise ^= noise >> 15;
        rgb = saturate(rgb + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0);
    }
    return float4(rgb, 1.0);
}

float processedLuma(texture2d<float> texture, float2 uv, constant FragmentUniforms& uniforms) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float center = texture.sample(s, uv).r;
    float y = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(texture.get_width(), texture.get_height());
        float4 neighbors = float4(texture.sample(s, uv + float2(step.x, 0)).r,
            texture.sample(s, uv - float2(step.x, 0)).r,
            texture.sample(s, uv + float2(0, step.y)).r,
            texture.sample(s, uv - float2(0, step.y)).r);
        float lo = min(center, min(min(neighbors.x, neighbors.y), min(neighbors.z, neighbors.w)));
        float hi = max(center, max(max(neighbors.x, neighbors.y), max(neighbors.z, neighbors.w)));
        y = clamp(center + (center - dot(neighbors, float4(0.25))) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        y = smoothBanding(texture, uv, float3(center, 0.0, 0.0), float3(y, 0.0, 0.0)).r;
    }
    return y;
}

fragment float4 streamingNV12Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> chromaTexture [[texture(1)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float2 uv = chromaTexture.sample(textureSampler, in.texCoord).rg;
    float3 yuv = float3(y, uv.x, uv.y) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingI420Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> uTexture [[texture(1)]],
    texture2d<float> vTexture [[texture(2)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float u = uTexture.sample(textureSampler, in.texCoord).r;
    float v = vTexture.sample(textureSampler, in.texCoord).r;
    float3 yuv = float3(y, u, v) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingBGRAFragment(
    VertexOut in [[stage_in]],
    texture2d<float> videoTexture [[texture(0)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float3 center = videoTexture.sample(textureSampler, in.texCoord).rgb;
    float3 rgb = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(videoTexture.get_width(), videoTexture.get_height());
        float3 a = videoTexture.sample(textureSampler, in.texCoord + float2(step.x, 0)).rgb;
        float3 b = videoTexture.sample(textureSampler, in.texCoord - float2(step.x, 0)).rgb;
        float3 c = videoTexture.sample(textureSampler, in.texCoord + float2(0, step.y)).rgb;
        float3 d = videoTexture.sample(textureSampler, in.texCoord - float2(0, step.y)).rgb;
        float3 lo = min(rgb, min(min(a, b), min(c, d)));
        float3 hi = max(rgb, max(max(a, b), max(c, d)));
        rgb = clamp(rgb + (rgb - (a + b + c + d) * 0.25) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        rgb = smoothBanding(videoTexture, in.texCoord, center, rgb);
    }
    return outputColor(rgb, in.position.xy, uniforms);
}

"""#, options: nil) }
