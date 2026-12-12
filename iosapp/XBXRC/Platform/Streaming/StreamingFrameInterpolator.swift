import CoreVideo
import Foundation

#if !targetEnvironment(simulator)
    @preconcurrency import Metal
#endif

/// 解耦源分辨率与中间帧工作分辨率：支持 720p / 1080p / 1440p（任意合法偶数尺寸）输入，
/// 中间帧按调度器确定的工作尺寸等比缩放，以源尺寸封顶。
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

    static func initialProcessingMs(workHeight: Int) -> Double {
        workHeight <= 540 ? 2.0 : workHeight <= 720 ? 3.5 : 5.5
    }

    static func requiredMilliseconds(
        workHeight: Int, candidateP95Ms: Double?, drawableAcquireP95Ms: Double?
    ) -> Double {
        let initial = initialProcessingMs(workHeight: workHeight)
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
            if requestedFormat != nil {
                requestedFormat = nil
                processingQueue.async { [self] in session = nil }
            }
        }

        func offer(
            _ frame: StreamingDecodedFrameRef, timestamp: UInt32, arrivalMs: Double,
            scope: StreamExecutionScope, previousPendingID: UInt64?, scheduler: inout StreamingPresentationScheduler,
            originalGpuBudgetMs: Double,
            maxDisplayRefreshHz: Int,
            pipelines: StreamingRenderPipelines,
            wake: @escaping @Sendable () -> Void
        ) {
            dispatchPrecondition(condition: .onQueue(renderQueue))
            let before = previous
            var observation: StreamingFrameInterpolationCadence.Observation
            if let decodedObservation = frame.timing.cadence {
                observation = decodedObservation
                observation.maxDisplayRefreshHz = maxDisplayRefreshHz
                // 解码回调的短乱序可以在入口修复。配对以实际交接的相邻 RTP 为准。
                if observation.sourceMode == nil, let locked = scheduler.lockedMode, let before,
                    arrivalMs - before.arrivalMs < 500 {
                    let delta = timestamp &- before.timestamp
                    let expected: UInt32 = locked.isHighFrameRate ? 1_500 : 3_000
                    if (expected * 4 / 5...expected * 6 / 5).contains(delta) {
                        observation.sourceMode = locked
                        observation.eligibleMode = locked
                        observation.reason = nil
                    }
                }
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
            telemetry.recordFrameInterpolation(.cadenceObserved(observation), scope: scope)
            if observation.reason == .clockDiscontinuity {
                scheduler.resetTimeline()
                lastCompletedPyramidSourceID = nil
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }
            let buffer: CVPixelBuffer
            switch frame.storage {
            case .pixelBuffer(let pixelBuffer): buffer = pixelBuffer
            }
            let srcW = CVPixelBufferGetWidth(buffer)
            let srcH = CVPixelBufferGetHeight(buffer)
            let work = StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: srcW, sourceHeight: srcH, preference: scheduler.workResolution)
            // 设置切换会重排已接纳的原帧，成本与纹理使用本次排程的尺寸。
            scheduler.updateWorkHeight(work.y)
            let initial = StreamingFrameInterpolationBudget.initialProcessingMs(workHeight: work.y)
            var plan: StreamingFrameInterpolationTimeline.Plan?
            if let mode = observation.sourceMode {
                if scheduler.needsAnchor, let before, before.frame.identifier == previousPendingID,
                    observation.eligibleMode != nil
                {
                    scheduler.schedule(
                        sourceID: before.frame.identifier, timestamp: before.timestamp,
                        mode: mode, arrivalMs: before.arrivalMs, generationBudgetMs: initial,
                        originalGpuBudgetMs: originalGpuBudgetMs)
                }
                plan = scheduler.schedule(
                    sourceID: frame.identifier, timestamp: timestamp, mode: mode,
                    arrivalMs: arrivalMs, generationBudgetMs: initial,
                    originalGpuBudgetMs: originalGpuBudgetMs,
                    reusingPyramid: before.map {
                        lastCompletedPyramidSourceID == $0.frame.identifier
                    } ?? false)
            } else {
                scheduler.beginSource()
            }
            func skip(_ reason: StreamingFrameInterpolationTrace.Reason) {
                let cause =
                    reason == .latencyBudget
                    ? scheduler.pipelineSnapshot.admissionReason : reason.rawValue
                scheduler.cancelGeneration(for: frame.identifier, reason: cause)
                telemetry.recordSlotLoss(
                    sourceID: frame.identifier,
                    targetMs: plan.flatMap { $0.reanchored ? nil : $0.generatedAtMs },
                    reason: cause, scope: scope)
                telemetry.recordFrameInterpolation(.skipped(reason), scope: scope)
            }
            guard CVPixelBufferGetIOSurface(buffer) != nil,
                StreamingFrameInterpolationPolicy.supportedPixelFormats.contains(
                    CVPixelBufferGetPixelFormatType(buffer))
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                skip(.sourceFormat)
                return
            }
            guard StreamingFrameInterpolationPolicy.accepts(width: srcW, height: srcH)
            else {
                previous = nil
                cadence = .init()
                telemetry.recordFrameInterpolation(.cadenceReset, scope: scope)
                skip(.sourceSize)
                return
            }
            let format = Format(
                sourceWidth: srcW, sourceHeight: srcH, workWidth: work.x, workHeight: work.y,
                pixelFormat: CVPixelBufferGetPixelFormatType(buffer))

            let current = Source(
                frame: frame, format: format, timestamp: timestamp, arrivalMs: arrivalMs)
            previous = current
            let historyChanged =
                before.map {
                    $0.format != format || $0.frame.timing.formatEpoch != frame.timing.formatEpoch
                        || $0.frame.rotationDegrees != frame.rotationDegrees
                        || $0.frame.colorConfiguration != frame.colorConfiguration
                } ?? true
            if historyChanged {
                lastCompletedPyramidSourceID = nil
                recordSourceChange(before: before, current: current, scope: scope)
                // 像素历史退役独立于 RTP 模式；专用队列上的帧身份缓存随之失效。
                processingQueue.async { [self] in session?.processor.invalidateHistory() }
            }
            if !scheduler.canUsePlayout || (observation.sourceMode != nil && plan == nil) {
                skip(.latencyBudget)
                return
            }
            if requestedFormat?.matchesWorkSize(format) != true {
                guard !working else {
                    skip(.processorBusy)
                    return
                }
                skip(.warmingUp)
                prepare(format, scope: scope, pipelines: pipelines, wake: wake)
                return
            }
            guard ready else {
                skip(working ? .warmingUp : .processorUnavailable)
                return
            }
            guard !historyChanged, let before else {
                skip(.historyChanged)
                return
            }
            guard let mode = observation.eligibleMode, let plan, !plan.reanchored,
                scheduler.hasPair(previousID: before.frame.identifier, sourceID: frame.identifier) else {
                skip(.cadence)
                return
            }
            guard !working else {
                skip(.processorBusy)
                return
            }
            telemetry.recordFrameInterpolation(.modeChanged(mode), scope: scope)
            guard scheduler.canStartGeneration else {
                skip(.latencyBudget)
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
                skip(.deadline)
                return
            }
            guard remaining > required else {
                skip(.budgetInsufficient)
                return
            }
            guard let receipt = scheduler.startCandidate(sourceID: frame.identifier, at: enqueuedAt)
            else {
                skip(.latencyBudget)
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

        var hasPendingCandidate: Bool { pending != nil }

        func expireCandidate(at now: Double) {
            if let pending, now >= pending.attempt.deadline.atMs { discardPending(.deadline) }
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
            telemetry.recordSlotLoss(sourceID: pending.attempt.deadline.sourceID,
                targetMs: pending.attempt.targetPresentAtMs, reason: reason.rawValue, scope: pending.attempt.scope)
            telemetry.recordFrameInterpolation(.discarded(reason), scope: pending.attempt.scope)
        }

        func takeGenerated(for frameID: UInt64?) -> Generated? {
            guard let pending else { return nil }
            guard pending.attempt.deadline.sourceID == frameID else { return nil }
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
            _ format: Format, scope: StreamExecutionScope, pipelines: StreamingRenderPipelines,
            wake: @escaping @Sendable () -> Void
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
                    defer { wake() }
                    working = false
                    guard self.revision == currentRevision else { return }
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
                    processingQueue.async { session.processor.invalidateHistory() }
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
                working = false
                guard self.revision == expectedRevision else { return }
                lastCompletedPyramidSourceID = timing != nil ? attempt.receipt.sourceID : nil
                let finishedAt = StreamingFrameFeedbackClock.nowMilliseconds
                let cost = StreamingPresentationScheduler.CandidateCost(
                    receipt: attempt.receipt, ms: finishedAt - attempt.enqueuedAtMs,
                    gpuMs: timing?.totalGPUMs ?? 0, atMs: finishedAt,
                    reusedPyramid: timing?.reusedPyramid ?? false, succeeded: timing != nil,
                    outputAvailable: output != nil,
                    deadlineMet: finishedAt < attempt.deadline.atMs,
                    failureReason: output == nil ? failure.rawValue : nil,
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
