import CoreVideo
import Foundation
@preconcurrency import Metal
import QuartzCore
@preconcurrency import WebRTC
import simd

#if !targetEnvironment(simulator)
    @preconcurrency import MetalFX
#endif

private struct StreamingWorkerVideoFrame: @unchecked Sendable {
    let frame: RTCVideoFrame
    let receivedAtMs: Double
    let epoch: UInt64
    let lease: StreamingVideoIngressLease?
}

private struct StreamingGeometryKey: Equatable {
    let source: SIMD2<Int>
    let output: SIMD2<Int>
    let rotation: Int
    let mode: StreamingVideoContentMode
}

/// GPU 完成票据只持有当前帧与本次编码使用的 SDK 资源。
private struct StreamingGpuFrameResources: @unchecked Sendable {
    let imported: ImportedFrameResources
    let effects: [AnyObject]
    #if !targetEnvironment(simulator)
        var generatedOutput: StreamingGeneratedTextureLease? = nil
    #endif
}

#if !targetEnvironment(simulator)
    struct StreamingSpatialScalerKey: Hashable, Sendable {
        let inputWidth: Int
        let inputHeight: Int
        let outputWidth: Int
        let outputHeight: Int
        let useFloat16: Bool
    }

    /// 60→120 紧预算下同时开启超分时的联合守卫：过载时仅降级中间帧超分，原帧超分与全部锐化/去色带保持。
    struct StreamingGeneratedSuperResolutionGuard: Sendable {
        private(set) var isDegraded = false
        private var overloadStreak = 0
        private var healthyStreak = 0

        mutating func reset() {
            isDegraded = false
            overloadStreak = 0
            healthyStreak = 0
        }

        @discardableResult
        mutating func observe(
            mode: StreamingFrameInterpolationMode?, superResolutionEnabled: Bool,
            overBudget: Bool, fastHeadroom: Bool
        ) -> Bool {
            guard mode == .fps60To120, superResolutionEnabled else {
                let changed = isDegraded
                reset()
                return changed
            }
            if overBudget {
                overloadStreak += 1
                healthyStreak = 0
                if !isDegraded, overloadStreak >= 2 {
                    isDegraded = true
                    return true
                }
            } else if fastHeadroom {
                overloadStreak = 0
                if isDegraded {
                    healthyStreak += 1
                    if healthyStreak >= 90 {
                        isDegraded = false
                        healthyStreak = 0
                        return true
                    }
                }
            } else {
                overloadStreak = 0
                healthyStreak = 0
            }
            return false
        }
    }
#endif

final class StreamingRenderWorker: Sendable {
    let renderFence = StreamingExecutionFence()
    private let cache: StreamingRenderResourceCache
    private let mailbox = StreamingLatestFrameMailbox()
    private let frameSlot = StreamingLatestIngressSlot<StreamingWorkerVideoFrame>()
    private let telemetry = StreamingDisplayTelemetry()
    private let diagnostics = StreamingDiagnosticsActor()
    private let eventSink:
        @Sendable (StreamingPresentationLifecycleEvent, StreamExecutionScope, UInt64) -> Void
    private let colorSink:
        @Sendable (StreamingVideoColorConfiguration, StreamExecutionScope) -> Void
    // 以下可变状态仅在 cache.queue 上访问，SDK 完成回调使用独立票据与短锁事实入口。
    private nonisolated(unsafe) var scope = StreamExecutionScope()
    private nonisolated(unsafe) var localRenderEpoch: UInt64 = 0
    private nonisolated(unsafe) var surface: PresentationSurfaceLease?
    private nonisolated(unsafe) var presentation = StreamingPresentationSession()
    private nonisolated(unsafe) var feedback: StreamingFrameFeedbackSession?
    private nonisolated(unsafe) var active = true
    private nonisolated(unsafe) var visibilityRevision: UInt64 = 0
    private nonisolated(unsafe) var stopped = false
    private nonisolated(unsafe) var pipelines: StreamingRenderPipelines?
    private nonisolated(unsafe) var textureCache: CVMetalTextureCache?
    private nonisolated(unsafe) var imported: ImportedFrameResources?
    private nonisolated(unsafe) var picture = MobilePicturePreferences()
    private nonisolated(unsafe) var effectRevision: UInt64 = 0
    private nonisolated(unsafe) var contentMode: StreamingVideoContentMode = .fit
    private nonisolated(unsafe) var resources = StreamingRenderResourceCounters()
    private nonisolated(unsafe) var renderScheduled = false
    private nonisolated(unsafe) var retry: DispatchSourceTimer?
    private nonisolated(unsafe) var pipelineReadyDelivered = false
    private nonisolated(unsafe) var firstAccepted = false
    private nonisolated(unsafe) var firstSubmitted = false
    private nonisolated(unsafe) var geometry:
        (key: StreamingGeometryKey, value: StreamingVertexUniforms)?
    private nonisolated(unsafe) var color:
        (
            key: StreamingVideoColorConfiguration, picture: MobilePicturePreferences,
            value: StreamingFragmentUniforms
        )?
    private nonisolated(unsafe) var finalPass = MTLRenderPassDescriptor()
    private nonisolated(unsafe) var effectsPass = MTLRenderPassDescriptor()
    #if targetEnvironment(simulator)
        private nonisolated(unsafe) var simulatorTextures:
            (size: SIMD4<Int>, textures: [MTLTexture])?
    #else
        private struct ScalerSlot {
            let key: StreamingSpatialScalerKey
            let revision: UInt64
            let scaler: any MTLFXSpatialScaler
            let input: MTLTexture
            let output: MTLTexture
            let useFloat16: Bool
        }
        private let interpolator: StreamingFrameInterpolator
        private nonisolated(unsafe) var inFlightGeneratedCount = 0
        private nonisolated(unsafe) var lastOriginalSubmission:
            StreamingFrameInterpolationOriginalSubmission?
        // 双槽超分缓存（最多 2 槽）：原帧与较低分辨率中间帧各自命中独立超分器，交替渲染零重建。
        private nonisolated(unsafe) var scalerSlots: [ScalerSlot] = []
        private nonisolated(unsafe) var generatedSuperResolutionGuard =
            StreamingGeneratedSuperResolutionGuard()
    #endif

    init(
        cache: StreamingRenderResourceCache,
        eventSink:
            @escaping @Sendable (StreamingPresentationLifecycleEvent, StreamExecutionScope, UInt64)
            -> Void,
        colorSink:
            @escaping @Sendable (StreamingVideoColorConfiguration, StreamExecutionScope) -> Void
    ) {
        self.cache = cache
        self.eventSink = eventSink
        self.colorSink = colorSink
        #if !targetEnvironment(simulator)
            interpolator = StreamingFrameInterpolator(
                renderQueue: cache.queue, telemetry: telemetry)
        #endif
    }

    func updateIdentity(
        context: StreamingPresentationTraceContext?, feedback: StreamingFrameFeedbackSession?,
        presentation: StreamingPresentationSession
    ) {
        let epoch = renderFence.advance()
        frameSlot.reset()
        cache.queue.async { [self] in
            let previousContext = scope.presentation
            let samePeer =
                previousContext != nil && previousContext?.peerEpoch == context?.peerEpoch
                && previousContext?.attemptID == context?.attemptID
                && previousContext?.generation == context?.generation
            let previous = presentation.snapshot
            scope.presentation = context
            localRenderEpoch = epoch
            scope.renderEpoch = presentation.reserveRenderEpoch()
            self.feedback = feedback
            self.presentation = presentation
            mailbox.clearCandidates(resetCounters: !samePeer)
            imported = nil
            resetFrameInterpolation()
            pipelineReadyDelivered = false
            firstAccepted = false
            firstSubmitted = false
            telemetry.reset(preservePeerCounters: samePeer)
            if let previous, previous.scope.presentation?.peerEpoch == context?.peerEpoch,
                previous.scope.presentation?.attemptID == context?.attemptID
            {
                telemetry.restorePeerCounters(previous.health)
            }
            bindObservation()
            deliverPipelineReady()
            requestRender()
        }
    }

    func configure(
        surface: PresentationSurfaceLease, picture: MobilePicturePreferences,
        mode: StreamingVideoContentMode, active: Bool
    ) {
        cache.queue.async { [self] in
            guard surface.isValid, !stopped else { return }
            self.surface = surface
            scope.surfaceRevision = surface.revision
            scope.configurationRevision &+= 1
            if self.picture != picture { effectRevision &+= 1 }
            self.picture = picture
            contentMode = mode
            self.active = active
            if !active {
                mailbox.clearCandidates()
                frameSlot.reset()
                imported = nil
                resetFrameInterpolation()
                pipelineReadyDelivered = false
                firstAccepted = false
                firstSubmitted = false
            }
            if pipelines == nil, let device = surface.layer.device {
                pipelines = cache.resources(on: device)
            }
            if textureCache == nil, let device = pipelines?.device {
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
            }
            resources.pipelineLoadCount = cache.counts.loaded
            resources.pipelineCreateCount = cache.counts.created
            bindObservation()
            deliverPipelineReady()
            requestRender()
        }
    }

    func setPresentationActive(_ active: Bool, revision: UInt64) {
        let epoch = active ? nil : renderFence.advance()
        cache.queue.async { [self] in
            self.active = active
            visibilityRevision = revision
            if !active {
                localRenderEpoch = epoch ?? localRenderEpoch
                scope.renderEpoch = presentation.reserveRenderEpoch()
                frameSlot.reset()
                mailbox.clearCandidates()
                imported = nil
                resetFrameInterpolation()
                pipelineReadyDelivered = false
                firstAccepted = false
                firstSubmitted = false
                telemetry.reset(preservePeerCounters: true)
                bindObservation()
            } else {
                presentation.setActive(true)
                deliverPipelineReady()
            }
        }
    }

    func replayPipelineReady() {
        cache.queue.async { [self] in
            pipelineReadyDelivered = false
            deliverPipelineReady()
        }
    }

    func quiesce() async {
        await withCheckedContinuation { continuation in
            cache.queue.async { [self] in
                active = false
                retry?.cancel()
                retry = nil
                resetFrameInterpolation()
                presentation.setActive(false)
                continuation.resume()
            }
        }
    }

    func shutdown() {
        renderFence.advance()
        frameSlot.reset()
        cache.queue.async { [self] in
            stopped = true
            active = false
            retry?.cancel()
            retry = nil
            mailbox.clearCandidates()
            imported = nil
            releaseDynamicResources()
            presentation.setActive(false)
            Task(priority: .utility) { await diagnostics.stop() }
        }
    }

    func trim() {
        cache.queue.async { [self] in
            resources.cacheTrimCount += 1
            imported = nil
            releaseDynamicResources()
            if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
            cache.trim()
            reportResources()
        }
    }

    func enqueue(_ frame: RTCVideoFrame?, lease: StreamingVideoIngressLease? = nil) {
        guard let frame, lease?.isValid ?? true else { return }
        let queued = StreamingWorkerVideoFrame(
            frame: frame,
            receivedAtMs: StreamingFrameFeedbackClock.nowMilliseconds, epoch: renderFence.current,
            lease: lease)
        if let ticket = frameSlot.submit(queued, scheduledAtMs: queued.receivedAtMs) {
            cache.queue.async { [self] in drain(ticket) }
        }
    }

    func setFrameSize(_ size: CGSize) {
        cache.queue.async { [self] in
            if size.width > 0, size.height > 0 { deliverPipelineReady() }
        }
    }

    private func drain(_ ticket: StreamingIngressDrainTicket) {
        if let next = frameSlot.drain(
            ticket,
            consume: { [self] delivery in
                accept(delivery.value, replaced: delivery.replacedCount)
            }
        ) {
            cache.queue.async { [self] in drain(next) }
        }
        requestRender()
    }

    private func accept(
        _ queued: StreamingWorkerVideoFrame, replaced: Int64
    ) {
        dispatchPrecondition(condition: .onQueue(cache.queue))
        guard queued.lease?.isValid ?? true, renderFence.accepts(queued.epoch),
            queued.epoch == localRenderEpoch,
            !stopped, let context = scope.presentation
        else { return }
        deliverPipelineReady()
        guard active else { return }
        let frame = queued.frame
        let storage: StreamingDecodedFrameStorage
        let fullRange: Bool
        if let cv = frame.buffer as? RTCCVPixelBuffer {
            let format = CVPixelBufferGetPixelFormatType(cv.pixelBuffer)
            guard
                [
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA,
                ].contains(format)
            else {
                drop(.unsupportedPixelFormat, context: context)
                return
            }
            storage = .pixelBuffer(cv.pixelBuffer)
            fullRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        } else {
            #if targetEnvironment(simulator)
                storage = .simulatorI420(.init(buffer: frame.buffer.toI420()))
                fullRange = false
            #else
                drop(.unsupportedBufferType, context: context)
                return
            #endif
        }
        let timestamp = UInt32(bitPattern: frame.timeStamp)
        let timing = feedback?.takeDecodedTiming(
            serverDataKey: timestamp,
            nowMilliseconds: StreamingFrameFeedbackClock.nowMilliseconds)
        let decoded = mailbox.makeFrame(
            storage: storage, width: Int(frame.width), height: Int(frame.height),
            rotationDegrees: Int(frame.rotation.rawValue), isFullRange: fullRange,
            traceContext: context,
            frameFeedback: timing.flatMap { timing in
                feedback.map { .init(session: $0, timing: timing) }
            })
        _ = mailbox.submit(decoded)
        if picture.frameInterpolation, !picture.compatibilityMode {
            #if targetEnvironment(simulator)
                telemetry.recordFrameInterpolation(.skipped(.unsupportedDevice), scope: scope)
            #else
                if !StreamingFrameInterpolator.isSupported {
                    telemetry.recordFrameInterpolation(.skipped(.unsupportedDevice), scope: scope)
                } else if let surface, surface.isDrawableReady,
                    surface.maximumFramesPerSecond >= 60,
                    let pipelines
                {
                    interpolator.offer(
                        decoded, timestamp: timestamp, arrivalMs: queued.receivedAtMs, scope: scope,
                        displayAnchorMs: telemetry.lastRealDrawablePresentation()?.atMs,
                        previousOriginal: lastOriginalSubmission,
                        maxDisplayRefreshHz: surface.maximumFramesPerSecond,
                        pipelines: pipelines,
                        resolutionPreference: picture.frameInterpolationResolution,
                        wake: { [weak self] in self?.requestRender() })
                } else {
                    telemetry.recordFrameInterpolation(.skipped(.displayUnavailable), scope: scope)
                }
            #endif
        }
        if replaced > 0 { _ = telemetry.recordDrop(reason: .ingressCoalesced, count: replaced) }
        _ = telemetry.recordMailboxOverwrite(totalOverwriteCount: mailbox.snapshotOverwriteCount())
        if IOSRuntimeTrace.shouldRecordPresentationFrame(
            counter: Int64(clamping: decoded.identifier), firstFrame: !firstAccepted)
        {
            presentation.record(
                .init(
                    event: "videoFrameAcceptedToMailbox", context: context,
                    frameID: decoded.identifier, atMs: queued.receivedAtMs))
        }
        if !firstAccepted {
            firstAccepted = true
            eventSink(.firstFrameAccepted(context), scope, visibilityRevision)
        }
        reportResources()
    }

    private func requestRender() {
        dispatchPrecondition(condition: .onQueue(cache.queue))
        guard !renderScheduled, active, !stopped, mailbox.hasPendingFrame(),
            !mailbox.snapshotDrawableBusy(), !waitingForInterpolation
        else { return }
        #if !targetEnvironment(simulator)
            if shouldWaitForOriginalWindow { return }
        #endif
        renderScheduled = true
        cache.queue.async { [self] in
            renderScheduled = false
            autoreleasepool { renderOneFrame() }
        }
    }

    private func renderOneFrame() {
        guard active, !stopped, let surface, surface.isDrawableReady, let pipelines,
            mailbox.hasPendingFrame(), !mailbox.snapshotDrawableBusy(), !waitingForInterpolation,
            renderFence.accepts(localRenderEpoch)
        else { return }
        let currentScope = scope
        let currentLocalEpoch = localRenderEpoch
        let currentVisibility = visibilityRevision
        let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
        telemetry.setDrawableAcquire(startedAt)
        presentation.publish(scope: currentScope, health: telemetry.currentSnapshot())
        #if !targetEnvironment(simulator)
            let generatedAttempt =
                frameInterpolationEnabled
                ? interpolator.readyAttempt(for: mailbox.pendingFrameIdentifier()) : nil
            let generatedAcquireStartedAt = generatedAttempt.map { _ in
                StreamingFrameFeedbackClock.nowMilliseconds
            }
        #endif
        // drawable 等待期间 SDK 持续覆盖入口；获得 drawable 后才选取最新帧。
        let drawable = surface.layer.nextDrawable()
        #if !targetEnvironment(simulator)
            if let generatedAttempt, let generatedAcquireStartedAt {
                let acquireMs =
                    StreamingFrameFeedbackClock.nowMilliseconds - generatedAcquireStartedAt
                telemetry.recordFrameInterpolation(
                    .timing(.drawableAcquire, acquireMs), scope: generatedAttempt.scope)
                if drawable == nil {
                    telemetry.recordFrameInterpolation(
                        .drawableUnavailable, scope: generatedAttempt.scope)
                }
            }
        #endif
        telemetry.setDrawableAcquire(nil)
        guard surface.isValid, renderFence.accepts(currentLocalEpoch), active else { return }
        if let delivery = frameSlot.takePending() {
            accept(delivery.value, replaced: delivery.replacedCount)
        }
        guard !waitingForInterpolation else {
            requestRender()
            return
        }
        guard let drawable else {
            if let context = scope.presentation { drop(.drawableUnavailable, context: context) }
            scheduleRetry()
            return
        }
        let acquireMs = StreamingFrameFeedbackClock.nowMilliseconds - startedAt
        #if !targetEnvironment(simulator)
            if frameInterpolationEnabled,
                let generated = interpolator.takeGenerated(for: mailbox.pendingFrameIdentifier()),
                renderGenerated(generated, to: drawable, on: surface, pipelines: pipelines)
            {
                return
            }
        #endif
        #if !targetEnvironment(simulator)
            if shouldWaitForOriginalWindow { return }
        #endif
        guard !waitingForInterpolation else {
            requestRender()
            return
        }
        guard let frame = mailbox.beginRender().frame, let context = frame.traceContext else {
            return
        }
        guard let imported = importFrame(frame),
            let commandBuffer = pipelines.commandQueue.makeCommandBuffer()
        else {
            finishSkipped(frame, .textureImportFailed, requeue: false)
            return
        }
        guard
            let encoding = encodeFrame(
                frame, imported: imported, target: drawable.texture, pipelines: pipelines,
                commandBuffer: commandBuffer, allowSuperResolution: true)
        else {
            finishSkipped(frame, .encoderUnavailable, requeue: false)
            return
        }
        guard surface.isValid, renderFence.accepts(currentLocalEpoch) else {
            finishSkipped(frame, .drawableUnavailable, requeue: false)
            return
        }
        let submittedAt = StreamingFrameFeedbackClock.nowMilliseconds
        #if !targetEnvironment(simulator)
            let originalTarget =
                frameInterpolationEnabled ? interpolator.originalTarget(for: frame.identifier) : nil
            let originalRequest =
                frameInterpolationEnabled
                ? interpolator.originalPresentRequest(for: frame.identifier) : nil
            lastOriginalSubmission = .init(
                id: frame.identifier, targetMs: originalTarget ?? submittedAt)
        #endif
        let health = telemetry.recordSubmit(
            identifier: frame.identifier, timestampMilliseconds: submittedAt,
            configuration: encoding.configuration)
        _ = telemetry.setDrawableBusy(true)
        presentation.publish(scope: currentScope, health: health)
        if IOSRuntimeTrace.shouldRecordPresentationFrame(
            counter: health.submitCount, firstFrame: !firstSubmitted)
        {
            presentation.record(
                .init(
                    event: "displaySubmit", context: context, frameID: frame.identifier,
                    atMs: submittedAt, count: health.submitCount, durationMs: acquireMs))
        }
        if !firstSubmitted {
            firstSubmitted = true
            eventSink(.firstFrameSubmitted(context), scope, visibilityRevision)
        }
        let ticket = encoding.resources
        let session = presentation
        let eventSink = eventSink
        let renderFence = renderFence
        commandBuffer.addCompletedHandler { [weak self, mailbox, telemetry, ticket] buffer in
            let completedAt = StreamingFrameFeedbackClock.nowMilliseconds
            let current =
                renderFence.accepts(currentLocalEpoch) && surface.isValid
                && session.snapshot?.active == true && session.snapshot?.scope == currentScope
            let succeeded = buffer.status == .completed
            _ = mailbox.finishRender(
                identifier: frame.identifier, requeueAsLatest: !succeeded && current)
            // 无论作用域是否已退役，当前票据都在 GPU completion 后释放。
            withExtendedLifetime(ticket) {
                if current, succeeded {
                    if let feedback = frame.frameFeedback {
                        feedback.session.recordRendered(
                            timing: feedback.timing, atMilliseconds: completedAt)
                    }
                    let result = telemetry.recordPresent(
                        identifier: frame.identifier, timestampMilliseconds: completedAt,
                        drawableBusy: mailbox.snapshotDrawableBusy())
                    session.publish(scope: currentScope, health: result.snapshot)
                    if IOSRuntimeTrace.shouldRecordPresentationFrame(
                        counter: result.snapshot.presentCount, firstFrame: result.isFirstPresent)
                    {
                        session.record(
                            .init(
                                event: "displayPresent", context: context,
                                frameID: frame.identifier,
                                atMs: completedAt, count: result.snapshot.presentCount,
                                timestampSource: "commandBufferCompletion"))
                    }
                    #if targetEnvironment(simulator)
                        if result.isFirstPresent {
                            eventSink(
                                .firstFramePresented(context), currentScope, currentVisibility)
                        }
                    #endif
                } else if current {
                    telemetry.cancelSubmit(identifier: frame.identifier)
                    _ = telemetry.recordDrop(reason: .drawableUnavailable)
                }
            }
            let completedFrameID = frame.identifier
            self?.cache.queue.async { [weak self] in
                if succeeded, self?.imported?.frameID == completedFrameID { self?.imported = nil }
                #if !targetEnvironment(simulator)
                    if !succeeded, self?.lastOriginalSubmission?.id == completedFrameID {
                        self?.lastOriginalSubmission = nil
                    }
                #endif
                self?.reportResources()
                self?.requestRender()
            }
        }
        #if !targetEnvironment(simulator)
            drawable.addPresentedHandler { [telemetry] drawable in
                let presentedAt = drawable.presentedTime * 1_000
                guard presentedAt > 0, renderFence.accepts(currentLocalEpoch), surface.isValid,
                    session.snapshot?.scope == currentScope, session.snapshot?.active == true
                else { return }
                let snapshot = telemetry.recordDrawablePresent(
                    submittedAt: submittedAt, presentedAt: presentedAt, frameID: frame.identifier,
                    targetAtMs: originalTarget, requestedAtMs: originalRequest)
                session.publish(scope: currentScope, health: snapshot)
                if snapshot.drawablePresentCount == 1 {
                    eventSink(.firstFramePresented(context), currentScope, currentVisibility)
                }
            }
        #endif
        #if targetEnvironment(simulator)
            commandBuffer.present(drawable)
        #else
            if let originalRequest {
                commandBuffer.present(drawable, atTime: originalRequest / 1_000)
            } else {
                commandBuffer.present(drawable)
            }
        #endif
        commandBuffer.commit()
        reportResources()
    }

    private var waitingForInterpolation: Bool {
        #if targetEnvironment(simulator)
            false
        #else
            // 只在候选正在计算且未过 deadline 时短暂等待；已在 GPU 上渲染的中间帧不阻塞后续原帧编码。
            frameInterpolationEnabled
                && interpolator.isWaiting(for: mailbox.pendingFrameIdentifier())
        #endif
    }

    private func resetFrameInterpolation() {
        #if !targetEnvironment(simulator)
            interpolator.reset()
            lastOriginalSubmission = nil
            generatedSuperResolutionGuard.reset()
        #endif
    }

    #if !targetEnvironment(simulator)
        /// 单次 timer 只等待当前源帧的提交窗口，latest-only 入口仍可抢占。
        private var shouldWaitForOriginalWindow: Bool {
            guard frameInterpolationEnabled,
                interpolator.readyAttempt(for: mailbox.pendingFrameIdentifier()) == nil
            else { return false }
            let wait = interpolator.originalWaitMs(
                for: mailbox.pendingFrameIdentifier(),
                nowMs: StreamingFrameFeedbackClock.nowMilliseconds)
            guard wait > 0 else { return false }
            if retry == nil {
                let timer = DispatchSource.makeTimerSource(queue: cache.queue)
                timer.setEventHandler { [weak self] in self?.requestRender() }
                retry = timer
                timer.resume()
            }
            retry?.schedule(deadline: .now() + .nanoseconds(Int(max(1, wait) * 1_000_000)))
            return true
        }

        private var frameInterpolationEnabled: Bool {
            picture.frameInterpolation && !picture.compatibilityMode
                && StreamingFrameInterpolator.isSupported
        }

        private func renderGenerated(
            _ generated: StreamingFrameInterpolator.Generated, to drawable: any CAMetalDrawable,
            on surface: PresentationSurfaceLease, pipelines: StreamingRenderPipelines
        ) -> Bool {
            let currentScope = scope
            let currentEpoch = localRenderEpoch
            let attempt = generated.attempt
            func discard(_ reason: StreamingFrameInterpolationTrace.Reason) -> Bool {
                telemetry.recordFrameInterpolation(.discarded(reason), scope: attempt.scope)
                return false
            }
            guard inFlightGeneratedCount == 0 else {
                return discard(.renderBusy)
            }
            let pairing = StreamingFrameInterpolationPairing(
                previousID: generated.previousID, submitted: lastOriginalSubmission,
                generatedTargetMs: attempt.targetPresentAtMs)
            telemetry.recordFrameInterpolation(.pairingChecked(pairing), scope: attempt.scope)
            if let rejection = pairing.rejection { return discard(rejection) }
            let imported = ImportedFrameResources(
                frameID: generated.followingFrame.identifier,
                renderEpoch: currentScope.renderEpoch,
                storage: generated.followingFrame.storage, textureRefs: [],
                primary: generated.output.texture,
                secondary: nil, tertiary: nil, pipeline: pipelines.bgra)
            let allowGeneratedSR = !generatedSuperResolutionGuard.isDegraded
            guard
                let commandBuffer = pipelines.commandQueue.makeCommandBuffer(),
                let encoding = encodeFrame(
                    generated.followingFrame, imported: imported, target: drawable.texture,
                    pipelines: pipelines, commandBuffer: commandBuffer,
                    allowSuperResolution: allowGeneratedSR,
                    maxSuperResolutionHeight: attempt.mode.isHighFrameRate ? 1_080 : nil),
                surface.isValid, renderFence.accepts(currentEpoch)
            else { return discard(.renderUnavailable) }
            // 编码期间到达的原帧及时接管同一个 drawable。
            if let delivery = frameSlot.takePending() {
                accept(delivery.value, replaced: delivery.replacedCount)
                return discard(
                    delivery.value.receivedAtMs < attempt.deadline.atMs ? .newerOriginal : .deadline
                )
            }
            let submittedAt = StreamingFrameFeedbackClock.nowMilliseconds
            guard attempt.deadline.sourceID == mailbox.pendingFrameIdentifier()
            else { return discard(.newerOriginal) }
            guard submittedAt < attempt.deadline.atMs else {
                if generatedSuperResolutionGuard.observe(
                    mode: attempt.mode, superResolutionEnabled: picture.superResolution,
                    overBudget: true, fastHeadroom: false)
                {
                    telemetry.recordFrameInterpolation(
                        .generatedSuperResolutionDegraded(generatedSuperResolutionGuard.isDegraded),
                        scope: attempt.scope)
                }
                return discard(.deadline)
            }

            inFlightGeneratedCount += 1
            var ticket = encoding.resources
            ticket.generatedOutput = generated.output
            let renderFence = renderFence
            let session = presentation
            let attemptMode = attempt.mode
            let srEnabled = picture.superResolution
            commandBuffer.addCompletedHandler { [weak self, telemetry, ticket] buffer in
                let succeeded = buffer.status == .completed
                let gpuMs =
                    buffer.gpuEndTime > buffer.gpuStartTime
                    ? (buffer.gpuEndTime - buffer.gpuStartTime) * 1_000 : 0
                if !succeeded, surface.isValid, renderFence.accepts(currentEpoch) {
                    telemetry.recordFrameInterpolation(.gpuFailure, scope: attempt.scope)
                }
                withExtendedLifetime(ticket) {
                    self?.cache.queue.async { [weak self] in
                        guard let self else { return }
                        self.inFlightGeneratedCount = max(0, self.inFlightGeneratedCount - 1)
                        if self.generatedSuperResolutionGuard.observe(
                            mode: attemptMode, superResolutionEnabled: srEnabled,
                            overBudget: gpuMs > 4.2, fastHeadroom: succeeded && gpuMs < 2.2)
                        {
                            self.telemetry.recordFrameInterpolation(
                                .generatedSuperResolutionDegraded(
                                    self.generatedSuperResolutionGuard.isDegraded),
                                scope: attempt.scope)
                        }
                        self.reportResources()
                        self.requestRender()
                    }
                }
            }
            drawable.addPresentedHandler { [telemetry] drawable in
                guard surface.isValid, renderFence.accepts(currentEpoch),
                    session.snapshot?.scope == currentScope, session.snapshot?.active == true
                else { return }
                let presentedAt = drawable.presentedTime * 1_000
                if presentedAt.isFinite, presentedAt > 0, presentedAt >= submittedAt {
                    telemetry.recordFrameInterpolation(
                        .presented(
                            .init(
                                sourceFrameID: attempt.deadline.sourceID,
                                targetAtMs: attempt.targetPresentAtMs,
                                submittedAtMs: submittedAt, presentedAtMs: presentedAt,
                                requestedAtMs: attempt.requestedPresentAtMs)),
                        scope: attempt.scope)
                } else {
                    telemetry.recordFrameInterpolation(
                        .missingPresentationTime, scope: attempt.scope)
                }
                session.publish(scope: currentScope, health: telemetry.currentSnapshot())
            }
            telemetry.recordFrameInterpolation(.submitted, scope: attempt.scope)
            commandBuffer.present(drawable, atTime: attempt.requestedPresentAtMs / 1_000)
            commandBuffer.commit()
            reportResources()
            // 中间帧提交后立刻允许后续原帧按时间轴编码流水提交，避免把 3 缓冲用成 1 缓冲。
            requestRender()
            return true
        }
    #endif

    private func encodeFrame(
        _ frame: StreamingDecodedFrameRef, imported: ImportedFrameResources, target: any MTLTexture,
        pipelines: StreamingRenderPipelines, commandBuffer: any MTLCommandBuffer,
        allowSuperResolution: Bool = true, maxSuperResolutionHeight: Int? = nil
    ) -> (resources: StreamingGpuFrameResources, configuration: StreamingDisplayConfiguration)? {
        let uniforms = makeUniforms(frame: frame, output: target)
        let effect: (texture: MTLTexture?, retained: [AnyObject]) =
            allowSuperResolution
            ? encodeSuperResolution(
                frame: frame, imported: imported, uniforms: uniforms.fragment,
                commandBuffer: commandBuffer, maxOutputHeight: maxSuperResolutionHeight)
            : (nil, [])
        finalPass.colorAttachments[0].texture = target
        finalPass.colorAttachments[0].loadAction = .clear
        finalPass.colorAttachments[0].storeAction = .store
        finalPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: finalPass)
        finalPass.colorAttachments[0].texture = nil
        guard let encoder else { return nil }
        var vertex = uniforms.vertex
        var fragment = uniforms.fragment
        if effect.texture != nil {
            fragment = .init(
                colorMatrix: matrix_identity_float3x3, colorOffset: .zero,
                pictureFlags: uniforms.fragment.pictureFlags
                    & StreamingFragmentUniforms.ditherOutput)
        }
        encoder.setRenderPipelineState(effect.texture == nil ? imported.pipeline : pipelines.bgra)
        encoder.setVertexBytes(
            &vertex, length: MemoryLayout<StreamingVertexUniforms>.stride, index: 0)
        encoder.setFragmentBytes(
            &fragment, length: MemoryLayout<StreamingFragmentUniforms>.stride, index: 0)
        encoder.setFragmentTexture(effect.texture ?? imported.primary, index: 0)
        if effect.texture == nil {
            encoder.setFragmentTexture(imported.secondary, index: 1)
            encoder.setFragmentTexture(imported.tertiary, index: 2)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return (
            .init(imported: imported, effects: effect.retained),
            .init(
                sourceWidth: frame.width, sourceHeight: frame.height,
                outputWidth: Int(Float(target.width) * abs(vertex.scale.x)),
                outputHeight: Int(Float(target.height) * abs(vertex.scale.y)),
                superResolutionActive: effect.texture != nil, sharpness: picture.sharpness,
                debandingActive: uniforms.fragment.pictureFlags
                    & StreamingFragmentUniforms.smoothBanding
                    != 0,
                enhancementOutputWidth: effect.texture?.width,
                enhancementOutputHeight: effect.texture?.height)
        )
    }

    private func bindObservation() {
        let boundScope = scope
        telemetry.setPresentationScope(
            epoch: boundScope.renderEpoch,
            surfaceRevision: boundScope.surfaceRevision, active: active,
            surfaceReady: surface?.isDrawableReady == true)
        let boundSession = presentation
        presentation.bind(
            scope: boundScope, active: active, surfaceReady: surface?.isDrawableReady == true
        ) { [weak self] expected, actionID in
            await self?.resetPresentation(
                expected: expected, actionID: actionID, session: boundSession) ?? .superseded
        }
        presentation.publish(scope: boundScope, health: telemetry.currentSnapshot())
        let presentation = presentation
        let eventSink = eventSink
        let visibility = visibilityRevision
        Task(priority: .utility) { [diagnostics, telemetry] in
            await diagnostics.start(
                telemetry: telemetry, session: presentation, scope: boundScope,
                eventSink: { eventSink($0, boundScope, visibility) })
        }
    }

    private func resetPresentation(
        expected: StreamExecutionScope, actionID: UInt64,
        session: StreamingPresentationSession
    ) async -> StreamingPresentationResetOutcome {
        guard session.snapshot?.scope == expected else { return .superseded }
        let epoch = renderFence.advance()
        frameSlot.reset()
        return await withCheckedContinuation { continuation in
            cache.queue.async { [self] in
                guard !stopped, active, scope == expected, presentation === session,
                    session.acceptsReset(actionID),
                    let surface, surface.isValid
                else {
                    if !stopped, renderFence.accepts(epoch) {
                        localRenderEpoch = epoch
                        scope.renderEpoch = presentation.reserveRenderEpoch()
                        mailbox.clearCandidates()
                        imported = nil
                        resetFrameInterpolation()
                        bindObservation()
                    }
                    continuation.resume(returning: .superseded)
                    return
                }
                localRenderEpoch = epoch
                scope.renderEpoch = presentation.reserveRenderEpoch()
                mailbox.clearCandidates()
                imported = nil
                releaseDynamicResources()
                if let device = pipelines?.device {
                    textureCache = nil
                    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
                }
                resources.cacheResetCount += 1
                telemetry.reset(preservePeerCounters: true)
                firstAccepted = false
                firstSubmitted = false
                bindObservation()
                IOSRuntimeTrace.state(
                    domain: "ios-streaming", event: "presentationResetAcknowledged",
                    payload: [
                        "actionId": .integer(Int64(clamping: actionID)),
                        "renderEpoch": .integer(Int64(clamping: epoch)),
                    ],
                    dimension: .recovery, importance: .key,
                    operationID: scope.presentation?.attemptID)
                continuation.resume(
                    returning: textureCache != nil && pipelines != nil ? .acknowledged : .failed)
            }
        }
    }

    private func deliverPipelineReady() {
        guard active, pipelines != nil, !pipelineReadyDelivered, let context = scope.presentation
        else { return }
        pipelineReadyDelivered = true
        eventSink(.displayPipelineReady(context), scope, visibilityRevision)
        IOSRuntimeTrace.state(
            domain: "ios-streaming", event: "displayPipelineReady",
            payload: streamingPresentationTracePayload(
                ["renderer": .string("metalRenderQueue")], context: context),
            dimension: .presentation, importance: .essential, operationID: context.attemptID)
    }

    private func scheduleRetry() {
        guard active, !stopped else { return }
        if retry == nil {
            let timer = DispatchSource.makeTimerSource(queue: cache.queue)
            timer.setEventHandler { [weak self] in self?.requestRender() }
            retry = timer
            timer.resume()
        }
        let delay = telemetry.currentSnapshot().frameIntervalMilliseconds ?? 16.7
        retry?.schedule(
            deadline: .now() + .nanoseconds(Int(max(8, min(33, delay)) * 1_000_000)),
            leeway: .milliseconds(1))
    }

    private func finishSkipped(
        _ frame: StreamingDecodedFrameRef, _ reason: StreamingVideoFrameDropReason, requeue: Bool
    ) {
        _ = mailbox.finishRender(identifier: frame.identifier, requeueAsLatest: requeue)
        if !requeue, imported?.frameID == frame.identifier { imported = nil }
        if let context = frame.traceContext { drop(reason, context: context) }
        if requeue { scheduleRetry() } else { requestRender() }
    }

    private func drop(
        _ reason: StreamingVideoFrameDropReason, context: StreamingPresentationTraceContext
    ) {
        let snapshot = telemetry.recordDrop(reason: reason)
        presentation.publish(scope: scope, health: snapshot)
        presentation.record(
            .init(
                event: "displayPresentSkipped", context: context, frameID: 0,
                atMs: StreamingFrameFeedbackClock.nowMilliseconds, reason: reason.rawValue))
    }

    private func reportResources() {
        resources.applicationHeldFrameCount = Int64(
            mailbox.retainedFrameCount(including: imported?.frameID))
        resources.activeGpuTextureBytes =
            mailbox.snapshotDrawableBusy() ? (imported?.textureBytes ?? 0) : 0
        telemetry.setResources(resources)
    }

    private func releaseDynamicResources() {
        geometry = nil
        color = nil
        resetFrameInterpolation()
        #if targetEnvironment(simulator)
            simulatorTextures = nil
        #else
            scalerSlots.removeAll(keepingCapacity: false)
        #endif
    }

    private func importFrame(
        _ frame: StreamingDecodedFrameRef, storageOverride: StreamingDecodedFrameStorage? = nil
    ) -> ImportedFrameResources? {
        if storageOverride == nil, let imported, imported.frameID == frame.identifier,
            imported.renderEpoch == scope.renderEpoch
        {
            resources.sameFrameTextureReuseCount += 1
            return imported
        }
        guard let pipelines else { return nil }
        var refs: [CVMetalTexture] = []
        let textures: [MTLTexture]
        let pipeline: MTLRenderPipelineState
        let storage = storageOverride ?? frame.storage
        switch storage {
        case .pixelBuffer(let buffer):
            let bgra = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA
            let formats: [MTLPixelFormat] = bgra ? [.bgra8Unorm] : [.r8Unorm, .rg8Unorm]
            var importedTextures: [MTLTexture] = []
            for (plane, format) in formats.enumerated() {
                guard let textureCache else { return nil }
                let planar = CVPixelBufferIsPlanar(buffer)
                let width =
                    planar
                    ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
                let height =
                    planar
                    ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
                var ref: CVMetalTexture?
                let status = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault, textureCache,
                    buffer, nil, format, width, height, plane, &ref)
                guard status == kCVReturnSuccess, let ref,
                    let texture = CVMetalTextureGetTexture(ref)
                else { return nil }
                refs.append(ref)
                importedTextures.append(texture)
                resources.textureImportCount += 1
            }
            textures = importedTextures
            pipeline = bgra ? pipelines.bgra : pipelines.nv12
        #if targetEnvironment(simulator)
            case .simulatorI420(let value):
                let buffer = value.buffer
                let size = SIMD4<Int>(
                    Int(buffer.width), Int(buffer.height), Int(buffer.chromaWidth),
                    Int(buffer.chromaHeight))
                if simulatorTextures?.size != size {
                    var created: [MTLTexture] = []
                    for index in 0..<3 {
                        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .r8Unorm,
                            width: index == 0 ? size.x : size.z,
                            height: index == 0 ? size.y : size.w, mipmapped: false)
                        descriptor.usage = .shaderRead
                        descriptor.storageMode = .shared
                        guard let texture = pipelines.device.makeTexture(descriptor: descriptor)
                        else { return nil }
                        created.append(texture)
                    }
                    simulatorTextures = (size, created)
                    resources.intermediateTextureCreateCount += 3
                }
                guard let group = simulatorTextures else { return nil }
                let planes = [
                    (buffer.dataY, Int(buffer.strideY), size.x, size.y),
                    (buffer.dataU, Int(buffer.strideU), size.z, size.w),
                    (buffer.dataV, Int(buffer.strideV), size.z, size.w),
                ]
                for (index, plane) in planes.enumerated() {
                    guard plane.1 >= plane.2 else { return nil }
                    group.textures[index].replace(
                        region: MTLRegionMake2D(0, 0, plane.2, plane.3),
                        mipmapLevel: 0, withBytes: UnsafeRawPointer(plane.0), bytesPerRow: plane.1)
                }
                textures = group.textures
                pipeline = pipelines.i420
        #endif
        }
        let result = ImportedFrameResources(
            frameID: frame.identifier, renderEpoch: scope.renderEpoch,
            storage: storage, textureRefs: refs, primary: textures[0],
            secondary: textures.count > 1 ? textures[1] : nil,
            tertiary: textures.count > 2 ? textures[2] : nil, pipeline: pipeline)
        if storageOverride == nil { imported = result }
        return result
    }

    private func makeUniforms(frame: StreamingDecodedFrameRef, output: MTLTexture)
        -> (vertex: StreamingVertexUniforms, fragment: StreamingFragmentUniforms)
    {
        let key = StreamingGeometryKey(
            source: .init(frame.width, frame.height), output: .init(output.width, output.height),
            rotation: frame.rotationDegrees, mode: contentMode)
        if geometry?.key != key {
            geometry = (
                key,
                .init(
                    scale: normalizedRenderScale(
                        for: frame, drawableWidth: Double(output.width),
                        drawableHeight: Double(output.height)),
                    texCoordTransform: textureCoordinateTransform(
                        rotationDegrees: frame.rotationDegrees))
            )
            resources.uniformBuildCount += 1
        }
        if color?.key != frame.colorConfiguration || color?.picture != picture {
            let conversion = frame.colorConfiguration.conversion
            var value = StreamingFragmentUniforms(
                colorMatrix: conversion.matrix, colorOffset: conversion.offset)
            if !picture.compatibilityMode {
                value.effects = .init(
                    Float(picture.saturation / 100), Float(picture.contrast / 100),
                    Float(picture.brightness / 100),
                    picture.sharpness == 0 ? 0 : picture.sharpness == 1 ? 0.25 : 0.65)
                if picture.debanding {
                    value.pictureFlags =
                        StreamingFragmentUniforms.smoothBanding
                        | StreamingFragmentUniforms.ditherOutput
                }
            }
            if color?.key != frame.colorConfiguration { colorSink(frame.colorConfiguration, scope) }
            color = (frame.colorConfiguration, picture, value)
            resources.uniformBuildCount += 1
        }
        return (geometry!.value, color!.value)
    }

    private func encodeSuperResolution(
        frame: StreamingDecodedFrameRef, imported: ImportedFrameResources,
        uniforms: StreamingFragmentUniforms, commandBuffer: MTLCommandBuffer,
        maxOutputHeight: Int? = nil
    )
        -> (texture: MTLTexture?, retained: [AnyObject])
    {
        #if targetEnvironment(simulator)
            return (nil, [])
        #else
            guard picture.superResolution, !picture.compatibilityMode,
                let pipelines,
                MTLFXSpatialScalerDescriptor.supportsDevice(pipelines.device), let surface
            else { return (nil, []) }
            let inputWidth = imported.primary.width
            let inputHeight = imported.primary.height
            guard inputWidth > 0, inputHeight > 0 else { return (nil, []) }
            let rotated = frame.rotationDegrees == 90 || frame.rotationDegrees == 270
            let extent = normalizedRenderScale(
                for: frame, drawableWidth: surface.pixelSize.width,
                drawableHeight: surface.pixelSize.height)
            let targetWidth = surface.pixelSize.width * Double(abs(extent.x))
            let targetHeight = surface.pixelSize.height * Double(abs(extent.y))
            let rawScale = max(
                targetWidth / Double(rotated ? inputHeight : inputWidth),
                targetHeight / Double(rotated ? inputWidth : inputHeight))
            var scale = min(2.0, rawScale)
            if let maxOutputHeight, Double(inputHeight) * scale > Double(maxOutputHeight) {
                scale = Double(maxOutputHeight) / Double(inputHeight)
            }
            guard scale > 1.01 else { return (nil, []) }
            let outputWidth = max(inputWidth, (Int((Double(inputWidth) * scale).rounded()) / 2) * 2)
            let outputHeight = max(
                inputHeight, (Int((Double(inputHeight) * scale).rounded()) / 2) * 2)
            let isBgraInput = imported.secondary == nil && imported.tertiary == nil
            let floatPipeline = isBgraInput ? pipelines.bgraFloat : pipelines.nv12Float
            // 开启去色带且设备支持 rgba16Float 时，用 16-bit 浮点中间缓冲消除超分前 8-bit 量化色带。
            let wantFloat16 = picture.debanding && floatPipeline != nil
            let key = StreamingSpatialScalerKey(
                inputWidth: inputWidth, inputHeight: inputHeight,
                outputWidth: outputWidth, outputHeight: outputHeight, useFloat16: wantFloat16)

            if scalerSlots.contains(where: { $0.revision != effectRevision }) {
                scalerSlots.removeAll(keepingCapacity: true)
            }
            let group: ScalerSlot
            if let existingIndex = scalerSlots.firstIndex(where: { $0.key == key }) {
                group = scalerSlots[existingIndex]
                if existingIndex != scalerSlots.count - 1 {
                    scalerSlots.remove(at: existingIndex)
                    scalerSlots.append(group)
                }
            } else {
                guard let created = makeScalerSlot(key: key, device: pipelines.device) else {
                    return (nil, [])
                }
                if scalerSlots.count >= 2 { scalerSlots.removeFirst() }
                scalerSlots.append(created)
                resources.intermediateTextureCreateCount += 2
                group = created
            }

            effectsPass.colorAttachments[0].texture = group.input
            effectsPass.colorAttachments[0].loadAction = .dontCare
            effectsPass.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: effectsPass)
            else {
                effectsPass.colorAttachments[0].texture = nil
                return (nil, [])
            }
            effectsPass.colorAttachments[0].texture = nil
            var vertex = StreamingVertexUniforms(
                scale: .init(1, 1), texCoordTransform: matrix_identity_float3x3)
            var fragment = uniforms
            fragment.pictureFlags &= ~StreamingFragmentUniforms.ditherOutput
            let effectsPipeline =
                group.useFloat16 ? (floatPipeline ?? imported.pipeline) : imported.pipeline
            encoder.setRenderPipelineState(effectsPipeline)
            encoder.setVertexBytes(
                &vertex, length: MemoryLayout<StreamingVertexUniforms>.stride, index: 0)
            encoder.setFragmentBytes(
                &fragment, length: MemoryLayout<StreamingFragmentUniforms>.stride, index: 0)
            encoder.setFragmentTexture(imported.primary, index: 0)
            encoder.setFragmentTexture(imported.secondary, index: 1)
            encoder.setFragmentTexture(imported.tertiary, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            group.scaler.colorTexture = group.input
            group.scaler.outputTexture = group.output
            group.scaler.inputContentWidth = inputWidth
            group.scaler.inputContentHeight = inputHeight
            group.scaler.encode(commandBuffer: commandBuffer)
            return (
                group.output,
                [group.scaler as AnyObject, group.input as AnyObject, group.output as AnyObject]
            )
        #endif
    }

    #if !targetEnvironment(simulator)
        private func makeScalerSlot(
            key: StreamingSpatialScalerKey, device: any MTLDevice
        ) -> ScalerSlot? {
            func build(useFloat16: Bool) -> ScalerSlot? {
                let pixelFormat: MTLPixelFormat = useFloat16 ? .rgba16Float : .bgra8Unorm
                let descriptor = MTLFXSpatialScalerDescriptor()
                descriptor.inputWidth = key.inputWidth
                descriptor.inputHeight = key.inputHeight
                descriptor.outputWidth = key.outputWidth
                descriptor.outputHeight = key.outputHeight
                descriptor.colorTextureFormat = pixelFormat
                descriptor.outputTextureFormat = pixelFormat
                descriptor.colorProcessingMode = .perceptual
                guard let scaler = descriptor.makeSpatialScaler(device: device) else {
                    return nil
                }
                func texture(width: Int, height: Int, usage: MTLTextureUsage) -> MTLTexture? {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
                    desc.storageMode = .private
                    desc.usage = usage
                    return device.makeTexture(descriptor: desc)
                }
                guard
                    let input = texture(
                        width: key.inputWidth, height: key.inputHeight,
                        usage: scaler.colorTextureUsage.union([.renderTarget, .shaderRead])),
                    let output = texture(
                        width: key.outputWidth, height: key.outputHeight,
                        usage: scaler.outputTextureUsage.union(.shaderRead))
                else { return nil }
                return ScalerSlot(
                    key: key, revision: effectRevision, scaler: scaler,
                    input: input, output: output, useFloat16: useFloat16)
            }
            if key.useFloat16, let floatSlot = build(useFloat16: true) {
                return floatSlot
            }
            return build(useFloat16: false)
        }
    #endif

    private func normalizedRenderScale(
        for frame: StreamingDecodedFrameRef, drawableWidth: Double, drawableHeight: Double
    ) -> SIMD2<Float> {
        let rotated = frame.rotationDegrees == 90 || frame.rotationDegrees == 270
        let width = Double(rotated ? frame.height : frame.width)
        let height = Double(rotated ? frame.width : frame.height)
        guard width > 0, height > 0, drawableWidth > 0, drawableHeight > 0 else {
            return .init(1, 1)
        }
        var aspect = width / height
        let output = drawableWidth / drawableHeight
        switch contentMode {
        case .stretch: return .init(1, 1)
        case .ratio16x9: aspect = 16 / 9
        case .ratio16x10: aspect = 16 / 10
        case .ratio18x9: aspect = 18 / 9
        case .ratio21x9: aspect = 21 / 9
        case .ratio4x3: aspect = 4 / 3
        default: break
        }
        if contentMode == .fill {
            return aspect > output
                ? .init(Float(aspect / output), 1) : .init(1, Float(output / aspect))
        }
        return aspect > output ? .init(1, Float(output / aspect)) : .init(Float(aspect / output), 1)
    }

    private func textureCoordinateTransform(rotationDegrees: Int) -> simd_float3x3 {
        switch rotationDegrees {
        case 90: return .init(rows: [.init(0, -1, 1), .init(1, 0, 0), .init(0, 0, 1)])
        case 180: return .init(rows: [.init(-1, 0, 1), .init(0, -1, 1), .init(0, 0, 1)])
        case 270: return .init(rows: [.init(0, 1, 0), .init(-1, 0, 1), .init(0, 0, 1)])
        default: return matrix_identity_float3x3
        }
    }
}
