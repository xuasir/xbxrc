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
    enum PhaseCorrection: Sendable { case ahead, behind }

    struct Plan: Sendable {
        let sourceID: UInt64
        let mode: StreamingFrameInterpolationMode
        let originalAtMs: Double
        let generatedAtMs: Double
        let intervalMs: Double
        let reanchored: Bool
        let phaseCorrection: PhaseCorrection?
        let presentationAdvanceMs: Double

        var originalRequestAtMs: Double { originalAtMs - presentationAdvanceMs }
        var generatedRequestAtMs: Double { generatedAtMs - presentationAdvanceMs }
    }

    private(set) var lastPlan: Plan?
    private var lastRTP: UInt32 = 0
    private var logicalMs = 0.0
    private var lastDeliveryMs = 0.0
    private var anchorAgeMs = 0.0
    private var driftStartMs = 0.0
    private var driftSumMs = 0.0
    private var driftCount = 0

    mutating func schedule(
        sourceID: UInt64, timestamp: UInt32, mode: StreamingFrameInterpolationMode,
        arrivalMs: Double, directEarliestMs: Double, holdMs: Double,
        earliestRequestMs: Double, lastCommittedTargetMs: Double?, latestTargetMs: Double,
        display: StreamingDisplayClockSnapshot, presentationAdvanceMs: Double
    ) -> Plan {
        let nominal = 2_000 / Double(mode.requiredDisplayRefreshHz)
        let displayIntervalMs = display.intervalMs
        let ticks = timestamp &- lastRTP
        let continuing =
            lastPlan?.mode == mode && ticks > 0 && ticks <= 45_000
            && arrivalMs - lastDeliveryMs < 500
        let previousLogical = logicalMs
        var target = 0.0
        var advance = presentationAdvanceMs
        var correction: PhaseCorrection?
        if continuing, let previous = lastPlan {
            logicalMs += Double(ticks) / 90
            // 到达偏差只在完整长窗内修正未来目标，单个抖动样本不会改锚。
            driftSumMs += arrivalMs + anchorAgeMs - logicalMs
            driftCount += 1
            if arrivalMs - driftStartMs >= 2_000 {
                let correction = driftSumMs / Double(driftCount)
                if abs(correction) >= displayIntervalMs {
                    logicalMs += min(displayIntervalMs, max(-displayIntervalMs, correction))
                }
                driftStartMs = arrivalMs
                driftSumMs = 0
                driftCount = 0
            }
            advance = previous.presentationAdvanceMs + min(
                displayIntervalMs / 4,
                max(-displayIntervalMs / 4, presentationAdvanceMs - previous.presentationAdvanceMs))
            target = max(display.nearestSlot(to: logicalMs), previous.originalAtMs + displayIntervalMs)
            if target - advance < earliestRequestMs || target <= (lastCommittedTargetMs ?? -1) {
                correction = .behind
            } else if target > latestTargetMs {
                correction = .ahead
            }
        }
        let reanchored = !continuing || correction != nil
        if reanchored {
            // 前瞻只加在交付基准上。渲染队列晚醒和已签发票据各自只给出下界。
            let fixed = display.slot(atOrAfter: display.slot(atOrAfter: directEarliestMs) + holdMs)
            advance = presentationAdvanceMs
            let earliest = max(earliestRequestMs + advance, (lastCommittedTargetMs ?? -1) + 0.001)
            target = max(fixed, display.slot(atOrAfter: earliest))
            logicalMs = target
            anchorAgeMs = fixed - arrivalMs
            driftStartMs = arrivalMs
            driftSumMs = 0
            driftCount = 0
        }
        let generated = display.nearestSlot(
            to: reanchored ? logicalMs - nominal / 2 : (previousLogical + logicalMs) / 2)
        let plan = Plan(
            sourceID: sourceID, mode: mode, originalAtMs: target, generatedAtMs: generated,
            intervalMs: reanchored ? nominal : Double(ticks) / 90, reanchored: reanchored,
            phaseCorrection: correction, presentationAdvanceMs: advance)
        lastPlan = plan
        lastRTP = timestamp
        lastDeliveryMs = arrivalMs
        return plan
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(sourceID: UInt64, atMs: Double) {
        self.sourceID = sourceID
        self.atMs = atMs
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
        let playoutEpoch: UInt64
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
        var failureReason: String?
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
    private struct Slot: Sendable {
        let plan: StreamingFrameInterpolationTimeline.Plan
        let originalAcquireAtMs: Double
        let generatedSubmitByMs: Double
        let generatedAcquireAtMs: Double
    }
    private var slots: [UInt64: Slot] = [:]
    private var candidatePreviousID: UInt64?
    private var fixedPlayoutActive = false
    private var lastCommitted: Timing?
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
    private var originalGpuExecution = StreamingPipelineCostWindow()
    private var generatedGpuExecution = StreamingPipelineCostWindow()
    private var gpuOverloadSinceMs: Double?
    private var originalPreparation = StreamingPipelineCostWindow()
    private var generatedPreparation = StreamingPipelineCostWindow()
    private var candidate = StreamingPipelineCostWindow()
    private var candidateWarm = StreamingPipelineCostWindow()
    private var candidateGpu = StreamingPipelineCostWindow()
    private var acquire = StreamingPipelineCostWindow()
    private var governor = StreamingEnhancementGovernor()
    private var nowMs: Double = 0
    private var generationPermitted = false
    private var candidateStartedSourceID: UInt64?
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
    var needsAnchor: Bool { timeline.lastPlan == nil }
    var lockedMode: StreamingFrameInterpolationMode? { timeline.lastPlan?.mode }
    func hasPair(previousID: UInt64, sourceID: UInt64) -> Bool {
        candidatePreviousID == previousID && originalPlan?.sourceID == sourceID
    }
    var canUsePlayout: Bool { governor.denial(at: nowMs) == .none }
    var retainsSourcePairs: Bool {
        canUsePlayout && pipeline.state != "display-limited"
            && !(pipeline.state == "source-only" && pipeline.admissionReason == "gpu-throughput")
    }
    var playoutEpoch: UInt64 { pipeline.playoutEpoch }

    private func selectedCandidateCost(reusingPyramid: Bool) -> StreamingPipelineCostWindow {
        reusingPyramid ? candidateWarm : candidate
    }

    var workResolution: MobileFrameInterpolationResolution {
        let preference = pipeline.resolutionPreference
        guard preference == .automatic else { return preference }
        return needsAnchor ? .p540 : governor.automaticWorkResolution
    }

    mutating func updateDisplay(
        _ next: StreamingDisplayClockSnapshot, at now: Double,
        profile: MobileEnhancementLatencyPolicy, resolution: MobileFrameInterpolationResolution = .p720
    ) -> Bool {
        let rate = next.refreshHz(at: now)
        let epochChanged = displayClock.epoch != next.epoch
        let changed =
            epochChanged || (rate > 0 && confirmedRefreshHz != rate)
            || self.profile != profile || pipeline.resolutionPreference != resolution
        nowMs = now
        displayClock = next
        self.profile = profile
        pipeline.profile = profile
        pipeline.resolutionPreference = resolution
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
            pipeline.state = "clock-unavailable"
            pipeline.admissionReason = "clock-unavailable"
        }
        if changed {
            generation &+= 1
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
        originalGpuExecution = .init()
        generatedGpuExecution = .init()
        gpuOverloadSinceMs = nil
        generationPermitted = false
    }

    mutating func updateFormat(epoch: UInt64) {
        pipeline.formatEpoch = epoch
        generation &+= 1
        beginSource()
        baseline = .init()
        baselineFrozenMs = 0
        resetCandidateCosts()
        originalPreparation = .init()
        generatedPreparation = .init()
        originalGpu = .init()
        generatedGpu = .init()
        originalGpuExecution = .init()
        generatedGpuExecution = .init()
        gpuOverloadSinceMs = nil
    }

    mutating func updateEnvironment(at now: Double, thermalLevel: Int) {
        if candidate.count > 0 && !candidate.isFresh(at: now) && !candidateWarm.isFresh(at: now) {
            governor.recoverAtLowResolution()
        }
        governor.update(at: now, thermalLevel: thermalLevel)
        if !canUsePlayout && fixedPlayoutActive { resetTimeline() }
        pipeline.qualityLevel = governor.level
        pipeline.thermalLevel = thermalLevel
        pipeline.governorReason = governor.denial(at: now).rawValue
    }

    mutating func missedCandidateDeadline() {
        pipeline.deadlineMissCount += 1
        governor.observe(overBudget: true)
    }

    mutating func memoryPressure(at now: Double) {
        governor.memoryPressure(at: now)
        if fixedPlayoutActive { resetTimeline() }
    }

    mutating func observeCandidate(_ costMs: Double, gpuMs: Double, at now: Double) {
        observeCandidate(
            .init(
                receipt: .init(
                    budgetEpoch: generation, sourceID: originalPlan?.sourceID ?? 0,
                    workHeight: pipeline.workHeight,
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
                candidateWarm.observe(cost.ms, at: cost.atMs, maxGapMs: 1_000)
            } else {
                candidate.observe(cost.ms, at: cost.atMs, maxGapMs: 1_000)
            }
            if cost.gpuMs > 0 { candidateGpu.observe(cost.gpuMs, at: cost.atMs, maxGapMs: 1_000) }
        }
        pipeline.candidateMs = selectedCandidateCost(reusingPyramid: cost.reusedPyramid).p95
        pipeline.candidateWarmSampleCount = candidateWarm.count
        pipeline.candidateEncodeMs = cost.encodeMs
        pipeline.candidateGpuQueueMs = cost.gpuQueueMs
        pipeline.candidateCompletionDispatchMs = cost.completionDispatchMs
        let healthy =
            cost.succeeded && cost.deadlineMet && cost.ms <= cost.receipt.maximumCostMs
        governor.observe(overBudget: !healthy)
        pipeline.qualityLevel = governor.level
        if !healthy || !cost.outputAvailable {
            cancelGeneration(
                for: cost.receipt.sourceID,
                reason: !cost.deadlineMet ? "deadline" : cost.failureReason ?? "candidate-unavailable")
        }
    }

    private mutating func resetCandidateCosts() {
        candidate = .init()
        candidateWarm = .init()
        candidateGpu = .init()
        candidateStartedSourceID = nil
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
        updateWorkHeight(workHeight)
    }

    mutating func updateWorkHeight(_ height: Int) {
        guard pipeline.workHeight != height else { return }
        pipeline.workHeight = height
        resetCandidateCosts()
        generatedPreparation = .init()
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
            originalGpuExecution.observe(gpuMs, at: now)
            pipeline.originalGpuMs = originalGpu.p95
            pipeline.originalGpuQueueMs = max(0, queueMs)
        } else {
            generatedGpu.observe(total, at: now)
            generatedGpuExecution.observe(gpuMs, at: now)
            pipeline.generatedGpuMs = generatedGpu.p95
            pipeline.generatedGpuQueueMs = max(0, queueMs)
            if total > max(2, displayClock.intervalMs * 0.7) {
                governor.observe(overBudget: true)
            }
        }
    }

    func spatialDeadline(for frame: StreamingVideoFrameTiming, sourceID: UInt64? = nil, at now: Double) -> Double {
        let cap = pipeline.clientAgeCapMs > 0 ? pipeline.clientAgeCapMs : 50
        let ageDeadline = frame.deliveredAtMs + cap - originalGpuBudgetMs
        if let sourceID, let slot = slots[sourceID] { return slot.originalAcquireAtMs }
        return ageDeadline
    }

    func allowsSpatialPreparation(kind: Kind, frame: StreamingVideoFrameTiming, sourceID: UInt64? = nil, at now: Double)
        -> Bool
    {
        let cost =
            kind == .original
            ? originalPreparation.confirmedEstimate(initial: 3)
            : generatedPreparation.confirmedEstimate(initial: 3)
        let cap = pipeline.clientAgeCapMs > 0 ? pipeline.clientAgeCapMs : 50
        if fixedPlayoutActive, pipeline.estimatedGpuMsPerSecond + cost * Double(pipeline.sourceFPS) > 800 {
            return false
        }
        if kind == .original {
            return now + cost <= spatialDeadline(for: frame, sourceID: sourceID, at: now)
        }
        if let sourceID, let slot = slots[sourceID] { return now + cost < slot.generatedAcquireAtMs }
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
        resetTimeline()
        clock = .init()
        lastOriginalSubmission = nil
        baseline = .init()
        baselineFrozenMs = 0
        generationPermitted = false
        resetCandidateCosts()
        // 已提交的 SDK 票据继续持有实际资源，旧回调仅归还对应票据。
    }

    mutating func beginSource() {
        originalPlan = nil
        generationPermitted = false
        candidateStartedSourceID = nil
    }
    mutating func resetTimeline() {
        timeline = .init()
        slots.removeAll(keepingCapacity: true)
        fixedPlayoutActive = false
        pipeline.playoutEpoch &+= 1
        pipeline.additionalHoldMs = 0
        pipeline.originalSlotMs = nil
        pipeline.generatedSlotMs = nil
        pipeline.slotSourceID = nil
        pipeline.skippedSlotReason = nil
        beginSource()
    }

    mutating func retireOriginal(_ id: UInt64) { slots.removeValue(forKey: id) }

    func hasOriginalPlan(_ id: UInt64) -> Bool { slots[id] != nil }

    func originalTargetMs(for sourceID: UInt64) -> Double? { slots[sourceID]?.plan.originalAtMs }

    func canReplaceExpiredOriginal(_ id: UInt64, with nextID: UInt64, at now: Double) -> Bool {
        guard let head = slots[id], now >= head.plan.originalRequestAtMs else { return false }
        return originalWaitMs(for: nextID, nowMs: now) == 0
    }

    mutating func cancelGeneration(for sourceID: UInt64, reason: String, at now: Double? = nil) {
        guard originalPlan?.sourceID == sourceID else { return }
        nowMs = max(nowMs, now ?? nowMs)
        generationPermitted = false
        if pipeline.skippedSlotReason == nil { pipeline.skippedSlotReason = reason }
    }

    @discardableResult
    mutating func schedule(
        sourceID: UInt64, timestamp: UInt32, mode: StreamingFrameInterpolationMode,
        arrivalMs: Double, generationBudgetMs: Double, originalGpuBudgetMs: Double,
        reusingPyramid: Bool = false
    ) -> StreamingFrameInterpolationTimeline.Plan? {
        beginSource()
        nowMs = max(nowMs, arrivalMs)
        let hz = mode.requiredDisplayRefreshHz
        let period = 2_000 / Double(hz)
        pipeline.sourceFPS = hz / 2
        let denial = governor.denial(at: nowMs)
        let usableClock =
            actualRefreshHz >= hz
            || (actualRefreshHz == 0 && fixedPlayoutActive
                && confirmedRefreshHz >= hz && displayClock.intervalMs > 0)
        guard usableClock, denial == .none else {
            if fixedPlayoutActive && (actualRefreshHz > 0 || denial != .none) { resetTimeline() }
            pipeline.state =
                actualRefreshHz == 0
                ? "clock-unavailable"
                : actualRefreshHz < hz ? "display-limited" : "source-only"
            pipeline.admissionReason = denial == .none ? pipeline.state : denial.rawValue
            return nil
        }
        let displayInterval = displayClock.intervalMs
        let advance = clock.advanceMs(for: mode)
        let acquisition = acquire.confirmedEstimate(initial: 0.5)
        // deadline 截在 commit。drawable 获取、CPU 编码与调度余量仅用于倒推开画时刻。
        let encodeLead = acquisition + 1.5
        let postGpu = generatedGpu.confirmedEstimate(initial: 1.5)
        // 一次阻塞的 drawable 获取不能把后续原帧的主动等待推到几个源周期之外。
        let originalLead = min(originalGpuBudgetMs + encodeLead, period)
        let coldAdvance = clock.sampleCount < 3 ? 2 * displayInterval : advance
        let directAge = min(2 * period, max(baseline.p95, originalLead + coldAdvance))
        let hold = profile.fixedLookaheadMs(targetFPS: hz)
        // 冷启动定下的相位在时钟学成后仍然有效，另容纳刷新量化和一格交付抖动。
        let referenceAge = max(directAge, originalLead + 2 * displayInterval)
        let ageCap = referenceAge + hold + displayInterval + period / 2
        let earliestRequest = max(nowMs + originalLead, (lastCommitted?.requestedMs ?? -1) + 0.001)
        let initial = max(0.25, generationBudgetMs)
        let gpu =
            candidateGpu.estimate(at: nowMs, initial: initial)
            + originalGpuExecution.estimate(at: nowMs, initial: originalGpuBudgetMs)
            + generatedGpuExecution.estimate(at: nowMs, initial: 1.5)
        let throughput = gpu * 1_000 / period
        pipeline.estimatedGpuMsPerSecond = throughput
        if throughput > 800 {
            governor.recoverAtLowResolution()
            let since = gpuOverloadSinceMs ?? nowMs
            gpuOverloadSinceMs = since
            let atResolutionFloor = pipeline.resolutionPreference != .automatic || pipeline.workHeight <= 540
            if atResolutionFloor && nowMs - since >= 2 * period {
                if fixedPlayoutActive { resetTimeline() }
                pipeline.state = "source-only"
                pipeline.admissionReason = "gpu-throughput"
                return nil
            }
        } else {
            gpuOverloadSinceMs = nil
        }
        let previous = timeline.lastPlan
        let plan = timeline.schedule(
            sourceID: sourceID, timestamp: timestamp, mode: mode, arrivalMs: arrivalMs,
            directEarliestMs: arrivalMs + directAge, holdMs: hold,
            earliestRequestMs: earliestRequest, lastCommittedTargetMs: lastCommitted?.targetMs,
            latestTargetMs: arrivalMs + ageCap, display: displayClock, presentationAdvanceMs: advance)
        if plan.reanchored {
            governor.recoverAtLowResolution()
            if let correction = plan.phaseCorrection {
                // 单个帧对失配时，仍来得及排在新锚之前的原帧继续兑现。
                slots = slots.filter { _, slot in
                    slot.plan.originalRequestAtMs > nowMs
                        && slot.plan.originalRequestAtMs < plan.originalRequestAtMs
                        && slot.plan.originalAtMs < plan.originalAtMs
                }
                switch correction {
                case .ahead: pipeline.phaseAheadReanchorCount += 1
                case .behind: pipeline.phaseBehindReanchorCount += 1
                }
            } else {
                slots.removeAll(keepingCapacity: true)
                pipeline.playoutEpoch &+= 1
            }
        }
        fixedPlayoutActive = true
        candidatePreviousID = plan.reanchored ? nil : previous?.sourceID
        let originalAcquire = plan.originalRequestAtMs - originalLead
        let submitBy = min(plan.generatedRequestAtMs - postGpu, originalAcquire)
        let slot = Slot(
            plan: plan, originalAcquireAtMs: originalAcquire,
            generatedSubmitByMs: submitBy, generatedAcquireAtMs: submitBy - encodeLead)
        slots[sourceID] = slot
        originalPlan = plan

        let evidence = selectedCandidateCost(reusingPyramid: reusingPyramid)
        let compute = evidence.estimate(at: nowMs, initial: initial)
        let remaining = slot.generatedAcquireAtMs - nowMs
        pipeline.baselineAgeMs = baselineFrozenMs
        pipeline.additionalHoldMs = hold
        pipeline.clientAgeCapMs = ageCap
        pipeline.originalSlotMs = plan.originalAtMs
        pipeline.generatedSlotMs = candidatePreviousID == nil ? nil : plan.generatedAtMs
        pipeline.slotSourceID = sourceID
        pipeline.skippedSlotReason = nil
        pipeline.criticalPathMs = compute + encodeLead + postGpu + advance
        pipeline.candidateEstimateMs = compute
        pipeline.candidateMs = evidence.p95
        pipeline.candidateSampleAgeMs = evidence.count > 0 ? max(0, nowMs - evidence.lastAtMs) : nil
        pipeline.candidateEvidence =
            evidence.count == 0
            ? "none"
            : !evidence.isFresh(at: nowMs)
                ? "stale" : reusingPyramid ? "warm" : "cold"
        pipeline.requiredAgeMs = compute
        pipeline.admissionCapMs = remaining
        let ordered =
            previous.map {
                $0.originalAtMs < plan.generatedAtMs
                    && plan.generatedAtMs < plan.originalAtMs
            } ?? false
        generationPermitted =
            actualRefreshHz >= hz && candidatePreviousID != nil && ordered && throughput <= 800
            && compute < remaining
        pipeline.admissionReason =
            actualRefreshHz == 0
            ? "clock-unavailable"
            : candidatePreviousID == nil
                ? "anchor"
                : !ordered
                    ? "slot-order"
                    : throughput > 800
                        ? "gpu-throughput" : compute >= remaining ? "slot-deadline" : "eligible"
        pipeline.state =
            generationPermitted
            ? "active" : candidatePreviousID == nil ? "warming" : "budget-limited"
        if !generationPermitted, candidatePreviousID != nil { governor.observe(overBudget: true) }
        return plan
    }

    mutating func startCandidate(sourceID: UInt64, at now: Double? = nil) -> CandidateReceipt? {
        guard generationPermitted, originalPlan?.sourceID == sourceID, let slot = slots[sourceID],
            candidateStartedSourceID != sourceID,
            (now ?? nowMs) + pipeline.candidateEstimateMs < slot.generatedAcquireAtMs
        else { return nil }
        candidateStartedSourceID = sourceID
        return .init(
            budgetEpoch: generation, sourceID: sourceID, workHeight: pipeline.workHeight,
            maximumCostMs: slot.generatedSubmitByMs - (now ?? nowMs))
    }

    func acceptsCandidatePresentation(_ receipt: CandidateReceipt) -> Bool {
        canUsePlayout && receipt.budgetEpoch == generation
            && receipt.workHeight == pipeline.workHeight
            && originalPlan?.sourceID == receipt.sourceID && generationPermitted
    }

    func generatedDeadline(for plan: StreamingFrameInterpolationTimeline.Plan)
        -> StreamingFrameInterpolationDeadline
    {
        .init(sourceID: plan.sourceID, atMs: slots[plan.sourceID]?.generatedSubmitByMs ?? 0)
    }

    func generatedWaitMs(for sourceID: UInt64, nowMs: Double) -> Double {
        max(0, (slots[sourceID]?.generatedAcquireAtMs ?? nowMs) - nowMs)
    }

    func pairing(previousID: UInt64, targetMs: Double, requestedMs: Double)
        -> StreamingFrameInterpolationPairing
    {
        .init(
            previousID: previousID, submitted: lastOriginalSubmission,
            generatedTargetMs: targetMs, generatedRequestedMs: requestedMs)
    }

    func originalTiming(for sourceID: UInt64, nowMs: Double) -> Timing {
        let orderedRequest = (lastCommitted?.requestedMs ?? -1) + 0.001
        if let plan = slots[sourceID]?.plan {
            if plan.originalRequestAtMs > nowMs, plan.originalRequestAtMs >= orderedRequest,
                plan.originalAtMs > (lastCommitted?.targetMs ?? -1) {
                return .init(targetMs: plan.originalAtMs, requestedMs: plan.originalRequestAtMs)
            }
            // 已完成编码的队首仍可占用下一个可显示时隙，原来的 G 期限保持冻结。
            let period = 2_000 / Double(plan.mode.requiredDisplayRefreshHz)
            let request = max(nowMs + min(period, originalGpuBudgetMs), orderedRequest)
            let earliest = max(request + plan.presentationAdvanceMs, (lastCommitted?.targetMs ?? -1) + 0.001)
            let target = displayClock.slot(atOrAfter: earliest)
            return .init(targetMs: target, requestedMs: target - plan.presentationAdvanceMs)
        }
        let request = max(nowMs, orderedRequest)
        return .init(
            targetMs: clock.advanceMs > 0 ? request + clock.advanceMs : nil, requestedMs: request)
    }

    func originalWaitMs(for sourceID: UInt64?, nowMs: Double) -> Double {
        guard let sourceID, let slot = slots[sourceID] else { return 0 }
        return max(0, slot.originalAcquireAtMs - nowMs)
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
            timing.requestedMs > (lastCommitted?.requestedMs ?? -1)
        else { return nil }
        if kind == .original, let slot = slots[sourceID] {
            let expected = originalTiming(for: sourceID, nowMs: submittedMs)
            guard timing.requestedMs == expected.requestedMs, timing.targetMs == expected.targetMs
            else { return nil }
            if timing.requestedMs != slot.plan.originalRequestAtMs { pipeline.lateOriginalSubmitCount += 1 }
        }
        if kind == .generated {
            guard generationPermitted, canSubmitGenerated, originalPlan?.sourceID == sourceID,
                timing.requestedMs < (originalPlan?.originalRequestAtMs ?? 0),
                allowsGenerated(using: reservation)
            else { return nil }
            guard let previous = candidatePreviousID, let slot = slots[sourceID],
                submittedMs < slot.generatedSubmitByMs,
                timing.requestedMs == slot.plan.generatedRequestAtMs,
                timing.targetMs == slot.plan.generatedAtMs,
                pairing(previousID: previous, targetMs: slot.plan.generatedAtMs,
                    requestedMs: timing.requestedMs).rejection == nil
            else { return nil }
        }
        let ticket = Ticket(
            reservation: reservation, presentationEpoch: presentationEpoch, playoutEpoch: playoutEpoch,
            kind: kind, sourceID: sourceID,
            targetMs: timing.targetMs, requestedMs: timing.requestedMs, submittedMs: submittedMs,
            deliveredAtMs: deliveredAtMs, baselineEligible: baselineEligible,
            ageCapMs: pipeline.clientAgeCapMs)
        resource.ticket = ticket
        resource.gpuInFlight = true
        resources[reservation.identifier] = resource
        lastCommitted = timing
        if kind == .original {
            retireOriginal(sourceID)
            lastOriginalSubmission = .init(
                id: sourceID, targetMs: timing.targetMs ?? timing.requestedMs,
                requestedMs: timing.requestedMs)
        }
        return ticket
    }

    func allowsGenerated(using reservation: Reservation) -> Bool {
        if snapshot.drawableReservations < drawableCapacity { return true }
        guard let id = originalPlan?.sourceID, let slot = slots[id] else { return false }
        // 生成帧占满最后一个 drawable 时，B 必须仍能在下一源帧前获得提交机会。
        return resources.values.contains { resource in
            guard resource.reservation != reservation, resource.drawableHeld,
                let ticket = resource.ticket
            else { return false }
            return (ticket.targetMs ?? ticket.requestedMs + clock.advanceMs) <= slot.originalAcquireAtMs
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
