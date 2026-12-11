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
    let frameFeedback: StreamingFrameFeedbackTicket?
}

private struct StreamingVideoFormatKey: Equatable {
    let size: SIMD2<Int>
    let storageSize: SIMD2<Int>
    let pixelFormat: OSType
    let rotation: Int
    let color: StreamingVideoColorConfiguration
    let crop: SIMD4<Float>
}

private struct StreamingGeometryKey: Equatable {
    let source: SIMD2<Int>
    let output: SIMD2<Int>
    let rotation: Int
    let mode: StreamingVideoContentMode
    let crop: SIMD4<Float>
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
        var role: Int = 0
        var sourcePixelFormat: UInt32 = 0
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
    private nonisolated(unsafe) var scheduler = StreamingPresentationScheduler()
    private nonisolated(unsafe) var sourceFormat: StreamingVideoFormatKey?
    private nonisolated(unsafe) var formatEpoch: UInt64 = 0
    private nonisolated(unsafe) var environmentSampleAtMs: Double = 0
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
        private struct ScalerSlot: @unchecked Sendable {
            let key: StreamingSpatialScalerKey
            let revision: UInt64
            let scaler: any MTLFXSpatialScaler
            let input: MTLTexture
            let output: MTLTexture
            let useFloat16: Bool
            let memoryLease: StreamingSpatialMemoryLease
        }
        private let interpolator: StreamingFrameInterpolator
        // 双槽超分缓存（最多 2 槽）：原帧与较低分辨率中间帧各自命中独立超分器，交替渲染零重建。
        private nonisolated(unsafe) var scalerSlots: [ScalerSlot] = []
        private let preparationQueue = DispatchQueue(
            label: "xbxrc.ios.streaming.spatial-prepare", qos: .userInteractive)
        private let spatialMemory = StreamingSpatialMemoryBudget()
        private nonisolated(unsafe) var spatialSupported = false
        private nonisolated(unsafe) var spatialEpoch: UInt64 = 0
        private nonisolated(unsafe) var scalerBuildInFlight = false
        private nonisolated(unsafe) var scalerRetryAtMs: Double = 0
        private struct PreparedFrame: @unchecked Sendable {
            let frameID: UInt64
            let texture: any MTLTexture
            let retained: [AnyObject]
        }
        private nonisolated(unsafe) var preparedOriginal: PreparedFrame?
        private nonisolated(unsafe) var preparedGenerated: PreparedFrame?
        private nonisolated(unsafe) var originalPreparationAttemptID: UInt64?
        private nonisolated(unsafe) var generatedPreparationAttemptID: UInt64?
        private nonisolated(unsafe) var preparingOriginalID: UInt64?
        private nonisolated(unsafe) var preparingGeneratedID: UInt64?
        private nonisolated(unsafe) var originalPreparationDeadlineMs: Double = 0
        private nonisolated(unsafe) var generatedPreparationDeadlineMs: Double = 0
        private nonisolated(unsafe) var pendingGenerated: StreamingFrameInterpolator.Generated?
        private nonisolated(unsafe) var generatedSpatialAllowed = true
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
            let surfaceChanged = scope.surfaceRevision != surface.revision
            let policyChanged =
                self.picture.frameInterpolation != picture.frameInterpolation
                || self.picture.enhancementLatencyPolicy != picture.enhancementLatencyPolicy
                || self.picture.compatibilityMode != picture.compatibilityMode
                || self.picture.frameInterpolationResolution != picture.frameInterpolationResolution
            if surfaceChanged || policyChanged {
                resetFrameInterpolation(clearSources: surfaceChanged)
            }
            self.surface = surface
            scope.surfaceRevision = surface.revision
            scope.configurationRevision &+= 1
            if self.picture != picture || contentMode != mode {
                effectRevision &+= 1
                scheduler.resetEffectCosts()
                #if !targetEnvironment(simulator)
                    spatialEpoch &+= 1
                    preparedOriginal = nil
                    preparedGenerated = nil
                #endif
            }
            self.picture = picture
            #if !targetEnvironment(simulator)
                updateSourceRetention()
            #endif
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
                #if !targetEnvironment(simulator)
                    spatialSupported = MTLFXSpatialScalerDescriptor.supportsDevice(device)
                #endif
            }
            if textureCache == nil, let device = pipelines?.device {
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
            }
            resources.pipelineLoadCount = cache.counts.loaded
            resources.pipelineCreateCount = cache.counts.created
            bindObservation()
            #if !targetEnvironment(simulator)
                if policyChanged, !surfaceChanged, !updateRuntimeBudget() { replanQueuedFrames() }
            #endif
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
            scheduler.memoryPressure(at: StreamingFrameFeedbackClock.nowMilliseconds)
            resources.cacheTrimCount += 1
            imported = nil
            releaseDynamicResources()
            if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
            cache.trim()
            reportResources()
        }
    }

    func enqueue(
        _ frame: RTCVideoFrame?, lease: StreamingVideoIngressLease? = nil,
        feedbackSession: StreamingFrameFeedbackSession? = nil
    ) {
        guard let frame, lease?.isValid ?? true else { return }
        let deliveredAt = StreamingFrameFeedbackClock.nowMilliseconds
        let timing = feedbackSession?.takeDecodedTiming(
            serverDataKey: UInt32(bitPattern: frame.timeStamp), nowMilliseconds: deliveredAt)
        let queued = StreamingWorkerVideoFrame(
            frame: frame,
            receivedAtMs: deliveredAt, epoch: renderFence.current,
            lease: lease,
            frameFeedback: timing.flatMap { value in
                feedbackSession.map { .init(session: $0, timing: value) }
            })
        if let ticket = frameSlot.submit(
            queued, scheduledAtMs: queued.receivedAtMs,
            timestamp: UInt32(bitPattern: frame.timeStamp),
            onDiscard: { [telemetry] rtp, reason in
                telemetry.recordIngressLoss(timestamp: rtp, reason: reason)
            })
        {
            cache.queue.async { [self] in drain(ticket) }
        }
    }

    func setFrameSize(_ size: CGSize) {
        cache.queue.async { [self] in
            if size.width > 0, size.height > 0 { deliverPipelineReady() }
        }
    }

    private var canAcceptSource: Bool {
        #if targetEnvironment(simulator)
            true
        #else
            !frameInterpolationEnabled
                || (mailbox.pendingCount < 2
                    && pendingGenerated == nil && !interpolator.hasPendingCandidate)
        #endif
    }

    private func drain(_ ticket: StreamingIngressDrainTicket) {
        if let next = frameSlot.drain(
            ticket, canConsume: { canAcceptSource },
            consume: { [self] delivery in
                accept(delivery.value, replaced: delivery.replacedCount, credit: delivery.credit)
            }
        ) {
            cache.queue.async { [self] in drain(next) }
        }
        requestRender()
    }

    private func accept(
        _ queued: StreamingWorkerVideoFrame, replaced: Int64, credit: StreamingIngressCredit?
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
        let timing = queued.frameFeedback?.timing
        var decoded = mailbox.makeFrame(
            storage: storage, width: Int(frame.width), height: Int(frame.height),
            rotationDegrees: Int(frame.rotation.rawValue), isFullRange: fullRange,
            traceContext: context,
            frameFeedback: queued.frameFeedback)
        let pixelFormat: OSType
        if case .pixelBuffer(let buffer) = storage {
            pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
        } else {
            pixelFormat = 0
        }
        let storageSize: SIMD2<Int>
        if case .pixelBuffer(let buffer) = storage {
            storageSize = .init(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        } else {
            storageSize = .init(decoded.width, decoded.height)
        }
        let key = StreamingVideoFormatKey(
            size: .init(decoded.width, decoded.height), storageSize: storageSize,
            pixelFormat: pixelFormat,
            rotation: decoded.rotationDegrees, color: decoded.colorConfiguration,
            crop: sourceCrop(frame))
        if sourceFormat != key {
            sourceFormat = key
            formatEpoch &+= 1
            scheduler.updateFormat(epoch: formatEpoch)
        }
        decoded.timing = .init(
            rtpTimestamp: timestamp, decodeSubmittedAtMs: timing?.submittedAtMilliseconds,
            decodedAtMs: timing?.decodedAtMilliseconds, deliveredAtMs: queued.receivedAtMs,
            acceptedAtMs: StreamingFrameFeedbackClock.nowMilliseconds,
            formatEpoch: formatEpoch, decodeSequence: timing?.decodeSequence ?? 0,
            cadence: timing?.sourceCadence)
        decoded.timing.crop = key.crop
        decoded.ingressCredit = credit
        updateRuntimeBudget()
        let previousPendingID = mailbox.pendingFrameIdentifier()
        _ = mailbox.submit(decoded)
        let workPreference = scheduler.workResolution(picture.frameInterpolationResolution)
        scheduler.observeSource(
            decoded.timing, replaced: replaced,
            workHeight: min(storageSize.y, workPreference.maxHeight))
        if picture.frameInterpolation, !picture.compatibilityMode {
            #if targetEnvironment(simulator)
                telemetry.recordFrameInterpolation(.skipped(.unsupportedDevice), scope: scope)
            #else
                offerForInterpolation(decoded, previousPendingID: previousPendingID)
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
        updateRuntimeBudget()
        #if !targetEnvironment(simulator)
            interpolator.expireCandidate(at: StreamingFrameFeedbackClock.nowMilliseconds)
            if let cost = interpolator.takeCandidateCost() {
                scheduler.observeCandidate(cost)
            }
            if active, !stopped, mailbox.hasPendingFrame(), let pipelines,
                surface?.isDrawableReady == true
            {
                if pendingGenerated == nil,
                    interpolator.readyAttempt(for: mailbox.pendingFrameIdentifier()) != nil
                {
                    pendingGenerated = interpolator.takeGenerated(
                        for: mailbox.pendingFrameIdentifier())
                }
                prepareOriginalIfNeeded(pipelines: pipelines)
                prepareGeneratedIfNeeded(pipelines: pipelines)
            }
        #endif
        if canAcceptSource, let ticket = frameSlot.resumeIfParked() {
            cache.queue.async { [self] in drain(ticket) }
        }
        guard !renderScheduled, active, !stopped, mailbox.hasPendingFrame(),
            canRenderHead, !waitingForInterpolation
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
            mailbox.hasPendingFrame(), canRenderHead, !waitingForInterpolation,
            renderFence.accepts(localRenderEpoch)
        else { return }
        #if !targetEnvironment(simulator)
            if shouldWaitForOriginalWindow { return }
            if retireSupersededOriginal() { return }
        #endif
        guard
            var reservation = scheduler.reserveDrawable(
                capacity: surface.layer.maximumDrawableCount)
        else {
            reportResources()
            return
        }
        defer {
            scheduler.cancelAcquisition(reservation)
            reportResources()
        }
        let currentScope = scope
        let currentLocalEpoch = localRenderEpoch
        let currentVisibility = visibilityRevision
        let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
        telemetry.setDrawableAcquire(startedAt)
        presentation.publish(scope: currentScope, health: telemetry.currentSnapshot())
        #if !targetEnvironment(simulator)
            let generatedAttempt =
                frameInterpolationEnabled
                ? pendingGenerated?.attempt : nil
            let generatedAcquireStartedAt = generatedAttempt.map { _ in
                StreamingFrameFeedbackClock.nowMilliseconds
            }
        #endif
        // 直通模式在获取后接收最新原帧，固定播放模式继续兑现队首票据。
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
            accept(delivery.value, replaced: delivery.replacedCount, credit: delivery.credit)
        }
        #if !targetEnvironment(simulator)
            if retireSupersededOriginal() { return }
        #endif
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
        scheduler.observeAcquisition(acquireMs, at: StreamingFrameFeedbackClock.nowMilliseconds)
        guard let renewed = scheduler.renewAcquisition(reservation) else { return }
        reservation = renewed
        #if !targetEnvironment(simulator)
            if frameInterpolationEnabled,
                let generated = takePreparedGenerated(),
                renderGenerated(
                    generated, reservation: reservation, to: drawable,
                    on: surface, pipelines: pipelines)
            {
                return
            }
        #endif
        #if !targetEnvironment(simulator)
            if shouldWaitForOriginalWindow {
                if canAcceptSource, let ticket = frameSlot.resumeIfParked() {
                    cache.queue.async { [self] in drain(ticket) }
                }
                return
            }
        #endif
        guard !waitingForInterpolation else {
            requestRender()
            return
        }
        guard let currentReservation = scheduler.renewAcquisition(reservation) else { return }
        reservation = currentReservation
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
                commandBuffer: commandBuffer,
                preparedEffect: takePreparedOriginal(for: frame.identifier))
        else {
            finishSkipped(frame, .encoderUnavailable, requeue: false)
            return
        }
        guard surface.isValid, renderFence.accepts(currentLocalEpoch) else {
            finishSkipped(frame, .drawableUnavailable, requeue: false)
            return
        }
        let submittedAt = StreamingFrameFeedbackClock.nowMilliseconds
        let originalTiming = scheduler.originalTiming(for: frame.identifier, nowMs: submittedAt)
        guard
            let presentationTicket = scheduler.commit(
                reservation, kind: .original, sourceID: frame.identifier,
                timing: originalTiming, submittedMs: submittedAt,
                deliveredAtMs: frame.timing.deliveredAtMs,
                baselineEligible: !scheduler.hasOriginalPlan(frame.identifier)
                    && !encoding.configuration.superResolutionActive)
        else {
            finishSkipped(frame, .drawableUnavailable, requeue: true)
            return
        }
        frame.ingressCredit?.finish()
        let originalTarget = presentationTicket.targetMs
        let originalRequest = presentationTicket.requestedMs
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
                identifier: frame.identifier, requeueAsLatest: !succeeded && current && frame.ingressCredit == nil)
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
                self?.scheduler.completed(
                    presentationTicket, succeeded: succeeded,
                    atMs: buffer.gpuEndTime > 0 ? buffer.gpuEndTime * 1_000 : completedAt)
                if succeeded, self?.scheduler.acceptsCost(presentationTicket) == true {
                    self?.scheduler.observeGpu(
                        kind: .original,
                        gpuMs: max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1_000,
                        queueMs: max(0, buffer.gpuStartTime * 1_000 - submittedAt), at: completedAt)
                }
                #if targetEnvironment(simulator)
                    self?.scheduler.presented(
                        presentationTicket, atMs: succeeded ? completedAt : nil)
                #endif
                self?.reportResources()
                self?.requestRender()
            }
        }
        #if !targetEnvironment(simulator)
            drawable.addPresentedHandler { [weak self] drawable in
                let presentedAt = drawable.presentedTime * 1_000
                self?.cache.queue.async { [weak self] in
                    guard let self else { return }
                    let current =
                        renderFence.accepts(currentLocalEpoch) && surface.isValid
                        && session.snapshot?.scope == currentScope
                        && session.snapshot?.active == true
                    let observed = self.scheduler.presented(
                        presentationTicket, atMs: current && presentedAt > 0 ? presentedAt : nil)
                    self.reportResources()
                    if observed {
                        self.recordPresentationClock(scope: currentScope)
                        let snapshot = self.telemetry.recordDrawablePresent(
                            submittedAt: submittedAt, presentedAt: presentedAt,
                            frameID: frame.identifier, targetAtMs: originalTarget,
                            requestedAtMs: originalRequest, deliveredAtMs: presentationTicket.deliveredAtMs,
                            playoutEpoch: presentationTicket.playoutEpoch)
                        session.publish(
                            scope: currentScope, health: snapshot,
                            original: .init(
                                frame: frame.timing, submittedAtMs: submittedAt,
                                presentedAtMs: presentedAt))
                        if snapshot.drawablePresentCount == 1 {
                            eventSink(
                                .firstFramePresented(context), currentScope, currentVisibility)
                        }
                    }
                    self.requestRender()
                }
            }
        #endif
        commandBuffer.present(drawable, atTime: originalRequest / 1_000)
        commandBuffer.commit()
        reportResources()
        if mailbox.hasPendingFrame() { requestRender() }
    }

    private var canRenderHead: Bool {
        #if !targetEnvironment(simulator)
            if pendingGenerated != nil { return scheduler.canSubmitGenerated }
        #endif
        return !mailbox.snapshotDrawableBusy() && scheduler.snapshot.originalGpuInFlight == 0
    }

    private var waitingForInterpolation: Bool {
        #if targetEnvironment(simulator)
            return false
        #else
            let head = mailbox.pendingFrameIdentifier()
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            if let generated = pendingGenerated {
                return preparingGeneratedID == generated.attempt.deadline.sourceID
                    && now < generatedPreparationDeadlineMs
            }
            return (frameInterpolationEnabled && interpolator.isWaiting(for: head))
                || (preparingOriginalID != nil && preparingOriginalID == head
                    && now < originalPreparationDeadlineMs)
        #endif
    }

    private func resetFrameInterpolation(clearSources: Bool = true) {
        if clearSources {
            frameSlot.reset()
            mailbox.clearCandidates()
        }
        scheduler.reset()
        reportResources()
        #if !targetEnvironment(simulator)
            interpolator.reset()
            if let pendingGenerated {
                recordGeneratedLoss(pendingGenerated, reason: .scopeChanged)
            }
            pendingGenerated = nil
            preparedOriginal = nil
            preparedGenerated = nil
            spatialEpoch &+= 1
        #endif
    }

    #if !targetEnvironment(simulator)
        private func offerForInterpolation(
            _ frame: StreamingDecodedFrameRef, previousPendingID: UInt64?
        ) {
            guard StreamingFrameInterpolator.isSupported else {
                telemetry.recordFrameInterpolation(.skipped(.unsupportedDevice), scope: scope)
                return
            }
            guard let surface, surface.isDrawableReady, surface.maximumFramesPerSecond >= 60,
                let pipelines
            else {
                telemetry.recordFrameInterpolation(.skipped(.displayUnavailable), scope: scope)
                return
            }
            let originalCost = scheduler.originalGpuBudgetMs
            let refresh = scheduler.actualRefreshHz
            let work = scheduler.workResolution(picture.frameInterpolationResolution)
            interpolator.offer(
                frame, timestamp: frame.timing.rtpTimestamp,
                arrivalMs: frame.timing.deliveredAtMs, scope: scope,
                previousPendingID: previousPendingID,
                scheduler: &scheduler, originalGpuBudgetMs: originalCost,
                maxDisplayRefreshHz: refresh,
                pipelines: pipelines, resolutionPreference: work,
                wake: { [weak self] in self?.requestRender() })
            if scheduler.originalPlan?.reanchored == true {
                for old in mailbox.retireBefore(frame.identifier, keeping: scheduler.hasOriginalPlan) {
                    if let context = old.traceContext {
                        drop(.playoutReanchored, context: context, frameID: old.identifier)
                    }
                }
            }
        }

        private func updateSourceRetention() {
            let paired = frameInterpolationEnabled && scheduler.retainsSourcePairs
            let adopt = mailbox.pendingFrame().map { $0.ingressCredit == nil } ?? false
            if let credit = frameSlot.setPaired(paired, adoptingHead: adopt) {
                mailbox.adoptHead(credit)
            }
            if !paired && mailbox.pendingCount > 1 { mailbox.keepLatest() }
        }

        private func replanQueuedFrames() {
            guard frameInterpolationEnabled, active else { return }
            var previous: UInt64?
            for frame in mailbox.queuedFrames() {
                offerForInterpolation(frame, previousPendingID: previous)
                previous = frame.identifier
            }
        }

        private func retireSupersededOriginal() -> Bool {
            guard let pair = mailbox.nextOriginalPair(),
                scheduler.canReplaceExpiredOriginal(
                    pair.head, with: pair.next, at: StreamingFrameFeedbackClock.nowMilliseconds),
                let expired = mailbox.beginRender().frame
            else { return false }
            finishSkipped(expired, .playoutExpired, requeue: false)
            return true
        }

        /// 在当前票据的最终绘制窗口唤醒，只在这之后获取 drawable。
        private var shouldWaitForOriginalWindow: Bool {
            guard frameInterpolationEnabled else { return false }
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            let wait: Double
            if let generated = pendingGenerated {
                wait = scheduler.generatedWaitMs(
                    for: generated.attempt.deadline.sourceID, nowMs: now)
            } else {
                wait = scheduler.originalWaitMs(for: mailbox.pendingFrameIdentifier(), nowMs: now)
            }
            guard wait > 0 else { return false }
            if retry == nil {
                let timer = DispatchSource.makeTimerSource(queue: cache.queue)
                timer.setEventHandler { [weak self] in self?.requestRender() }
                retry = timer
                timer.resume()
            }
            retry?.schedule(deadline: .now() + .nanoseconds(Int(wait * 1_000_000)))
            return true
        }

        private var frameInterpolationEnabled: Bool {
            picture.frameInterpolation && !picture.compatibilityMode
                && StreamingFrameInterpolator.isSupported
        }

        private func renderGenerated(
            _ generated: StreamingFrameInterpolator.Generated,
            reservation: StreamingPresentationScheduler.Reservation,
            to drawable: any CAMetalDrawable,
            on surface: PresentationSurfaceLease, pipelines: StreamingRenderPipelines
        ) -> Bool {
            let currentScope = scope
            let currentEpoch = localRenderEpoch
            let attempt = generated.attempt
            func discard(_ reason: StreamingFrameInterpolationTrace.Reason) -> Bool {
                recordGeneratedLoss(generated, reason: reason)
                return false
            }
            guard scheduler.canSubmitGenerated else {
                return discard(.renderBusy)
            }
            guard scheduler.acceptsCandidatePresentation(attempt.receipt) else {
                return discard(.candidateRetired)
            }
            let pairing = scheduler.pairing(
                previousID: generated.previousID, targetMs: attempt.targetPresentAtMs,
                requestedMs: attempt.requestedPresentAtMs)
            telemetry.recordFrameInterpolation(.pairingChecked(pairing), scope: attempt.scope)
            if let rejection = pairing.rejection { return discard(rejection) }
            guard scheduler.allowsGenerated(using: reservation) else {
                return discard(.originalSubmissionProtected)
            }
            let imported = ImportedFrameResources(
                frameID: generated.followingFrame.identifier,
                renderEpoch: currentScope.renderEpoch,
                storage: generated.followingFrame.storage, textureRefs: [],
                primary: generated.output.texture,
                secondary: nil, tertiary: nil, pipeline: pipelines.bgra)
            guard
                let commandBuffer = pipelines.commandQueue.makeCommandBuffer(),
                let encoding = encodeFrame(
                    generated.followingFrame, imported: imported, target: drawable.texture,
                    pipelines: pipelines, commandBuffer: commandBuffer,
                    preparedEffect: takePreparedGeneratedEffect(
                        for: generated.followingFrame.identifier)),
                surface.isValid, renderFence.accepts(currentEpoch)
            else { return discard(.renderUnavailable) }
            let submittedAt = StreamingFrameFeedbackClock.nowMilliseconds
            guard attempt.deadline.sourceID == mailbox.pendingFrameIdentifier()
            else { return discard(.newerOriginal) }
            guard submittedAt < attempt.deadline.atMs else {
                scheduler.missedCandidateDeadline()
                return discard(.deadline)
            }

            guard
                let presentationTicket = scheduler.commit(
                    reservation, kind: .generated, sourceID: attempt.deadline.sourceID,
                    timing: .init(
                        targetMs: attempt.targetPresentAtMs,
                        requestedMs: attempt.requestedPresentAtMs),
                    submittedMs: submittedAt)
            else { return discard(.previousOriginalRequestUnordered) }
            var ticket = encoding.resources
            ticket.generatedOutput = generated.output
            let renderFence = renderFence
            let session = presentation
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
                        let completedAt = StreamingFrameFeedbackClock.nowMilliseconds
                        self.scheduler.completed(
                            presentationTicket, succeeded: succeeded,
                            atMs: buffer.gpuEndTime > 0 ? buffer.gpuEndTime * 1_000 : completedAt)
                        if succeeded, self.scheduler.acceptsCost(presentationTicket) {
                            self.scheduler.observeGpu(
                                kind: .generated, gpuMs: gpuMs,
                                queueMs: max(0, buffer.gpuStartTime * 1_000 - submittedAt),
                                at: completedAt)
                        }
                        self.reportResources()
                        self.requestRender()
                    }
                }
            }
            drawable.addPresentedHandler { [weak self] drawable in
                let presentedAt = drawable.presentedTime * 1_000
                self?.cache.queue.async { [weak self] in
                    guard let self else { return }
                    let current =
                        surface.isValid && renderFence.accepts(currentEpoch)
                        && session.snapshot?.scope == currentScope
                        && session.snapshot?.active == true
                    let observed = self.scheduler.presented(
                        presentationTicket, atMs: current && presentedAt > 0 ? presentedAt : nil)
                    self.reportResources()
                    if observed {
                        self.recordPresentationClock(scope: attempt.scope)
                        self.telemetry.recordFrameInterpolation(
                            .presented(
                                .init(
                                    sourceFrameID: attempt.deadline.sourceID,
                                    targetAtMs: attempt.targetPresentAtMs,
                                    submittedAtMs: submittedAt, presentedAtMs: presentedAt,
                                    requestedAtMs: attempt.requestedPresentAtMs)),
                            scope: attempt.scope, playoutEpoch: presentationTicket.playoutEpoch)
                        session.publish(
                            scope: currentScope, health: self.telemetry.currentSnapshot())
                    } else if current {
                        self.telemetry.recordFrameInterpolation(
                            .missingPresentationTime, scope: attempt.scope)
                    }
                    self.requestRender()
                }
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

    private func takePreparedOriginal(for frameID: UInt64)
        -> (texture: MTLTexture?, retained: [AnyObject])?
    {
        #if targetEnvironment(simulator)
            return nil
        #else
            guard let preparedOriginal, preparedOriginal.frameID == frameID else { return nil }
            self.preparedOriginal = nil
            return (preparedOriginal.texture, preparedOriginal.retained)
        #endif
    }

    #if !targetEnvironment(simulator)
        private func takePreparedGenerated() -> StreamingFrameInterpolator.Generated? {
            guard let pendingGenerated else { return nil }
            self.pendingGenerated = nil
            return pendingGenerated
        }

        private func takePreparedGeneratedEffect(for frameID: UInt64)
            -> (texture: MTLTexture?, retained: [AnyObject])?
        {
            guard let preparedGenerated, preparedGenerated.frameID == frameID else { return nil }
            self.preparedGenerated = nil
            return (preparedGenerated.texture, preparedGenerated.retained)
        }

        private func prepareOriginalIfNeeded(pipelines: StreamingRenderPipelines) {
            guard picture.superResolution, spatialSupported, !picture.compatibilityMode,
                scheduler.allowsOriginalSR,
                preparingOriginalID == nil, scheduler.snapshot.originalGpuInFlight == 0,
                let frame = mailbox.pendingFrame(),
                originalPreparationAttemptID != frame.identifier,
                preparedOriginal?.frameID != frame.identifier
            else { return }
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            guard
                scheduler.allowsSpatialPreparation(
                    kind: .original, frame: frame.timing, sourceID: frame.identifier, at: now),
                let imported = importFrame(frame)
            else { return }
            prepareSpatial(frame, imported: imported, kind: .original, pipelines: pipelines)
        }

        private func recordGeneratedLoss(
            _ generated: StreamingFrameInterpolator.Generated,
            reason: StreamingFrameInterpolationTrace.Reason
        ) {
            let attempt = generated.attempt
            scheduler.cancelGeneration(for: attempt.deadline.sourceID, reason: reason.rawValue)
            telemetry.recordSlotLoss(
                sourceID: attempt.deadline.sourceID, targetMs: attempt.targetPresentAtMs,
                reason: reason.rawValue, scope: attempt.scope)
            telemetry.recordFrameInterpolation(.discarded(reason), scope: attempt.scope)
        }

        private func prepareGeneratedIfNeeded(pipelines: StreamingRenderPipelines) {
            guard let generated = pendingGenerated else { return }
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            guard scheduler.acceptsCandidatePresentation(generated.attempt.receipt),
                now < generated.attempt.deadline.atMs,
                generated.attempt.deadline.sourceID == mailbox.pendingFrameIdentifier()
            else {
                let reason: StreamingFrameInterpolationTrace.Reason =
                    now >= generated.attempt.deadline.atMs ? .deadline : .candidateRetired
                recordGeneratedLoss(generated, reason: reason)
                pendingGenerated = nil
                preparedGenerated = nil
                return
            }
            guard picture.superResolution, spatialSupported, !picture.compatibilityMode,
                scheduler.allowsGeneratedSR,
                scheduler.snapshot.generatedGpuInFlight == 0,
                preparingGeneratedID == nil,
                generatedPreparationAttemptID != generated.followingFrame.identifier,
                preparedGenerated?.frameID != generated.followingFrame.identifier,
                scheduler.allowsSpatialPreparation(
                    kind: .generated, frame: generated.followingFrame.timing, sourceID: generated.followingFrame.identifier, at: now),
                now + 3 + 1.5 < generated.attempt.deadline.atMs
            else { return }
            let imported = ImportedFrameResources(
                frameID: generated.followingFrame.identifier, renderEpoch: scope.renderEpoch,
                storage: generated.followingFrame.storage, textureRefs: [],
                primary: generated.output.texture, secondary: nil, tertiary: nil,
                pipeline: pipelines.bgra)
            prepareSpatial(
                generated.followingFrame, imported: imported, kind: .generated,
                pipelines: pipelines,
                maxOutputHeight: generated.attempt.mode.isHighFrameRate ? 1_080 : nil,
                generatedLease: generated.output)
        }

        private func prepareSpatial(
            _ frame: StreamingDecodedFrameRef, imported: ImportedFrameResources,
            kind: StreamingPresentationScheduler.Kind, pipelines: StreamingRenderPipelines,
            maxOutputHeight: Int? = nil, generatedLease: StreamingGeneratedTextureLease? = nil
        ) {
            let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
            guard
                let group = spatialScaler(
                    frame: frame, imported: imported,
                    maxOutputHeight: maxOutputHeight, kind: kind),
                let commandBuffer = pipelines.commandQueue.makeCommandBuffer()
            else { return }
            let effect = encodeSuperResolution(
                frame: frame, imported: imported, uniforms: makeFragmentUniforms(frame: frame),
                commandBuffer: commandBuffer, group: group)
            guard let texture = effect.texture else { return }
            let deadline =
                kind == .original
                ? scheduler.spatialDeadline(for: frame.timing, sourceID: frame.identifier, at: startedAt)
                : startedAt + scheduler.generatedWaitMs(for: frame.identifier, nowMs: startedAt)
            if kind == .original {
                preparingOriginalID = frame.identifier
                originalPreparationAttemptID = frame.identifier
                originalPreparationDeadlineMs = deadline
            } else {
                preparingGeneratedID = frame.identifier
                generatedPreparationAttemptID = frame.identifier
                generatedPreparationDeadlineMs = deadline
            }
            // 私有准备超期后允许基础原帧推进；GPU票据继续保留输入与输出lease。
            cache.queue.asyncAfter(
                deadline: .now() + .nanoseconds(Int(max(0, deadline - startedAt) * 1_000_000))
            ) { [weak self] in
                self?.requestRender()
            }
            let expectedSpatialEpoch = spatialEpoch
            let expectedScope = scope
            let expectedEffect = effectRevision
            let expectedEpoch = localRenderEpoch
            let expectedFormatEpoch = formatEpoch
            let preparedFrame = PreparedFrame(
                frameID: frame.identifier, texture: texture, retained: effect.retained)
            commandBuffer.addCompletedHandler { [weak self, imported, generatedLease] buffer in
                // 两类输入lease都至少存活到空间准备GPU完成。
                withExtendedLifetime((imported, generatedLease, preparedFrame)) {}
                let succeeded = buffer.status == .completed
                self?.cache.queue.async { [weak self] in
                    guard let self else { return }
                    if kind == .original, self.preparingOriginalID == frame.identifier {
                        self.preparingOriginalID = nil
                    }
                    if kind == .generated, self.preparingGeneratedID == frame.identifier {
                        self.preparingGeneratedID = nil
                    }
                    let finishedAt = StreamingFrameFeedbackClock.nowMilliseconds
                    let current =
                        self.scope == expectedScope
                        && self.effectRevision == expectedEffect
                        && self.renderFence.accepts(expectedEpoch) && self.active
                        && self.spatialEpoch == expectedSpatialEpoch
                        && self.formatEpoch == expectedFormatEpoch
                    // 超时成功任务仍计入确认成本，下一帧使用真实预算避开同类过载。
                    if current, succeeded {
                        self.scheduler.observePreparation(
                            kind: kind, costMs: finishedAt - startedAt, at: finishedAt)
                    }
                    let valid = current && succeeded && finishedAt < deadline
                    if valid {
                        let prepared = preparedFrame
                        if kind == .original,
                            self.mailbox.pendingFrameIdentifier() == frame.identifier
                        {
                            self.preparedOriginal = prepared
                        } else if kind == .generated,
                            self.pendingGenerated?.attempt.deadline.sourceID == frame.identifier
                        {
                            self.preparedGenerated = prepared
                        } else {
                            self.scheduler.discardPreparation()
                        }
                    } else {
                        self.scheduler.discardPreparation()
                    }
                    self.requestRender()
                }
            }
            commandBuffer.commit()
        }
    #endif

    private func encodeFrame(
        _ frame: StreamingDecodedFrameRef, imported: ImportedFrameResources, target: any MTLTexture,
        pipelines: StreamingRenderPipelines, commandBuffer: any MTLCommandBuffer,
        preparedEffect: (texture: MTLTexture?, retained: [AnyObject])? = nil
    ) -> (resources: StreamingGpuFrameResources, configuration: StreamingDisplayConfiguration)? {
        let uniforms = makeUniforms(frame: frame, output: target)
        let effect: (texture: MTLTexture?, retained: [AnyObject]) = preparedEffect ?? (nil, [])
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
            vertex.texCoordTransform = textureCoordinateTransform(
                rotationDegrees: frame.rotationDegrees)
            fragment = .init(
                colorMatrix: matrix_identity_float3x3, colorOffset: .zero,
                pictureFlags: uniforms.fragment.pictureFlags
                    & StreamingFragmentUniforms.ditherOutput,
                effects: .init(1, 1, 1, uniforms.fragment.effects.w))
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
            surfaceReady: surface?.isDrawableReady == true, session: boundScope.presentation)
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
        if !requeue {
            telemetry.recordSlotLoss(
                sourceID: frame.identifier, targetMs: scheduler.originalTargetMs(for: frame.identifier),
                reason: reason.rawValue, scope: scope)
            scheduler.retireOriginal(frame.identifier)
        }
        if !requeue, imported?.frameID == frame.identifier { imported = nil }
        if let context = frame.traceContext {
            drop(reason, context: context, frameID: frame.identifier)
        }
        if requeue { scheduleRetry() } else { requestRender() }
    }

    private func drop(
        _ reason: StreamingVideoFrameDropReason, context: StreamingPresentationTraceContext,
        frameID: UInt64 = 0
    ) {
        let snapshot = telemetry.recordDrop(reason: reason)
        presentation.publish(scope: scope, health: snapshot)
        presentation.record(
            .init(
                event: "displayPresentSkipped", context: context, frameID: frameID,
                atMs: StreamingFrameFeedbackClock.nowMilliseconds, reason: reason.rawValue))
    }

    private func reportResources() {
        resources.applicationHeldFrameCount = Int64(
            mailbox.retainedFrameCount(including: imported?.frameID) + frameSlot.pendingCount)
        resources.activeGpuTextureBytes =
            mailbox.snapshotDrawableBusy() ? (imported?.textureBytes ?? 0) : 0
        telemetry.setResources(resources)
        telemetry.setPresentationResources(scheduler.snapshot)
        var pipeline = scheduler.pipelineSnapshot
        #if !targetEnvironment(simulator)
            pipeline.spatialAllocatedBytes = spatialMemory.allocatedBytes
            pipeline.spatialGpuInFlight =
                (preparingOriginalID == nil ? 0 : 1) + (preparingGeneratedID == nil ? 0 : 1)
        #endif
        telemetry.setPipeline(pipeline)
    }

    @discardableResult
    private func updateRuntimeBudget() -> Bool {
        let clock = surface?.displayClock?.snapshot ?? .init()
        // 快照读取之后取时间，避免较新的DisplayLink样本被旧帧接受时间判成失效。
        let nowMs = StreamingFrameFeedbackClock.nowMilliseconds
        let changed = scheduler.updateDisplay(
            clock, at: nowMs, profile: picture.enhancementLatencyPolicy)
        if nowMs - environmentSampleAtMs >= 1_000 {
            environmentSampleAtMs = nowMs
            scheduler.updateEnvironment(
                at: nowMs, thermalLevel: ProcessInfo.processInfo.thermalState.rawValue)
        }
        scheduler.updateOriginalPolicy(
            generationConfigured: picture.frameInterpolation && !picture.compatibilityMode,
            spatialConfigured: picture.superResolution && !picture.compatibilityMode)
        #if !targetEnvironment(simulator)
            if generatedSpatialAllowed != scheduler.allowsGeneratedSR {
                generatedSpatialAllowed = scheduler.allowsGeneratedSR
                telemetry.recordFrameInterpolation(
                    .generatedSuperResolutionDegraded(!generatedSpatialAllowed), scope: scope)
            }
            if changed || !scheduler.canUsePlayout {
                interpolator.discardPending(changed ? .displayClockChanged : .thermalPressure)
                if let pendingGenerated {
                    recordGeneratedLoss(
                        pendingGenerated, reason: changed ? .displayClockChanged : .thermalPressure)
                }
                pendingGenerated = nil
                preparedGenerated = nil
                if changed {
                    interpolator.reset()
                    replanQueuedFrames()
                }
            }
            updateSourceRetention()
        #endif
        return changed
    }

    private func recordPresentationClock(scope: StreamExecutionScope) {
        guard picture.frameInterpolation, !picture.compatibilityMode else { return }
        telemetry.recordFrameInterpolation(
            .presentationClock(
                advanceMs: scheduler.clock.advanceMs, sampleCount: scheduler.clock.sampleCount),
            scope: scope)
    }

    private func sourceCrop(_ frame: RTCVideoFrame) -> SIMD4<Float> {
        guard let cv = frame.buffer as? RTCCVPixelBuffer else { return .init(0, 0, 1, 1) }
        let width = Float(CVPixelBufferGetWidth(cv.pixelBuffer))
        let height = Float(CVPixelBufferGetHeight(cv.pixelBuffer))
        guard width > 0, height > 0 else { return .init(0, 0, 1, 1) }
        return .init(
            Float(cv.cropX) / width, Float(cv.cropY) / height,
            Float(cv.cropWidth) / width, Float(cv.cropHeight) / height)
    }

    private func cropTransform(_ crop: SIMD4<Float>) -> simd_float3x3 {
        .init(columns: (.init(crop.z, 0, 0), .init(0, crop.w, 0), .init(crop.x, crop.y, 1)))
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
            rotation: frame.rotationDegrees, mode: contentMode, crop: frame.timing.crop)
        if geometry?.key != key {
            geometry = (
                key,
                .init(
                    scale: normalizedRenderScale(
                        for: frame, drawableWidth: Double(output.width),
                        drawableHeight: Double(output.height)),
                    texCoordTransform: cropTransform(frame.timing.crop)
                        * textureCoordinateTransform(
                            rotationDegrees: frame.rotationDegrees))
            )
            resources.uniformBuildCount += 1
        }
        return (geometry!.value, makeFragmentUniforms(frame: frame))
    }

    private func makeFragmentUniforms(frame: StreamingDecodedFrameRef) -> StreamingFragmentUniforms
    {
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
        return color!.value
    }

    #if !targetEnvironment(simulator)
        private func spatialScaler(
            frame: StreamingDecodedFrameRef, imported: ImportedFrameResources,
            maxOutputHeight: Int? = nil, kind: StreamingPresentationScheduler.Kind
        ) -> ScalerSlot? {
            guard picture.superResolution, spatialSupported, !picture.compatibilityMode,
                let pipelines, let surface
            else { return nil }
            let inputWidth = max(
                1, Int((Float(imported.primary.width) * frame.timing.crop.z).rounded()))
            let inputHeight = max(
                1, Int((Float(imported.primary.height) * frame.timing.crop.w).rounded()))
            guard inputWidth > 0, inputHeight > 0 else { return nil }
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
            guard scale > 1.01 else { return nil }
            let outputWidth = max(inputWidth, (Int((Double(inputWidth) * scale).rounded()) / 2) * 2)
            let outputHeight = max(
                inputHeight, (Int((Double(inputHeight) * scale).rounded()) / 2) * 2)
            let isBgraInput = imported.secondary == nil && imported.tertiary == nil
            let floatPipeline = isBgraInput ? pipelines.bgraFloat : pipelines.nv12Float
            // 开启去色带且设备支持 rgba16Float 时，用 16-bit 浮点中间缓冲消除超分前 8-bit 量化色带。
            let wantFloat16 = picture.debanding && floatPipeline != nil
            let key = StreamingSpatialScalerKey(
                inputWidth: inputWidth, inputHeight: inputHeight,
                outputWidth: outputWidth, outputHeight: outputHeight, useFloat16: wantFloat16,
                role: kind == .original ? 0 : 1,
                sourcePixelFormat: imported.secondary == nil
                    ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

            let group: ScalerSlot
            if let existingIndex = scalerSlots.firstIndex(where: { $0.key == key }) {
                group = scalerSlots[existingIndex]
            } else {
                // 冷资源创建离开RenderQueue；当前原帧走基础路径，下一帧命中固定角色槽。
                let now = StreamingFrameFeedbackClock.nowMilliseconds
                guard !scalerBuildInFlight, now >= scalerRetryAtMs else { return nil }
                scalerBuildInFlight = true
                let expectedScope = scope
                let expectedEpoch = localRenderEpoch
                let revision = spatialEpoch
                let device = pipelines.device
                let memory = spatialMemory
                if let sameRole = scalerSlots.firstIndex(where: { $0.key.role == key.role }) {
                    scalerSlots.remove(at: sameRole)
                }
                preparationQueue.async { [weak self] in
                    let created = Self.makeScalerSlot(
                        key: key, device: device, revision: revision, memory: memory)
                    self?.cache.queue.async { [weak self] in
                        guard let self else { return }
                        self.scalerBuildInFlight = false
                        guard self.scope == expectedScope, self.renderFence.accepts(expectedEpoch),
                            self.spatialEpoch == revision, !self.stopped, self.active
                        else { return }
                        if let created {
                            if let sameRole = self.scalerSlots.firstIndex(where: {
                                $0.key.role == key.role
                            }) {
                                self.scalerSlots.remove(at: sameRole)
                            } else if self.scalerSlots.count >= 2 {
                                self.scalerSlots.removeFirst()
                            }
                            self.scalerSlots.append(created)
                            self.resources.intermediateTextureCreateCount += 2
                        } else {
                            self.scalerRetryAtMs =
                                StreamingFrameFeedbackClock.nowMilliseconds + 1_000
                        }
                        self.requestRender()
                    }
                }
                return nil
            }

            return group
        }

        private func encodeSuperResolution(
            frame: StreamingDecodedFrameRef, imported: ImportedFrameResources,
            uniforms: StreamingFragmentUniforms, commandBuffer: MTLCommandBuffer, group: ScalerSlot
        ) -> (texture: MTLTexture?, retained: [AnyObject]) {
            guard let pipelines else { return (nil, []) }
            let isBgraInput = imported.secondary == nil && imported.tertiary == nil
            let floatPipeline = isBgraInput ? pipelines.bgraFloat : pipelines.nv12Float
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
                scale: .init(1, 1), texCoordTransform: cropTransform(frame.timing.crop))
            var fragment = uniforms
            fragment.pictureFlags &= ~StreamingFragmentUniforms.ditherOutput
            fragment.effects.w = 0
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
            group.scaler.inputContentWidth = group.key.inputWidth
            group.scaler.inputContentHeight = group.key.inputHeight
            group.scaler.encode(commandBuffer: commandBuffer)
            return (
                group.output,
                [
                    group.scaler as AnyObject, group.input as AnyObject, group.output as AnyObject,
                    group.memoryLease,
                ]
            )
        }

        private static func makeScalerSlot(
            key: StreamingSpatialScalerKey, device: any MTLDevice, revision: UInt64,
            memory: StreamingSpatialMemoryBudget
        ) -> ScalerSlot? {
            let bytes =
                Int64(key.inputWidth) * Int64(key.inputHeight) + Int64(key.outputWidth)
                * Int64(key.outputHeight)
            guard bytes > 0, bytes * (key.useFloat16 ? 8 : 4) <= 64 * 1_024 * 1_024 else {
                return nil
            }
            func build(useFloat16: Bool) -> ScalerSlot? {
                guard let memoryLease = memory.reserve(bytes * (useFloat16 ? 8 : 4)) else {
                    return nil
                }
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
                    key: key, revision: revision, scaler: scaler,
                    input: input, output: output, useFloat16: useFloat16, memoryLease: memoryLease)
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
