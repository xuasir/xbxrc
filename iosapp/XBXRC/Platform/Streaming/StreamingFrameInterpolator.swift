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

struct StreamingFrameInterpolationOriginalSubmission: Equatable, Sendable {
    let id: UInt64
    let targetMs: Double
}

struct StreamingFrameInterpolationPairing: Equatable, Sendable {
    let previousID: UInt64
    let submitted: StreamingFrameInterpolationOriginalSubmission?
    let generatedTargetMs: Double

    var rejection: StreamingFrameInterpolationTrace.Reason? {
        guard let submitted, submitted.id == previousID else {
            return .previousOriginalIdentityMismatch
        }
        guard submitted.targetMs.isFinite, generatedTargetMs.isFinite,
            submitted.targetMs < generatedTargetMs
        else { return .previousOriginalTargetUnordered }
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
        min(advanceMs, mode.isHighFrameRate ? 100.0 / 12 : 100.0 / 6)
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
    }

    private var last: (id: UInt64, targetMs: Double, mode: StreamingFrameInterpolationMode)?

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
            ? min(20, interval / 2, max(0, presentationAdvanceMs)) : 0
        let half = interval / 2.0
        let processingLead = generationBudgetMs.flatMap { budget in
            budget.isFinite && budget >= 0
                ? budget + Self.generatedSubmitLeadMs(for: mode) + 1 : nil
        } ?? half
        // 实测处理/获取预算加1ms交付余量，原帧前瞻继续受1.5源间隔封顶。
        let earliest = arrivalMs + half + advance + processingLead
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
        let previousTarget = previousOriginal.flatMap { submission in
            submission.id == previousID && submission.targetMs.isFinite
                && submission.targetMs < target ? submission.targetMs : nil
        }
        // 重锚后的原帧间隔会变化；0.5插值对应两张实际排程原帧目标的中点。
        let generated = previousTarget.map { $0 + (target - $0) / 2 } ?? target - half
        last = (sourceID, target, mode)
        return .init(
            sourceID: sourceID, mode: mode, originalAtMs: target,
            generatedAtMs: generated, intervalMs: interval, reanchored: reanchored,
            presentationAdvanceMs: advance)
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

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
        // 候选历史与时间轴归 renderQueue，纯 Metal 处理器与金字塔状态归 processingQueue。
        private nonisolated(unsafe) var previous: Source?
        private nonisolated(unsafe) var cadence = StreamingFrameInterpolationCadence()
        private nonisolated(unsafe) var timeline = StreamingFrameInterpolationTimeline()
        private nonisolated(unsafe) var originalPlan: StreamingFrameInterpolationTimeline.Plan?
        private nonisolated(unsafe) var pending: Pending?
        private nonisolated(unsafe) var requestedFormat: Format?
        private nonisolated(unsafe) var ready = false
        private nonisolated(unsafe) var working = false
        private nonisolated(unsafe) var revision: UInt64 = 0
        private nonisolated(unsafe) var session: Session?
        private nonisolated(unsafe) var lastSourceTraceAtMs: Double = 0

        init(renderQueue: DispatchQueue, telemetry: StreamingDisplayTelemetry) {
            self.renderQueue = renderQueue
            self.telemetry = telemetry
        }

        func reset() {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            previous = nil
            cadence = .init()
            timeline = .init()
            originalPlan = nil
            lastSourceTraceAtMs = 0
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
            scope: StreamExecutionScope, displayAnchorMs: Double?,
            previousOriginal: StreamingFrameInterpolationOriginalSubmission?,
            maxDisplayRefreshHz: Int,
            pipelines: StreamingRenderPipelines,
            resolutionPreference: MobileFrameInterpolationResolution,
            wake: @escaping @Sendable () -> Void
        ) {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            originalPlan = nil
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
                timeline = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(.sourceFormat), scope: scope)
                return
            }
            let srcW = CVPixelBufferGetWidth(buffer)
            let srcH = CVPixelBufferGetHeight(buffer)
            guard StreamingFrameInterpolationPolicy.accepts(width: srcW, height: srcH),
                frame.width == srcW, frame.height == srcH
            else {
                previous = nil
                cadence = .init()
                timeline = .init()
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
            let mode = before.flatMap {
                cadence.observe(
                    previous: $0.timestamp, current: timestamp,
                    arrivalIntervalMs: arrivalMs - $0.arrivalMs,
                    maxDisplayRefreshHz: maxDisplayRefreshHz)
            }
            telemetry.recordFrameInterpolation(.cadenceObserved(cadence.observation), scope: scope)
            let historyChanged =
                before.map {
                    $0.format != format || $0.frame.rotationDegrees != frame.rotationDegrees
                        || $0.frame.colorConfiguration != frame.colorConfiguration
                } ?? true
            if historyChanged {
                timeline = .init()
                recordSourceChange(before: before, current: current, scope: scope)
                // 像素历史退役独立于 RTP 模式；专用队列上的帧身份缓存随之失效。
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }
            if cadence.observation.reason == .clockDiscontinuity {
                timeline = .init()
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
            let required = telemetry.frameInterpolationBudget(workHeight: format.workHeight)
            originalPlan = timeline.schedule(
                previousID: before.frame.identifier, sourceID: frame.identifier, mode: mode,
                ticks: timestamp &- before.timestamp, arrivalMs: arrivalMs,
                displayAnchorMs: displayAnchorMs,
                presentationAdvanceMs: telemetry.frameInterpolationPresentationAdvance(mode: mode),
                previousOriginal: previousOriginal, generationBudgetMs: required)
            guard let plan = originalPlan else { return }
            let pairing = StreamingFrameInterpolationPairing(
                previousID: before.frame.identifier, submitted: previousOriginal,
                generatedTargetMs: plan.generatedAtMs)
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
            let deadline = StreamingFrameInterpolationDeadline(
                sourceID: frame.identifier, targetPresentAtMs: plan.generatedAtMs, mode: mode,
                presentationAdvanceMs: plan.presentationAdvanceMs)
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
            let attempt = Attempt(
                scope: scope, mode: mode, deadline: deadline, arrivalMs: arrivalMs,
                enqueuedAtMs: enqueuedAt, targetPresentAtMs: plan.generatedAtMs,
                requestedPresentAtMs: plan.generatedAtMs - plan.presentationAdvanceMs)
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

        func activeMode() -> StreamingFrameInterpolationMode? {
            originalPlan?.mode
        }

        func originalTarget(for frameID: UInt64?) -> Double? {
            guard originalPlan?.sourceID == frameID else { return nil }
            return originalPlan?.originalAtMs
        }

        func originalPresentRequest(for frameID: UInt64?) -> Double? {
            guard let plan = originalPlan, plan.sourceID == frameID else { return nil }
            return plan.originalAtMs - plan.presentationAdvanceMs
        }

        func originalWaitMs(for frameID: UInt64?, nowMs: Double) -> Double {
            guard let plan = originalPlan, plan.sourceID == frameID else { return 0 }
            let lead = StreamingFrameInterpolationTimeline.originalSubmitLeadMs(
                for: plan.intervalMs)
            return max(0, plan.originalAtMs - lead - nowMs)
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
                    telemetry.recordFrameInterpolation(
                        .timing(.pyramidGPU, timing.pyramidMs), scope: attempt.scope)
                    telemetry.recordFrameInterpolation(
                        .timing(.opticalFlowGPU, timing.opticalFlowMs), scope: attempt.scope)
                    telemetry.recordFrameInterpolation(
                        .timing(.warpGPU, timing.warpMs), scope: attempt.scope)
                    telemetry.recordFrameInterpolation(
                        .timing(.totalGPU, timing.totalGPUMs), scope: attempt.scope)
                    telemetry.recordFrameInterpolation(
                        .pyramidReused(timing.reusedPyramid), scope: attempt.scope)
                    if timing.sceneCut || generated.output == nil {
                        finish(
                            attempt, output: nil, failure: .sceneCut,
                            expectedRevision: expectedRevision, wake: wake)
                    } else {
                        finish(
                            attempt, output: generated.output, failure: .processorError,
                            expectedRevision: expectedRevision, wake: wake)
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
            wake: @escaping @Sendable () -> Void
        ) {
            renderQueue.async { [self] in
                defer { wake() }
                guard self.revision == expectedRevision else { return }
                working = false
                telemetry.recordFrameInterpolation(
                    .timing(
                        .candidateTotal,
                        StreamingFrameFeedbackClock.nowMilliseconds - attempt.enqueuedAtMs),
                    scope: attempt.scope)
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
