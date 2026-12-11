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
    var sampleCount: Int { samples.count }

    var advanceMs: Double {
        guard samples.count >= 3 else { return 0 }
        let ordered = samples.sorted()
        return ordered[ordered.count / 2]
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
        generationBudgetMs: Double? = nil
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
        let upper = arrivalMs + advance + interval * 1.5
        let requiredTarget =
            previousTarget.map {
                2 * (arrivalMs + advance + processingLead) - $0
            } ?? 0
        // 相位切换或突发交付使旧 A 的中点预算超出前瞻时，B 保持最早原帧计划。
        let budgetTarget = requiredTarget <= upper ? requiredTarget : 0
        let earliest = max(arrivalMs + half + advance + processingLead, budgetTarget)
        let anchor =
            displayAnchorMs.map { phase in
                phase + ceil((earliest - phase) / half - 1e-9) * half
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
        let kind: Kind
        let sourceID: UInt64
        let targetMs: Double?
        let requestedMs: Double
        let submittedMs: Double
    }

    struct Timing: Sendable {
        let targetMs: Double?
        let requestedMs: Double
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
    }

    private var timeline = StreamingFrameInterpolationTimeline()
    private(set) var clock = StreamingFrameInterpolationPresentationClock()
    private(set) var originalPlan: StreamingFrameInterpolationTimeline.Plan?
    private(set) var lastOriginalSubmission: StreamingFrameInterpolationOriginalSubmission?
    private var originalSubmitByMs: Double = 0
    private var displayAnchorMs: Double?
    private var lastCommittedRequestMs: Double?
    private var generation: UInt64 = 0
    private var nextReservationID: UInt64 = 0
    private var drawableCapacity = 3
    private var resources: [UInt64: Resource] = [:]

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
        beginSource()
        timeline = .init()
        clock = .init()
        displayAnchorMs = nil
        lastOriginalSubmission = nil
        // 已提交的 SDK 票据继续持有实际资源，旧回调仅归还对应票据。
    }

    mutating func beginSource() { originalPlan = nil }
    mutating func resetTimeline() { timeline = .init() }

    @discardableResult
    mutating func schedule(
        previousID: UInt64, sourceID: UInt64, mode: StreamingFrameInterpolationMode,
        ticks: UInt32, arrivalMs: Double, generationBudgetMs: Double,
        originalGpuBudgetMs: Double
    ) -> StreamingFrameInterpolationTimeline.Plan {
        let plan = timeline.schedule(
            previousID: previousID, sourceID: sourceID, mode: mode, ticks: ticks,
            arrivalMs: arrivalMs, displayAnchorMs: displayAnchorMs,
            presentationAdvanceMs: clock.advanceMs(for: mode),
            previousOriginal: lastOriginalSubmission, generationBudgetMs: generationBudgetMs)
        originalPlan = plan
        let cost =
            originalGpuBudgetMs.isFinite && originalGpuBudgetMs > 0
            ? originalGpuBudgetMs : 2
        originalSubmitByMs = max(
            arrivalMs,
            min(plan.originalRequestAtMs - cost, arrivalMs + plan.intervalMs - cost - 1))
        return plan
    }

    func generatedDeadline(for plan: StreamingFrameInterpolationTimeline.Plan)
        -> StreamingFrameInterpolationDeadline
    {
        let processing = StreamingFrameInterpolationDeadline(
            sourceID: plan.sourceID, targetPresentAtMs: plan.generatedAtMs, mode: plan.mode,
            presentationAdvanceMs: plan.presentationAdvanceMs)
        return .init(sourceID: plan.sourceID, atMs: min(processing.atMs, originalSubmitByMs))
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
            plan?.originalRequestAtMs ?? nowMs, (lastCommittedRequestMs ?? -1) + 0.001)
        return .init(
            targetMs: plan.map { request + $0.presentationAdvanceMs }, requestedMs: request)
    }

    func originalWaitMs(for sourceID: UInt64?, nowMs: Double) -> Double {
        guard let plan = originalPlan, plan.sourceID == sourceID else { return 0 }
        return max(
            0,
            plan.originalRequestAtMs
                - StreamingFrameInterpolationTimeline.originalSubmitLeadMs(for: plan.intervalMs)
                - nowMs)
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

    // defer 只撤销获取/编码失败的预留；已提交票据由 completion/presented 归还。
    mutating func cancelAcquisition(_ reservation: Reservation) {
        guard let resource = resources[reservation.identifier],
            resource.reservation == reservation, resource.ticket == nil
        else { return }
        resources.removeValue(forKey: reservation.identifier)
    }

    mutating func commit(
        _ reservation: Reservation, kind: Kind, sourceID: UInt64,
        timing: Timing, submittedMs: Double
    ) -> Ticket? {
        guard var resource = resources[reservation.identifier], resource.ticket == nil,
            reservation.generation == generation, timing.requestedMs.isFinite,
            timing.requestedMs > (lastCommittedRequestMs ?? -1)
        else { return nil }
        if kind == .generated {
            guard canSubmitGenerated, originalPlan?.sourceID == sourceID,
                timing.requestedMs < (originalPlan?.originalRequestAtMs ?? 0),
                allowsGenerated(using: reservation)
            else { return nil }
        }
        let ticket = Ticket(
            reservation: reservation, kind: kind, sourceID: sourceID,
            targetMs: timing.targetMs, requestedMs: timing.requestedMs, submittedMs: submittedMs)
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

    mutating func completed(_ ticket: Ticket, succeeded: Bool) {
        let id = ticket.reservation.identifier
        guard var resource = resources[id], resource.ticket == ticket else { return }
        resource.gpuInFlight = false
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
        resource.drawableHeld = false
        resources[id] = resource
        releaseIfFinished(id)
        guard ticket.reservation.generation == generation,
            let atMs, atMs.isFinite, atMs >= ticket.submittedMs
        else { return false }
        displayAnchorMs = max(displayAnchorMs ?? atMs, atMs)
        if ticket.targetMs != nil {
            clock.observe(requestedAtMs: ticket.requestedMs, presentedAtMs: atMs)
        }
        return true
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


enum StreamingVideoFrameDropReason: String {
    case ingressCoalesced
    case unsupportedBufferType
    case unsupportedPixelFormat
    case textureImportFailed
    case drawableUnavailable
    case encoderUnavailable
    case pipelineUnavailable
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
            presentationScheduler: presentationScheduler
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


final class PresentationSmokeTests: XCTestCase {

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
                XCTAssertLessThanOrEqual(plan.originalRequestAtMs - arrival, interval * 1.5 + 0.001)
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
                        scheduler.completed(event.ticket, succeeded: true)
                    } else {
                        scheduler.presented(event.ticket, atMs: event.atMs)
                    }
                }
            }
            for index in 1...180 {
                let arrival = 100 + Double(index) * interval
                drain(until: arrival + 0.4)
                let plan = scheduler.schedule(
                    previousID: UInt64(index - 1), sourceID: UInt64(index), mode: mode,
                    ticks: ticks, arrivalMs: arrival, generationBudgetMs: budget,
                    originalGpuBudgetMs: 4.5)
                XCTAssertLessThanOrEqual(plan.originalRequestAtMs - arrival, interval * 1.5 + 0.001)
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
                    submittedAt + 4.5, arrival + interval, "frame \(index), mode \(mode)")
                let timing = scheduler.originalTiming(for: UInt64(index), nowMs: submittedAt)
                let ticket = try XCTUnwrap(
                    scheduler.commit(
                        reservation, kind: .original, sourceID: UInt64(index), timing: timing,
                        submittedMs: submittedAt))
                events.append((submittedAt + 4.5, ticket, true))
                events.append((ticket.requestedMs + phase, ticket, false))
                originals += 1
                XCTAssertLessThanOrEqual(scheduler.snapshot.drawableReservations, 3)
            }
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
}

let suite = XCTestSuite(forTestCaseClass: PresentationSmokeTests.self)
suite.run()
guard let run = suite.testRun, run.executionCount == 20, run.hasSucceeded else { exit(1) }
print("PRODUCTION_PRESENTATION_SMOKE_PASS tests=20")
