import type { PlayerEvents, TypedEventEmitter } from '../../api/events'
import type { NativeVideoRenderConfigPayload } from '../../domain/hybrid-video'
import type { MediaDiagnosticsOptions, PresentedVideoFrameMetadata, RendererAttachSpec, RendererRuntimeConfig } from '../../domain/media'
import type { RendererLifecycleObservation, RendererObservationSnapshot, RendererResources } from '../../infra/render/render-observation'
import type { VideoRenderer } from '../../infra/render/Renderers'
import type { ObservedVideoFrameMetadata } from '../../infra/render/video-frame-source'
import type { InputService } from '../input/InputService'
import { recordStreamTrace } from '../../../services/runtime-trace'
import { deriveRendererAttachSpec, mergeRendererConfigWithAttachSpec } from '../../domain/media'
import { NativeHybridSession } from '../../infra/render/native-hybrid/session'
import { NativeVideoRenderer, SuperResolutionWebGL2Renderer, WebGL2VideoRenderer } from '../../infra/render/Renderers'
import { getVideoFrameSource } from '../../infra/render/video-frame-source'

interface RendererResource {
  generation: number
  renderer: VideoRenderer
  video: HTMLVideoElement
  config: RendererRuntimeConfig
  attached: boolean
  ready: boolean
  lifecycle: RendererLifecycleObservation
  fallbackReason?: string
  fallbackFrom?: RendererAttachSpec['kind']
  readyTimer?: ReturnType<typeof setTimeout>
}

export class PlaybackService {
  private hybrid?: NativeHybridSession
  private audioReceiver?: RTCRtpReceiver
  private videoReceiver?: RTCRtpReceiver
  private videoElement: HTMLVideoElement | null = null
  private videoStream: MediaStream | null = null
  private audioElement: HTMLAudioElement | null = null
  private current?: RendererResource
  private pending?: RendererResource
  private rendererGeneration = 0
  private fallbackKind?: RendererAttachSpec['kind']
  private fallbackExecution?: 'main'
  private frameTrackingCleanup: (() => void) | null = null
  private videoListenersCleanup?: () => void

  constructor(
    private readonly getContainer: () => HTMLElement,
    private readonly inputService: InputService,
    private readonly emitter: TypedEventEmitter<PlayerEvents>,
    private rendererConfig: RendererRuntimeConfig,
    private rendererAttach: RendererAttachSpec,
  ) {
    this.rendererConfig = mergeRendererConfigWithAttachSpec(rendererConfig, rendererAttach)
  }

  bindHybridReceiver(kind: 'video' | 'audio', receiver: RTCRtpReceiver, requestKey: () => void) {
    if (kind === 'audio') {
      if (this.audioReceiver && this.audioReceiver !== receiver)
        this.hybrid?.audioChanged()
      this.audioReceiver = receiver
      return
    }
    if (this.videoReceiver === receiver)
      return
    this.hybrid?.destroy()
    this.hybrid = undefined
    this.videoReceiver = receiver
    const trace = (payload: unknown) => {
      void recordStreamTrace('execution', { event: 'macHybridVideo', dimension: 'native_video', importance: 'key', payload })
    }
    let size = ''
    const generation = ++this.rendererGeneration
    const failed = (reason: string) => this.emitter.emit('error', { error: new Error(`原生视频中止 · ${reason}`) })
    try {
      if (typeof RTCRtpScriptTransform === 'undefined')
        throw new Error('此 WebView 缺少接收端编码帧接口')
      this.hybrid = new NativeHybridSession(receiver, {
        initialConfig: this.toNativeRenderConfig(this.rendererConfig),
        audio: () => this.audioReceiver,
        requestKey,
        trace,
        failed,
        present: (frame, interval) => {
          const isGenerated = (frame.frameKind ?? 0) === 1
          const next = `${frame.width}x${frame.height}`
          if (size !== next) {
            size = next
            this.emitter.emit('media.videoReady', { width: frame.width, height: frame.height })
          }
          if (!isGenerated) {
            this.inputService.observeFrameFeedbackAvailability(true)
            this.inputService.addProcessedFrame({
              serverDataKey: frame.rtp,
              firstFramePacketArrivalTimeMs: frame.ingress,
              frameSubmittedTimeMs: frame.decodeStart,
              frameDecodedTimeMs: frame.decoded,
              frameRenderedTimeMs: frame.presented,
              feedbackEligible: true,
            })
          }
          this.emitter.emit('media.videoFramePresented', {
            videoGeneration: generation,
            observedAtMs: frame.presented,
            trackingSource: 'metalPresented',
            frameKind: isGenerated ? 'generated' : 'original',
            newFrame: true,
            presentedFramesDelta: 1,
            callbackIntervalMs: interval,
            droppedLike: !isGenerated && (interval ?? 0) > 90,
          })
        },
      })
    }
    catch (error) {
      trace({ mode: 'failed', reason: String(error) })
      failed(String(error))
      throw error
    }
  }

  hybridConnected() {
    this.hybrid?.connected()
  }

  updateRendererConfig(config: Partial<RendererRuntimeConfig>): void {
    this.updateRendererState(config, deriveRendererAttachSpec({ ...this.rendererConfig, ...config }))
  }

  updateRendererAttach(spec: RendererAttachSpec): void {
    this.updateRendererState({}, spec)
  }

  retryRendering(): void {
    if (this.videoReceiver) {
      this.hybrid?.retry()
      return
    }
    this.fallbackKind = undefined
    this.fallbackExecution = undefined
    if (this.pending)
      return
    if (this.videoElement)
      this.beginRenderer(this.videoElement, this.effectiveSpec())
  }

  private toNativeRenderConfig(config: RendererRuntimeConfig): NativeVideoRenderConfigPayload {
    const srEnabled = config.superResolutionEnabled === true
    return {
      format: config.format,
      sharpness: config.sharpness,
      sharpenStrength: config.sharpenStrength,
      processing: config.processing,
      saturation: config.saturation,
      contrast: config.contrast,
      brightness: config.brightness,
      debanding: config.debanding === true,
      superResolutionEnabled: srEnabled,
      superResolutionAlgorithm: srEnabled ? 'auto' : undefined,
      superResolutionOutputWidth: srEnabled ? config.superResolutionOutputWidth : undefined,
      superResolutionOutputHeight: srEnabled ? config.superResolutionOutputHeight : undefined,
      frameGenerationEnabled: config.frameGenerationEnabled === true,
      frameGenerationPreset: config.frameGenerationPreset,
      frameGenerationResolution: config.frameGenerationResolution,
    }
  }

  updateRendererState(config: Partial<RendererRuntimeConfig>, spec: RendererAttachSpec): void {
    if (this.rendererAttach.kind !== spec.kind)
      this.fallbackKind = undefined
    this.rendererAttach = spec
    this.rendererConfig = mergeRendererConfigWithAttachSpec({ ...this.rendererConfig, ...config }, spec)
    if (this.hybrid) {
      this.hybrid.updateConfig(this.toNativeRenderConfig(this.rendererConfig))
      this.reportResources('rendererUpdated')
    }
    const video = this.videoElement
    if (!video)
      return
    const effective = this.effectiveSpec()
    const target = this.pending ?? this.current
    const nextConfig = mergeRendererConfigWithAttachSpec(this.rendererConfig, effective)
    const canvasUpdate = target && target.renderer.kind !== 'video' && effective.kind !== 'video'
    if (target && (target.renderer.kind === effective.kind || canvasUpdate)) {
      const fallbackCleared = target.fallbackReason !== undefined && !this.fallbackKind && nextConfig.renderFallbackReason === undefined
      if (fallbackCleared) {
        target.fallbackReason = undefined
        target.fallbackFrom = undefined
      }
      if (fallbackCleared || Object.keys(nextConfig).some(key => nextConfig[key as keyof RendererRuntimeConfig] !== target.config[key as keyof RendererRuntimeConfig])) {
        target.config = nextConfig
        try {
          target.renderer.update(nextConfig)
          video.dataset.renderPipeline = effective.kind === 'webgl2_sr' ? 'webgl2-sr' : effective.kind
          this.armReadyDeadline(target)
          this.reportResources('rendererUpdated')
        }
        catch (error) {
          this.failRenderer(target, error instanceof Error ? error.message : 'rendererUpdateFailed')
        }
      }
      // 候选等待首帧期间，前后台预算同时约束仍在显示的旧管线。
      if (this.current && this.current !== target && this.current.config.targetFps !== nextConfig.targetFps) {
        this.current.config = { ...this.current.config, targetFps: nextConfig.targetFps }
        try {
          this.current.renderer.update({ targetFps: nextConfig.targetFps })
        }
        catch (error) {
          this.failRenderer(this.current, error instanceof Error ? error.message : 'rendererUpdateFailed')
        }
      }
      return
    }
    this.beginRenderer(video, effective)
  }

  /** 把当前媒体流挂到新播放元素；解码与呈现效果独立取证。 */
  rebuildVideoPlayback(): boolean {
    if (this.videoReceiver)
      return this.hybrid?.retry() ?? false
    const stream = this.videoStream
    if (!stream)
      return false
    this.attachVideoStream(stream)
    return true
  }

  attachVideoStream(stream: MediaStream): void {
    if (this.videoReceiver)
      return
    this.releaseVideo()
    this.videoStream = stream
    const video = document.createElement('video')
    video.srcObject = stream
    Object.assign(video.style, { touchAction: 'none', width: '100%', height: '100%', objectFit: this.toObjectFit(this.rendererAttach.format) })
    video.autoplay = true
    video.muted = true
    video.playsInline = true
    this.videoElement = video
    const onSize = () => {
      if (this.videoElement === video && video.videoWidth > 0 && video.videoHeight > 0)
        this.emitter.emit('media.videoReady', { width: video.videoWidth, height: video.videoHeight })
    }
    video.addEventListener('loadedmetadata', onSize)
    video.addEventListener('resize', onSize)
    const cleanupPlayback = this.bindVideoPlayback(video)
    this.videoListenersCleanup = () => {
      video.removeEventListener('loadedmetadata', onSize)
      video.removeEventListener('resize', onSize)
      cleanupPlayback()
    }
    this.getContainer().appendChild(video)
    this.beginRenderer(video, this.effectiveSpec())
    this.startVideoFrameTracking(video)
  }

  /** 可见性切换导致的播放中断保留原媒体，前台在同一视频元素上续播。 */
  private bindVideoPlayback(video: HTMLVideoElement): () => void {
    let hidden = document.hidden
    let visibilityRevision = 0
    let pending = false
    let resumeNeeded = false
    const report = (reason: string, operation: 'attach' | 'foreground', error?: unknown) => {
      this.emitter.emit('media.resourcesObserved', {
        reason,
        resources: {
          ...this.snapshotResources(),
          videoPlayback: {
            source: 'video.play',
            operation,
            visibility: document.visibilityState,
            visibilityRevision,
            paused: video.paused,
            error: error && typeof error === 'object'
              ? { name: (error as Error).name, message: (error as Error).message }
              : error === undefined ? undefined : String(error),
          },
        },
      })
    }
    const play = async (operation: 'attach' | 'foreground'): Promise<void> => {
      if (this.videoElement !== video || pending)
        return
      if (document.hidden) {
        resumeNeeded = true
        report('videoPlaybackDeferred', operation)
        return
      }
      const startedRevision = visibilityRevision
      pending = true
      resumeNeeded = false
      try {
        await video.play()
        if (this.videoElement === video && operation === 'foreground')
          report('videoPlaybackResumed', operation)
      }
      catch (error) {
        if (this.videoElement !== video)
          return
        const aborted = error && typeof error === 'object' && (error as Error).name === 'AbortError'
        if (aborted && (document.hidden || visibilityRevision !== startedRevision)) {
          resumeNeeded = true
          report('videoPlaybackInterrupted', operation, error)
        }
        else {
          report('videoPlaybackFailed', operation, error)
          this.emitter.emit('error', { error })
        }
      }
      finally {
        pending = false
        if (this.videoElement === video && resumeNeeded && !document.hidden)
          void play('foreground')
      }
    }
    const onVisibilityChanged = () => {
      if (hidden !== document.hidden)
        visibilityRevision++
      hidden = document.hidden
      if (!hidden && resumeNeeded)
        void play('foreground')
    }
    document.addEventListener('visibilitychange', onVisibilityChanged)
    // 先安装本元素的释放回调，再处理同步抛错或已完成的 play promise。
    void Promise.resolve().then(() => play('attach'))
    return () => document.removeEventListener('visibilitychange', onVisibilityChanged)
  }

  attachAudioStream(stream: MediaStream): HTMLAudioElement {
    this.releaseAudio()
    const audio = document.createElement('audio')
    audio.srcObject = stream
    audio.autoplay = true
    this.getContainer().appendChild(audio)
    this.audioElement = audio
    this.reportResources('audioAttached')
    return audio
  }

  destroy(): void {
    this.hybrid?.destroy()
    this.hybrid = undefined
    this.audioReceiver = this.videoReceiver = undefined
    this.releaseVideo()
    this.releaseAudio()
    this.fallbackKind = undefined
    this.fallbackExecution = undefined
  }

  snapshotResources() {
    const video = this.videoElement
    const current = this.current
    const frameSource = video ? getVideoFrameSource(video).snapshotResources() : undefined
    const rendererResources = current?.renderer.snapshotResources()
    const native = this.hybrid ? this.snapshotRendererObservation() : undefined
    return {
      videoElements: Number(video !== null),
      audioElements: Number(this.audioElement !== null),
      currentRenderers: Number(native ? native.hybrid?.mode !== 'failed' : current !== undefined),
      pendingRenderers: Number(this.pending !== undefined),
      readyTimers: [this.current, this.pending].filter(r => r?.readyTimer !== undefined).length,
      nativeFrameCallbacks: frameSource?.nativeFrameCallbacks ?? 0,
      animationCallbacks: frameSource?.animationCallbacks ?? 0,
      frameCounterSource: frameSource?.frameCounterSource,
      renderFrameSource: rendererResources?.renderFrameSource ?? frameSource?.renderFrameSource ?? 'presentation',
      renderFrameFallbackReason: frameSource?.renderFrameFallbackReason,
      decodedFramesReceived: rendererResources?.decodedFramesReceived ?? frameSource?.decodedFramesReceived ?? 0,
      decodedFrameReaders: rendererResources?.execution?.mode && rendererResources.execution.mode !== 'main' ? 1 : frameSource?.decodedFrameReaders ?? 0,
      retainedDecodedFrames: rendererResources?.execution?.link?.heldFrames ?? frameSource?.retainedDecodedFrames ?? 0,
      renderFrameTimestampUs: frameSource?.renderFrameTimestampUs,
      nativeCallbackCount: frameSource?.nativeCallbackCount ?? 0,
      polledFrameCount: frameSource?.polledFrameCount ?? 0,
      uncountedNativeFrames: frameSource?.uncountedNativeFrames ?? 0,
      expiredNativeFramesTotal: frameSource?.expiredNativeFramesTotal ?? 0,
      nativeCreditWindowExpirationCount: frameSource?.nativeCreditWindowExpirationCount ?? 0,
      nativeCounterCreditWindowMs: frameSource?.nativeCounterCreditWindowMs,
      pixelProbeCanvases: frameSource?.pixelProbeCanvases ?? 0,
      pixelProbePendingPairs: frameSource?.pixelProbePendingPairs ?? 0,
      pixelProbeGpuReads: frameSource?.pixelProbeGpuReads ?? 0,
      pixelProbeTimers: frameSource?.pixelProbeTimers ?? 0,
      pixelProbePreparations: frameSource?.pixelProbePreparations ?? 0,
      frameRequests: frameSource?.frameRequests ?? 0,
      framePreparationRequests: frameSource?.framePreparationRequests ?? 0,
      videoGeneration: frameSource?.videoGeneration,
      actualPipeline: native?.kind ?? current?.renderer.kind,
      actualProcessing: native ? this.rendererConfig.processing : this.current?.config.processing,
      actualProcessingMode: native ? this.rendererConfig.processingMode : this.current?.config.processingMode,
      actualTargetFps: native ? this.rendererConfig.targetFps : this.current?.config.targetFps,
      actualSharpness: native ? this.rendererConfig.sharpness : current?.config.sharpness,
      actualBrightness: native ? this.rendererConfig.brightness : this.current?.config.brightness,
      actualContrast: native ? this.rendererConfig.contrast : this.current?.config.contrast,
      actualSaturation: native ? this.rendererConfig.saturation : this.current?.config.saturation,
      actualSuperResolutionActive: native ? ((native.hybrid?.last?.srActive ?? 0) > 0) : rendererResources?.superResolutionActive,
      actualFallbackReason: this.current?.config.renderFallbackReason ?? (this.current?.fallbackReason ? 'failed' : undefined),
      rendererGeneration: native?.generation ?? current?.generation,
      rendererObservation: native ?? (current ? this.projectRendererObservation(current, rendererResources) : undefined),
      renderers: [current, this.pending].filter((r): r is RendererResource => r !== undefined).map(r => ({ generation: r.generation, kind: r.renderer.kind, ready: r.ready, lifecycle: { ...r.lifecycle }, ...(r === current ? rendererResources : r.renderer.snapshotResources()) ?? { gpuObjects: 0, frameRequests: 0, animationCallbacks: 0, captureWaiters: 0, domNodes: 0 } })),
    }
  }

  /** 当前已提交管线的数值事实随既有统计时钟采集。 */
  snapshotRendererObservation(): RendererObservationSnapshot | undefined {
    const hybrid = this.hybrid?.snapshot()
    if (hybrid) {
      const last = hybrid.last
      return {
        kind: 'metal',
        generation: this.rendererGeneration,
        targetFps: 60,
        hybrid,
        sourceWidth: hybrid.sourceWidth ?? last?.width,
        sourceHeight: hybrid.sourceHeight ?? last?.height,
        resources: {
          gpuObjects: Number(hybrid.clockRttMs !== undefined && hybrid.mode !== 'failed'),
          domNodes: 0,
          frameRequests: 0,
          animationCallbacks: 0,
          captureWaiters: 0,
          // 原生混合路径仅以扣除生成帧后的原帧提交计数驱动 presentFps，既兼容遮挡(-203)又防止生成帧污染原帧 FPS。
          realtimeDrawCount: hybrid.originalSubmittedCount ?? hybrid.submittedCount ?? last?.submitCount ?? 0,
          latestOverwriteCount: hybrid.replacedCount ?? last?.replacedCount ?? 0,
          lastDrawAtMs: last?.submitted,
        },
      }
    }
    const resource = this.current
    return resource && this.projectRendererObservation(resource, resource.renderer.snapshotResources())
  }

  /** 同次采样复用当前renderer事实，避免面板、观察和资源列表重复读取。 */
  private projectRendererObservation(resource: RendererResource, rendererResources: RendererResources | undefined): RendererObservationSnapshot {
    const source = getVideoFrameSource(resource.video)
    const worker = rendererResources?.execution?.mode && rendererResources.execution.mode !== 'main' ? rendererResources.execution : undefined
    const sourceFrame = resource.renderer.kind === 'video' ? source.lastFrame : source.lastRenderFrame
    const sourceSize = resource.renderer.kind === 'video'
      ? { width: resource.video.videoWidth, height: resource.video.videoHeight }
      : worker ? { width: worker.sourceWidth ?? 0, height: worker.sourceHeight ?? 0 } : source.renderSize
    return {
      generation: resource.generation,
      kind: resource.renderer.kind,
      targetFps: resource.config.targetFps,
      latestVideoSequence: worker?.latestSequence ?? sourceFrame?.localSequence,
      sourceWidth: sourceSize.width || resource.video.videoWidth || undefined,
      sourceHeight: sourceSize.height || resource.video.videoHeight || undefined,
      lifecycle: { ...resource.lifecycle },
      resources: rendererResources ?? { gpuObjects: 0, frameRequests: 0, animationCallbacks: 0, captureWaiters: 0, domNodes: 0 },
    }
  }

  /** 由dev trace的惰性payload读取，250ms统计采集继续只读数值资源。 */
  snapshotDiagnostics(options?: MediaDiagnosticsOptions) {
    const current = this.current
    const pending = this.pending
    const native = this.hybrid?.snapshot()
    return {
      observedAtMs: performance.now(),
      hybridVideo: native,
      frameIdentity: this.videoElement ? getVideoFrameSource(this.videoElement).snapshotDiagnostics(options) : undefined,
      rendererGeneration: native ? this.rendererGeneration : current?.generation,
      rendererKind: native ? 'metal' as const : current?.renderer.kind,
      submittedFramesTotal: native?.submittedCount ?? native?.last?.submitCount ?? current?.renderer.snapshotResources()?.realtimeDrawCount,
      surface: current?.renderer.snapshotDiagnostics?.(),
      pendingRenderer: pending ? { generation: pending.generation, kind: pending.renderer.kind, ready: pending.ready, surface: pending.renderer.snapshotDiagnostics?.() } : undefined,
    }
  }

  private reportResources(reason: string): void {
    this.emitter.emit('media.resourcesObserved', { reason, resources: this.snapshotResources() })
  }

  private releaseVideo(): void {
    const video = this.videoElement
    const source = video ? getVideoFrameSource(video) : undefined
    this.videoElement = null
    this.videoStream = null
    this.frameTrackingCleanup?.()
    this.frameTrackingCleanup = null
    this.videoListenersCleanup?.()
    this.videoListenersCleanup = undefined
    this.releaseRenderer(this.pending)
    this.releaseRenderer(this.current)
    this.pending = this.current = undefined
    if (video) {
      video.pause()
      video.srcObject = null
      video.remove()
    }
    this.emitter.emit('media.resourcesObserved', { reason: 'videoReleased', resources: { ...this.snapshotResources(), releasedFrameSource: source?.snapshotResources() } })
  }

  private releaseAudio(): void {
    if (this.audioElement) {
      this.audioElement.pause()
      this.audioElement.srcObject = null
      this.audioElement.remove()
      this.audioElement = null
    }
    this.reportResources('audioReleased')
  }

  async captureRenderedFrame(signal?: AbortSignal): Promise<HTMLCanvasElement | null> {
    if (this.hybrid) {
      return await this.hybrid.captureRenderedFrame(signal)
    }
    const resource = this.current
    const frame = await resource?.renderer.captureRenderedFrame(signal)
    return resource === this.current && !signal?.aborted ? frame ?? null : null
  }

  private effectiveSpec(): RendererAttachSpec {
    const spec = this.rendererAttach
    if (!this.fallbackKind || spec.kind === 'video')
      return spec
    return { ...spec, kind: this.fallbackKind, sr: undefined, sharpenStrength: 0, brightness: 100, contrast: 100, saturation: 100 }
  }

  /** 待提交资源归属具体 video/renderer；首帧交接后统一释放旧管线。 */
  private beginRenderer(video: HTMLVideoElement, spec: RendererAttachSpec, fallbackReason?: string, fallbackFrom?: RendererAttachSpec['kind']): void {
    const requestedAtMs = performance.now()
    this.releaseRenderer(this.pending)
    this.pending = undefined
    let resource: RendererResource
    const config = mergeRendererConfigWithAttachSpec(this.rendererConfig, spec)
    const ownedConfig = {
      ...config,
      renderExecution: this.fallbackExecution ?? config.renderExecution,
      rendererFrameReadyNotifier: () => {
        resource.lifecycle.frameReadyAtMs ??= performance.now()
        resource.ready = true
        this.commitRenderer(resource)
      },
      rendererRuntimeFailureNotifier: (reason: string) => this.failRenderer(resource, reason),
      rendererExecutionNotifier: (reason: string, resources: RendererResources) => this.emitter.emit('media.resourcesObserved', { reason, resources: { rendererGeneration: resource.generation, execution: resources.execution, gpuObjects: resources.gpuObjects, frameRequests: resources.frameRequests, captureWaiters: resources.captureWaiters, captureReadback: resources.captureReadback } }),
    }
    const renderer = spec.kind === 'webgl2_sr'
      ? new SuperResolutionWebGL2Renderer(ownedConfig)
      : spec.kind === 'webgl2' ? new WebGL2VideoRenderer(ownedConfig) : new NativeVideoRenderer(ownedConfig)
    resource = { generation: ++this.rendererGeneration, renderer, video, config, attached: false, ready: spec.kind === 'video', fallbackReason, fallbackFrom, lifecycle: { requestedAtMs, sourceWidth: video.videoWidth, sourceHeight: video.videoHeight, sourceSequenceAtRequest: getVideoFrameSource(video).lastFrame?.localSequence } }
    this.pending = resource
    this.armReadyDeadline(resource)
    this.reportResources('rendererPending')
    Promise.resolve().then(() => {
      if (this.pending === resource && this.videoElement === video) {
        resource.lifecycle.attachStartedAtMs = performance.now()
        const attaching = renderer.attach(video)
        resource.lifecycle.attachCallReturnedAtMs = performance.now()
        return attaching
      }
    }).then(() => {
      if (this.pending !== resource || this.videoElement !== video) {
        renderer.destroy()
        return
      }
      resource.attached = true
      resource.lifecycle.attachCompletedAtMs = performance.now()
      this.commitRenderer(resource)
    }).catch((error: unknown) => this.failRenderer(resource, error instanceof Error ? error.message : 'attachFailed'))
  }

  private commitRenderer(resource: RendererResource): void {
    if (this.pending !== resource || this.videoElement !== resource.video || !resource.attached || !resource.ready)
      return
    const previous = this.current
    resource.lifecycle.commitStartedAtMs = performance.now()
    this.clearReadyDeadline(resource)
    this.current = resource
    this.pending = undefined
    resource.video.dataset.renderPipeline = resource.renderer.kind === 'webgl2_sr' ? 'webgl2-sr' : resource.renderer.kind
    this.releaseRenderer(previous)
    resource.lifecycle.previousReleasedAtMs = previous ? performance.now() : undefined
    resource.lifecycle.committedAtMs = performance.now()
    this.reportResources('rendererCommitted')
    if (resource.fallbackReason && resource.fallbackFrom === 'webgl2_sr')
      this.emitter.emit('media.superResolutionFallback', { reason: resource.fallbackReason })
  }

  private failRenderer(resource: RendererResource, reason: string): void {
    if (this.videoElement !== resource.video || (this.pending !== resource && this.current !== resource))
      return
    const failedLifecycle = { ...resource.lifecycle }
    const failedPreparation = resource.renderer.snapshotResources()?.preparation
    if (this.pending === resource)
      this.pending = undefined
    if (this.current === resource)
      this.current = undefined
    this.releaseRenderer(resource)
    this.emitter.emit('media.resourcesObserved', { reason: 'rendererFailed', resources: { ...this.snapshotResources(), failedRenderer: { generation: resource.generation, kind: resource.renderer.kind, reason }, failedLifecycle, failedPreparation } })
    // 新配置的候选继续完成首帧交接，故障仅释放原管线。
    if (this.pending)
      return
    if (reason.startsWith('renderWorker:')) {
      this.fallbackExecution = 'main'
      this.beginRenderer(resource.video, this.effectiveSpec())
      return
    }
    if (resource.renderer.kind === 'video') {
      this.emitter.emit('error', { error: new Error(reason) })
      return
    }
    this.fallbackKind = 'video'
    this.beginRenderer(resource.video, this.effectiveSpec(), reason, resource.renderer.kind)
  }

  private clearReadyDeadline(resource: RendererResource): void {
    clearTimeout(resource.readyTimer)
    resource.readyTimer = undefined
  }

  private armReadyDeadline(resource: RendererResource): void {
    const sourceReady = getVideoFrameSource(resource.video).lastFrame !== undefined
    if (resource.ready || resource.config.targetFps <= 0 || !sourceReady) {
      this.clearReadyDeadline(resource)
      return
    }
    resource.readyTimer ??= setTimeout(() => this.failRenderer(resource, 'rendererFirstFrameTimeout'), 5000)
  }

  private releaseRenderer(resource: RendererResource | undefined): void {
    if (resource) {
      this.clearReadyDeadline(resource)
      resource.renderer.destroy()
    }
  }

  private startVideoFrameTracking(video: HTMLVideoElement): void {
    const source = getVideoFrameSource(video)
    if (this.frameTrackingCleanup !== null) {
      return
    }

    let lastCallbackAt: number | undefined
    let lastPresentedFrames: number | undefined
    let lastMediaTime: number | undefined
    let lastSourceMediaTime: number | undefined
    let lastRtpTimestamp: number | undefined
    let lastRtpPresentedFrames: number | undefined
    let frameCallbackHandle: number | null = null
    const loop = (now: number, metadata: ObservedVideoFrameMetadata): void => {
      if (this.videoElement !== video) {
        return
      }
      if (metadata.newFrame && this.pending)
        this.armReadyDeadline(this.pending)
      frameCallbackHandle = source.request((at, meta) => {
        if (meta)
          loop(at, meta)
      })
      this.inputService.observeFrameFeedbackAvailability(metadata.trackingSource === 'videoFrameCallback')
      if (metadata.trackingSource === 'videoFrameCallback') {
        this.inputService.addProcessedFrame({
          serverDataKey: metadata.rtpTimestamp ?? 0,
          firstFramePacketArrivalTimeMs: metadata.receiveTime ?? now,
          frameSubmittedTimeMs: metadata.receiveTime ?? now,
          frameDecodedTimeMs: metadata.expectedDisplayTime ?? now,
          frameRenderedTimeMs: now,
          feedbackEligible: Number.isFinite(metadata.rtpTimestamp) && Number.isFinite(metadata.receiveTime),
          observation: { callbackTimeMs: now, receiveTime: metadata.receiveTime, expectedDisplayTime: metadata.expectedDisplayTime, presentationTime: metadata.presentationTime, processingDuration: metadata.processingDuration },
        })
      }
      const nativeSource = metadata.trackingSource === 'videoFrameCallback'
      const hadPriorMediaTime = lastSourceMediaTime !== undefined
      const callbackIntervalMs = metadata.newFrame && lastCallbackAt !== undefined ? now - lastCallbackAt : undefined
      if (metadata.newFrame)
        lastCallbackAt = now
      const nextPresentedFrames = metadata.presentedFrames
      const nativeFramesDelta = nativeSource && lastPresentedFrames !== undefined && nextPresentedFrames !== undefined
        ? nextPresentedFrames - lastPresentedFrames
        : undefined
      const sourceMediaDeltaSec = nativeSource && lastSourceMediaTime !== undefined && metadata.mediaTime !== undefined
        ? metadata.mediaTime - lastSourceMediaTime
        : undefined
      if (nativeSource) {
        lastPresentedFrames = nextPresentedFrames
        lastSourceMediaTime = metadata.mediaTime
      }
      const presentedFramesDelta = metadata.presentedFramesDelta
      const mediaTimeDeltaSec = lastMediaTime !== undefined && metadata.mediaTime !== undefined
        ? metadata.mediaTime - lastMediaTime
        : undefined
      if (metadata.mediaTime !== undefined)
        lastMediaTime = metadata.mediaTime
      const expectedDisplayLeadMs = metadata.expectedDisplayTime !== undefined
        ? metadata.expectedDisplayTime - now
        : undefined
      // 源节拍只从原始 metadata 对齐，轮询交付使用独立的统一帧增量。
      const mediaFpsEstimate = sourceMediaDeltaSec !== undefined && sourceMediaDeltaSec > 0.005 && sourceMediaDeltaSec < 1
        && nativeFramesDelta !== undefined && nativeFramesDelta > 0
        ? nativeFramesDelta / sourceMediaDeltaSec
        : undefined
      const rtpTimestamp = metadata.rtpTimestamp
      const validRtp = rtpTimestamp !== undefined && Number.isInteger(rtpTimestamp) && rtpTimestamp >= 0 && rtpTimestamp <= 0xFFFFFFFF
      const rtpDelta = nativeSource && validRtp && lastRtpTimestamp !== undefined ? (rtpTimestamp - lastRtpTimestamp) >>> 0 : undefined
      const rtpFramesDelta = nativeSource && nextPresentedFrames !== undefined && lastRtpPresentedFrames !== undefined ? nextPresentedFrames - lastRtpPresentedFrames : undefined
      // 补帧轮询保留原生RTP基线；原生字段缺失时同时清空时间和计数。
      if (metadata.trackingSource === 'videoFrameCallback') {
        lastRtpTimestamp = validRtp ? rtpTimestamp : undefined
        lastRtpPresentedFrames = validRtp ? nextPresentedFrames : undefined
      }
      // 视频RTP使用90kHz时钟；同一呈现窗口补齐mediaTime缺证，并保持32位回绕语义。
      const rtpFpsEstimate = rtpDelta !== undefined && rtpDelta > 450 && rtpDelta < 90000 && rtpFramesDelta !== undefined && rtpFramesDelta > 0
        ? rtpFramesDelta * 90000 / rtpDelta
        : undefined
      const validFps = (fps: number | undefined) => fps !== undefined && Number.isFinite(fps) && fps >= 10 && fps <= 120
      // 原生RTP与计数同窗优先；mediaTime保留为缺RTP时的匹配后备。
      const sourceFpsClock = validFps(rtpFpsEstimate) ? 'rtpTimestamp' : validFps(mediaFpsEstimate) ? 'mediaTime' : undefined
      const rawSourceFpsEstimate = sourceFpsClock === 'rtpTimestamp' ? rtpFpsEstimate : mediaFpsEstimate
      const sourceFpsEstimate = rawSourceFpsEstimate !== undefined
        && Number.isFinite(rawSourceFpsEstimate)
        && rawSourceFpsEstimate >= 10
        && rawSourceFpsEstimate <= 120
        ? rawSourceFpsEstimate
        : undefined
      let sourceFpsUnavailableReason: PresentedVideoFrameMetadata['sourceFpsUnavailableReason']
      if (sourceFpsEstimate === undefined) {
        if (!nativeSource && metadata.mediaTime !== undefined) {
          sourceFpsUnavailableReason = 'nonNativeObservation'
        }
        else if (metadata.mediaTime === undefined) {
          sourceFpsUnavailableReason = 'mediaTimeMissing'
        }
        else if (nativeFramesDelta !== undefined && nativeFramesDelta <= 0) {
          sourceFpsUnavailableReason = nativeFramesDelta < 0 ? 'nativeCounterReset' : 'nativeCounterUnchanged'
        }
        else if (!hadPriorMediaTime) {
          sourceFpsUnavailableReason = 'noPriorMediaTime'
        }
        else if (sourceMediaDeltaSec !== undefined && sourceMediaDeltaSec <= 0.005) {
          sourceFpsUnavailableReason = 'mediaTimeDeltaTooSmall'
        }
        else if (sourceMediaDeltaSec !== undefined && sourceMediaDeltaSec >= 1) {
          sourceFpsUnavailableReason = 'mediaTimeDeltaTooLarge'
        }
        else if (rawSourceFpsEstimate !== undefined) {
          sourceFpsUnavailableReason = 'sourceFpsOutOfRange'
        }
      }
      const sourceFrameIntervalMs = sourceFpsEstimate !== undefined ? 1000 / sourceFpsEstimate : undefined
      const intervalDropThresholdMs = sourceFrameIntervalMs !== undefined
        ? Math.max(80, sourceFrameIntervalMs * 2.5)
        : 90
      this.emitter.emit('media.videoFramePresented', {
        videoGeneration: source.videoGeneration,
        localSequence: (metadata as ObservedVideoFrameMetadata).localSequence,
        observedAtMs: now,
        presentedFrames: nextPresentedFrames,
        newFrame: metadata.newFrame,
        callbackIntervalMs,
        presentedFramesDelta,
        mediaTimeDeltaSec,
        expectedDisplayLeadMs,
        rawSourceFpsEstimate,
        sourceFpsEstimate,
        sourceFpsClock,
        sourceFrameIntervalMs,
        sourceFpsUnavailableReason,
        trackingSource: metadata.trackingSource,
        droppedLike: (callbackIntervalMs ?? 0) > intervalDropThresholdMs || ((presentedFramesDelta ?? 1) > 1),
      })
    }
    frameCallbackHandle = source.request((at, meta) => {
      if (meta)
        loop(at, meta)
    })
    this.frameTrackingCleanup = () => {
      if (frameCallbackHandle !== null) {
        source.cancel(frameCallbackHandle)
        frameCallbackHandle = null
      }
    }
  }

  private toObjectFit(format: string): string {
    if (format === 'Stretch') {
      return 'fill'
    }
    if (format === 'Zoom') {
      return 'cover'
    }
    return 'contain'
  }
}
