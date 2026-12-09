import type { RendererExecutionPlanObservation, RendererRuntimeConfig } from '../../domain/media'
import type { RenderDropReason } from './render-admission'
import type { FrameExecutionPlan } from './render-execution-plan'
import type { RendererResources } from './render-observation'
import type { RenderSurfaceObservation } from './render-surface-observation'
import type { ObservedVideoFrameMetadata } from './video-frame-source'
import type { CachedMainProgram, CachedPresentProgram } from './webgl-program-cache'
import { FrameCaptureQueue } from './frame-capture-queue'
import { FramePacer } from './frame-pacer'
import { Fsr1ReconstructionPass } from './fsr1-reconstruction-pass'
import { RenderAdmission } from './render-admission'
import { compileFrameExecutionPlan } from './render-execution-plan'
import { RenderObservation } from './render-observation'
import { createWebglColorTarget } from './webgl-color-target'
import { WebglProgramCache } from './webgl-program-cache'
import { releaseWebglContext, WebglRuntimeGuard } from './webgl-runtime-guard'

export interface WebGLRenderFrameSource {
  requestRender: (callback: (atMs: number, metadata?: ObservedVideoFrameMetadata) => void, onFailure?: (reason: import('./decoded-video-frame-reader').DecodedFrameFallback) => void) => number
  cancel: (id: number) => void
  readonly lastRenderFrame?: ObservedVideoFrameMetadata
  readonly renderSource?: VideoFrame
  readonly renderSupply: Pick<RendererResources, 'renderFrameSource' | 'renderFrameFallbackReason' | 'decodedFramesReceived' | 'decodedFrameSupply'>
  snapshotSupply?: (aggregate: boolean) => Pick<RendererResources, 'renderFrameSource' | 'renderFrameFallbackReason' | 'decodedFramesReceived' | 'decodedFrameSupply'>
  frameHandled?: (outcome: 'submitted' | 'rateLimited' | 'stale' | 'failed') => void
}

export type RenderSurfaceStyle = Partial<Record<'objectFit' | 'width' | 'height' | 'margin' | 'opacity', string>>

/** DOM 与离屏宿主只适配资源边界；帧调度、shader 与缓存共用一个核心。 */
export interface WebGLProcessorSurface<CaptureFrame> {
  canvas: HTMLCanvasElement | OffscreenCanvas
  source: WebGLRenderFrameSource
  sourceSize: () => { width: number, height: number }
  setStyle: (style: RenderSurfaceStyle) => void
  connected: () => boolean
  remove: () => void
  requestCaptureDraw: (callback: () => void) => number
  cancelCaptureDraw: (id: number) => void
  capture: (gl: WebGL2RenderingContext, width: number, height: number, signal?: AbortSignal) => CaptureFrame | null | Promise<CaptureFrame | null>
  observe?: (gl: WebGL2RenderingContext | null) => RenderSurfaceObservation
}

interface StreamPlayerOptions {
  processing: 'usm' | 'cas'
  processingMode: 'quality' | 'performance'
  targetFps: number
  sharpness: number
  debanding: boolean
  saturation: number
  contrast: number
  brightness: number
}

interface ShaderPresetResolved {
  processing: 'usm' | 'cas'
  processingMode: 'quality' | 'performance'
  sharpenFactor: number
}

type FrameCallbackScheduler = (callback: (atMs: number, metadata?: ObservedVideoFrameMetadata) => void) => number

abstract class BaseCanvasVideoProcessor<CaptureFrame> {
  protected readonly canvas: HTMLCanvasElement | OffscreenCanvas
  protected readonly frameSource: WebGLRenderFrameSource
  protected options: StreamPlayerOptions = {
    processing: 'usm',
    processingMode: 'quality',
    targetFps: 60,
    sharpness: 0,
    debanding: false,
    brightness: 100,
    contrast: 100,
    saturation: 100,
  }

  protected isStopped = false
  protected animFrameId: number | null = null
  protected frameCallback: FrameCallbackScheduler
  protected readonly framePacer = new FramePacer()
  protected readonly drawObservation = new RenderObservation()
  private initialized = false
  private initialization?: Promise<void>
  protected onFailure?: (reason: string) => void

  constructor(protected readonly surface: WebGLProcessorSurface<CaptureFrame>) {
    this.canvas = surface.canvas
    this.frameSource = surface.source
    this.frameCallback = callback => this.frameSource.requestRender(callback, (reason) => {
      this.stopPresentationLoop()
      this.onFailure?.(`decodedFrame:${reason}`)
    })
  }

  init(): Promise<void> {
    this.initialization ??= this.initialize()
    return this.initialization
  }

  private async initialize(): Promise<void> {
    this.drawObservation.beginPreparation()
    await this.setup()
    if (this.isStopped)
      return
    this.initialized = true
    this.drawObservation.endPreparation()
    this.scheduleFrameRequest()
    const latest = this.frameSource.lastRenderFrame
    if (latest && this.options.targetFps > 0)
      this.drawFrame(performance.now(), latest)
  }

  updateOptions(newOptions: Partial<StreamPlayerOptions>, refresh = false): void {
    const wasPaused = this.options.targetFps <= 0
    if (newOptions.targetFps !== undefined && newOptions.targetFps !== this.options.targetFps)
      this.drawObservation.resetCadence()
    this.options = { ...this.options, ...newOptions }
    this.framePacer.setTargetFps(this.options.targetFps)
    if (this.options.targetFps <= 0) {
      if (this.animFrameId !== null)
        this.frameSource.cancel(this.animFrameId)
      this.animFrameId = null
    }
    else if (wasPaused && !this.isStopped) {
      this.scheduleFrameRequest()
    }
    if (refresh && this.initialized) {
      this.refresh()
    }
  }

  destroy(): void {
    this.stopPresentationLoop()
    this.surface.remove()
    this.canvas.width = 1
    this.canvas.height = 1
  }

  protected stopPresentationLoop(): void {
    this.isStopped = true
    this.initialized = false
    if (this.animFrameId !== null) {
      this.frameSource.cancel(this.animFrameId)
      this.animFrameId = null
    }
  }

  protected toFilterId(processing: 'usm' | 'cas'): number {
    return processing === 'cas' ? 2 : 1
  }

  private scheduleFrameRequest(): void {
    if (this.isStopped || !this.initialized || this.options.targetFps <= 0 || this.animFrameId !== null)
      return
    const id = this.frameCallback((atMs, metadata) => {
      if (this.animFrameId !== id)
        return
      this.animFrameId = null
      this.drawFrame(atMs, metadata)
    })
    this.animFrameId = id
  }

  private drawFrame(_atMs: number, metadata?: ObservedVideoFrameMetadata): void {
    if (this.isStopped || !this.initialized || this.options.targetFps <= 0) {
      return
    }
    this.scheduleFrameRequest()
    if (metadata?.newFrame === false)
      return
    this.drawObservation.candidate(metadata)
    const dropReason = this.admitFrame(performance.now(), metadata)
    if (dropReason) {
      if (dropReason === 'burst')
        this.drawObservation.dropBurstFrame()
      else if (dropReason === 'rateLimited')
        this.drawObservation.dropRateLimitedFrame()
      this.frameSource.frameHandled?.(dropReason === 'stale' ? 'stale' : 'rateLimited')
      return
    }
    try {
      this.renderFrame()
      this.onRenderFramePresented()
      this.frameSource.frameHandled?.('submitted')
    }
    catch (error) {
      this.drawObservation.fail()
      this.frameSource.frameHandled?.('failed')
      this.onFailure?.(error instanceof Error ? error.message : 'webgl2DrawFailed')
    }
  }

  /** Runs after `renderFrame` while WebGL default framebuffer contents are still defined. */
  protected onRenderFramePresented(): void {}

  protected admitFrame(atMs: number, _metadata?: ObservedVideoFrameMetadata): RenderDropReason | undefined {
    return this.framePacer.admit(atMs) ? undefined : this.framePacer.lastDropReason ?? 'rateLimited'
  }

  protected abstract setup(): Promise<void> | void
  protected abstract refresh(): void
  protected abstract renderFrame(capture?: boolean): void

  setDisplayFormat(format: RendererRuntimeConfig['format']): void {
    this.surface.setStyle({ objectFit: resolveCanvasObjectFit(format) })
  }

  protected setCanvasViewport(viewportWidthCss?: number, viewportHeightCss?: number): void {
    if (
      viewportWidthCss !== undefined
      && viewportHeightCss !== undefined
      && viewportWidthCss > 0
      && viewportHeightCss > 0
    ) {
      this.surface.setStyle({ width: `${Math.round(viewportWidthCss)}px`, height: `${Math.round(viewportHeightCss)}px`, margin: 'auto' })
      return
    }
    this.surface.setStyle({ width: '100%', height: '100%', margin: '' })
  }
}

function resolveCanvasObjectFit(format: RendererRuntimeConfig['format']): 'contain' | 'cover' | 'fill' {
  if (format === 'Stretch') {
    return 'fill'
  }
  if (format === 'Zoom') {
    return 'cover'
  }
  return 'contain'
}

/**
 * 把「显示档位 / 用户锐度」归一成 0..1 的 strength。
 *
 * 旧实现用 `sharpenFactor / 2.0` 做 mix 权重，`清晰` 预设（sharpness=3）会算出 1.5，
 * 即 `mix` 外推、等效 5× 高通，是颗粒/油画感最直接的来源。这里统一钳到 0..1。
 */
function resolveSharpenStrength(config: RendererRuntimeConfig): number {
  const raw = config.sharpenStrength === undefined
    ? config.sharpness / 5
    : config.sharpenStrength / 100
  return Math.max(0, Math.min(1, raw))
}

export function resolveShaderPreset(
  config: RendererRuntimeConfig,
): ShaderPresetResolved {
  // 当前 shader preset 只在 USM/CAS 锐化后处理之间切换，不承载 FSR upscaling 语义。
  const strength = resolveSharpenStrength(config)

  if (config.shaderPreset === 'clarityL0') {
    return {
      processing: 'usm',
      processingMode: 'performance',
      sharpenFactor: 0,
    }
  }
  if (config.shaderPreset === 'clarityL1') {
    return {
      processing: 'usm',
      processingMode: 'performance',
      sharpenFactor: strength * 0.6,
    }
  }
  if (config.shaderPreset === 'clarityL2') {
    return {
      processing: 'usm',
      processingMode: 'quality',
      sharpenFactor: strength * 0.8,
    }
  }
  if (config.shaderPreset === 'clarityL3') {
    return {
      processing: 'cas',
      processingMode: 'quality',
      sharpenFactor: strength,
    }
  }
  return {
    processing: config.processing,
    processingMode: config.processingMode,
    sharpenFactor: strength,
  }
}

export class WebGLFrameProcessor<CaptureFrame> extends BaseCanvasVideoProcessor<CaptureFrame> {
  private gl: WebGL2RenderingContext | null = null
  private contextEpoch = 0
  private observedUploadEpoch = 0
  private guard?: WebglRuntimeGuard
  private srEnabled = false
  private videoImportY: 'upload' | 'sample' = 'upload'
  private readonly admission = new RenderAdmission()
  private reconstruction?: Fsr1ReconstructionPass
  private programCache?: WebglProgramCache
  private activeMainProgram?: CachedMainProgram
  private activePresentProgram?: CachedPresentProgram
  private executionPlan?: FrameExecutionPlan
  private videoTexture: WebGLTexture | null = null
  private sharpenFramebuffer: WebGLFramebuffer | null = null
  private sharpenTexture: WebGLTexture | null = null
  private sharpenTargetWidth = 0
  private sharpenTargetHeight = 0
  private sharpenTargetPrecision?: 'float16' | 'unorm8'
  private sharpenTargetAllocatedBytes = 0
  private currentSourceWidth = 0
  private currentSourceHeight = 0
  private currentOutputWidth = 0
  private currentOutputHeight = 0
  private currentViewportWidthCss: number | null = null
  private currentViewportHeightCss: number | null = null
  private explicitPresentTarget = false
  private textureAllocated = false
  private uploadedVideoGeneration?: number
  private uploadedFrameSequence?: number
  private videoTextureFullUploads = 0
  private videoTextureReuseCount = 0
  private uniformOptions?: StreamPlayerOptions
  private hasDrawnFrame = false
  private contextListenersBound = false
  private contextAttributes: WebGLContextAttributes | null = null
  private readonly frameCaptures = new FrameCaptureQueue<CaptureFrame>()
  private captureRafId?: number
  private captureReadbackAbort?: AbortController
  private onFrameReady?: () => void
  private drewToScreenThisFrame = false

  get captureFrameSequence(): number | undefined { return this.frameSource.lastRenderFrame?.localSequence ?? this.uploadedFrameSequence }
  get renderEpoch(): number { return this.contextEpoch }

  private snapshotPlan(): RendererExecutionPlanObservation | undefined {
    const plan = this.executionPlan
    if (!plan)
      return undefined
    const target = plan.usesReconstruction
      ? this.reconstruction?.targetInfo
      : plan.usesSharpenTarget && this.sharpenTargetPrecision && this.sharpenTargetWidth > 0 && this.sharpenTargetHeight > 0
        ? { precision: this.sharpenTargetPrecision, width: this.sharpenTargetWidth, height: this.sharpenTargetHeight, allocatedBytes: this.sharpenTargetAllocatedBytes }
        : undefined
    return {
      programKey: plan.programKey,
      passes: plan.passes,
      uploadStrategy: plan.uploadStrategy,
      videoImportY: plan.videoImportY,
      cachedPrograms: this.programCache?.size ?? 0,
      programCompilations: this.programCache?.compilations ?? 0,
      intermediateTarget: target
        ? { precision: target.precision, width: target.width, height: target.height, allocatedBytes: target.allocatedBytes }
        : { precision: 'none', width: 0, height: 0, allocatedBytes: 0 },
    }
  }

  snapshotResources(aggregate = true): RendererResources {
    return {
      ...(aggregate ? this.drawObservation.snapshot() : this.drawObservation.snapshotCounters()),
      ...(this.frameSource.snapshotSupply?.(aggregate) ?? this.frameSource.renderSupply),
      superResolutionActive: this.executionPlan?.usesReconstruction ?? this.usesReconstruction(),
      videoUploadMethod: 'texImage2D',
      videoTextureFullUploads: this.videoTextureFullUploads,
      videoTextureSubUploads: 0,
      videoTextureReuseCount: this.videoTextureReuseCount,
      outputWidth: this.canvas.width,
      outputHeight: this.canvas.height,
      gpuErrorChecks: this.guard?.errorChecks,
      ...(aggregate ? { gpuTiming: this.guard?.timer.snapshot() } : {}),
      plan: this.snapshotPlan(),
      admission: this.admission.snapshot(),
      gpuObjects: (this.reconstruction?.gpuObjects ?? 0) + (this.programCache?.gpuObjects ?? 0) + [this.videoTexture, this.sharpenFramebuffer, this.sharpenTexture].filter(Boolean).length,
      frameRequests: Number(this.animFrameId !== null),
      animationCallbacks: Number(this.captureRafId !== undefined),
      captureWaiters: this.frameCaptures.size,
      domNodes: Number(this.surface.connected()),
    }
  }

  snapshotDiagnostics(): RenderSurfaceObservation | undefined {
    return this.surface.observe?.(this.gl)
  }

  snapshotContext() {
    return { contextLost: this.gl?.isContextLost?.() ?? null, contextAttributes: this.contextAttributes ? { ...this.contextAttributes } : null }
  }

  configure(config: RendererRuntimeConfig): void {
    const preset = resolveShaderPreset(config)
    const costChanged = preset.processing !== this.options.processing || preset.sharpenFactor !== this.options.sharpness
      || (config.debanding === true) !== this.options.debanding || (config.superResolutionEnabled === true) !== this.srEnabled
      || config.brightness !== this.options.brightness || config.contrast !== this.options.contrast || config.saturation !== this.options.saturation
    const policyChanged = this.admission.configure(config.renderAdmission ?? 'baseline', config.targetFps)
    if (costChanged && !policyChanged)
      this.admission.reset()
    if (policyChanged || costChanged) {
      this.framePacer.reset()
      this.guard?.timer.resetCompletion()
    }
    const nextImportY = config.renderVideoImportY ?? 'upload'
    if (nextImportY !== this.videoImportY) {
      this.videoImportY = nextImportY
      this.admission.reset()
      this.framePacer.reset()
      this.guard?.timer.resetCompletion()
      this.reconstruction?.dispose()
      this.reconstruction = undefined
      this.executionPlan = undefined
      this.invalidateVideoTexture()
      this.gl?.pixelStorei(this.gl.UNPACK_FLIP_Y_WEBGL, this.videoImportY === 'upload')
    }
    const previousOutputWidth = this.currentOutputWidth
    const previousOutputHeight = this.currentOutputHeight
    this.applyRendererPresentationConfig(config)
    if (previousOutputWidth !== this.currentOutputWidth || previousOutputHeight !== this.currentOutputHeight) {
      this.admission.reset()
      this.framePacer.reset()
      this.guard?.timer.resetCompletion()
    }
    this.setDisplayFormat(config.format)
    this.updateOptions({
      targetFps: config.targetFps,
      sharpness: preset.sharpenFactor,
      debanding: config.debanding === true,
      brightness: config.brightness,
      contrast: config.contrast,
      saturation: config.saturation,
      processing: preset.processing,
      processingMode: preset.processingMode,
    }, true)
  }

  protected override admitFrame(atMs: number, metadata?: ObservedVideoFrameMetadata): RenderDropReason | undefined {
    if (this.admission.prepare(atMs, metadata, this.frameSource.renderSource)) {
      this.framePacer.reset()
      this.guard?.timer.resetCompletion()
    }
    if (!this.admission.fresh(atMs, performance.timeOrigin, metadata))
      return this.admission.lastDropReason
    const paced = super.admitFrame(atMs, metadata)
    if (paced)
      return paced
    const sample = this.admission.enabled ? this.guard?.timer.pressureSample(atMs, this.admission.periodMs) : undefined
    return this.admission.admit(atMs, sample) ? undefined : 'pressure'
  }

  private readonly onContextLost = (event: Event): void => {
    event.preventDefault()
    this.releaseGl()
    this.hasDrawnFrame = false
    this.surface.setStyle({ opacity: '0' })
    this.onFailure?.('webgl2ContextLost')
  }

  private readonly onContextRestored = (): void => {
    if (this.isStopped) {
      return
    }
    try {
      this.setup()
    }
    catch (error) {
      this.onFailure?.(error instanceof Error ? error.message : 'webgl2ContextRestoreFailed')
    }
  }

  applyRendererPresentationConfig(config: RendererRuntimeConfig): void {
    this.onFailure = config.rendererRuntimeFailureNotifier ?? config.superResolutionRuntimeDegradeNotifier
    this.onFrameReady = config.rendererFrameReadyNotifier
    this.srEnabled = config.superResolutionEnabled === true
    if (!this.srEnabled) {
      this.reconstruction?.dispose()
      this.reconstruction = undefined
    }
    const configuredWidth = this.srEnabled ? config.superResolutionOutputWidth ?? config.renderOutputWidth : config.renderOutputWidth
    const configuredHeight = this.srEnabled ? config.superResolutionOutputHeight ?? config.renderOutputHeight : config.renderOutputHeight
    this.explicitPresentTarget = configuredWidth !== undefined && configuredHeight !== undefined
    const nextOutputWidth = this.explicitPresentTarget
      ? Math.max(1, this.surface.sourceSize().width || 0, Math.round(configuredWidth!))
      : Math.max(1, this.surface.sourceSize().width || this.currentSourceWidth || 1)
    const nextOutputHeight = this.explicitPresentTarget
      ? Math.max(1, this.surface.sourceSize().height || 0, Math.round(configuredHeight!))
      : Math.max(1, this.surface.sourceSize().height || this.currentSourceHeight || 1)
    const nextViewportWidthCss = config.renderViewportWidth !== undefined && config.renderViewportWidth > 0
      ? Math.round(config.renderViewportWidth)
      : null
    const nextViewportHeightCss = config.renderViewportHeight !== undefined && config.renderViewportHeight > 0
      ? Math.round(config.renderViewportHeight)
      : null
    const outputChanged = nextOutputWidth !== this.currentOutputWidth
      || nextOutputHeight !== this.currentOutputHeight
    const viewportChanged = nextViewportWidthCss !== this.currentViewportWidthCss
      || nextViewportHeightCss !== this.currentViewportHeightCss
    if (!outputChanged && !viewportChanged) {
      return
    }
    if (outputChanged) {
      this.guard?.assertSize(this.surface.sourceSize().width, this.surface.sourceSize().height, nextOutputWidth, nextOutputHeight)
      this.currentOutputWidth = nextOutputWidth
      this.currentOutputHeight = nextOutputHeight
      this.canvas.width = nextOutputWidth
      this.canvas.height = nextOutputHeight
      this.guard?.assertBacking(nextOutputWidth, nextOutputHeight)
    }
    if (viewportChanged) {
      this.currentViewportWidthCss = nextViewportWidthCss
      this.currentViewportHeightCss = nextViewportHeightCss
      this.setCanvasViewport(nextViewportWidthCss ?? undefined, nextViewportHeightCss ?? undefined)
    }
    if (this.gl !== null && outputChanged) {
      this.gl.viewport(0, 0, nextOutputWidth, nextOutputHeight)
    }
  }

  protected setup(): void {
    const gl = this.canvas.getContext('webgl2', {
      antialias: false,
      alpha: false,
      depth: false,
      // 整帧视频使用普通合成交接，避开 Windows 允许撕裂的低延迟 swap chain。
      desynchronized: false,
      preserveDrawingBuffer: false,
      stencil: false,
      powerPreference: 'high-performance',
    } as WebGLContextAttributes) as WebGL2RenderingContext | null
    if (gl === null) {
      throw new Error('webgl2ContextUnavailable')
    }
    this.gl = gl
    this.contextEpoch++
    this.admission.reset()
    this.framePacer.reset()
    // 固定属性按context setup代次采集，100ms观测复用，恢复时重新读取。
    this.contextAttributes = gl.getContextAttributes?.() ?? null
    this.uniformOptions = undefined
    this.executionPlan = undefined
    this.activeMainProgram = undefined
    this.activePresentProgram = undefined
    this.programCache = new WebglProgramCache(gl)
    this.guard = new WebglRuntimeGuard(gl)
    this.guard.assertSize(this.surface.sourceSize().width, this.surface.sourceSize().height, this.currentOutputWidth, this.currentOutputHeight)
    this.guard.assertBacking(this.currentOutputWidth, this.currentOutputHeight)
    // 避免初始化失败时以黑底覆盖原生 video。
    this.surface.setStyle({ opacity: '0' })
    this.currentOutputWidth = Math.max(1, this.canvas.width)
    this.currentOutputHeight = Math.max(1, this.canvas.height)
    this.currentSourceWidth = Math.max(1, this.surface.sourceSize().width || this.currentOutputWidth)
    this.currentSourceHeight = Math.max(1, this.surface.sourceSize().height || this.currentOutputHeight)
    if (!this.contextListenersBound) {
      this.canvas.addEventListener('webglcontextlost', this.onContextLost as EventListener)
      this.canvas.addEventListener('webglcontextrestored', this.onContextRestored as EventListener)
      this.contextListenersBound = true
    }
    gl.viewport(0, 0, this.currentOutputWidth, this.currentOutputHeight)
    gl.activeTexture?.(gl.TEXTURE0)
    const texture = gl.createTexture()!
    this.videoTexture = texture
    gl.bindTexture(gl.TEXTURE_2D, texture)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, this.videoImportY === 'upload')
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    this.invalidateVideoTexture()
    this.refresh()
    this.guard?.check(performance.now(), true)
  }

  private applyColorUniforms(
    gl: WebGL2RenderingContext,
    entry: CachedMainProgram | CachedPresentProgram,
    plan: FrameExecutionPlan,
  ): void {
    if (entry.useColorMatrix) {
      gl.uniformMatrix3fv(entry.colorMatrix, false, plan.colorTransform.matrix)
      gl.uniform3f(entry.colorOffset, plan.colorTransform.offset[0], plan.colorTransform.offset[1], plan.colorTransform.offset[2])
      return
    }
    gl.uniform1f(entry.brightness, this.options.brightness)
    gl.uniform1f(entry.contrast, this.options.contrast)
    gl.uniform1f(entry.saturation, this.options.saturation)
  }

  protected refresh(): void {
    const gl = this.gl
    const cache = this.programCache
    if (!gl || !cache)
      return
    const previous = this.uniformOptions
    const previousPlan = this.executionPlan
    const sourceWidth = Math.max(1, this.currentSourceWidth)
    const sourceHeight = Math.max(1, this.currentSourceHeight)
    const outputWidth = Math.max(1, this.currentOutputWidth)
    const outputHeight = Math.max(1, this.currentOutputHeight)
    if (previous && previousPlan && this.activeMainProgram
      && previousPlan.sourceWidth === sourceWidth && previousPlan.sourceHeight === sourceHeight
      && previousPlan.outputWidth === outputWidth && previousPlan.outputHeight === outputHeight
      && previousPlan.usesReconstruction === this.usesReconstruction()
      && previousPlan.usesSharpenTarget === this.usesSharpenTarget()
      && previous.processing === this.options.processing && previous.sharpness === this.options.sharpness
      && previous.debanding === this.options.debanding
      && previous.brightness === this.options.brightness && previous.contrast === this.options.contrast
      && previous.saturation === this.options.saturation) {
      return
    }
    const plan = compileFrameExecutionPlan({
      videoImportY: this.videoImportY,
      processing: this.options.processing,
      sharpness: this.options.sharpness,
      debanding: this.options.debanding,
      brightness: this.options.brightness,
      contrast: this.options.contrast,
      saturation: this.options.saturation,
      srEnabled: this.srEnabled,
      explicitPresentTarget: this.explicitPresentTarget,
      sourceWidth,
      sourceHeight,
      outputWidth,
      outputHeight,
    })
    if (!plan.usesReconstruction)
      this.reconstruction?.releaseTarget()
    if (!plan.usesSharpenTarget && this.sharpenTexture !== null)
      this.releaseSharpenTarget()
    const mainProgram = cache.getMain(plan.mainSpec)
    gl.useProgram(mainProgram.program)
    gl.uniform2f(mainProgram.outputResolution, plan.usesSharpenTarget ? plan.processingWidth : plan.outputWidth, plan.usesSharpenTarget ? plan.processingHeight : plan.outputHeight)
    if (mainProgram.sourceTexelSize !== null)
      gl.uniform2f(mainProgram.sourceTexelSize, 1 / plan.processingWidth, 1 / plan.processingHeight)
    if (mainProgram.sharpenFactor !== null)
      gl.uniform1f(mainProgram.sharpenFactor, this.options.sharpness)
    if (plan.mainSpec.color)
      this.applyColorUniforms(gl, mainProgram, plan)
    let presentProgram: CachedPresentProgram | undefined
    if (plan.presentSpec) {
      presentProgram = cache.getPresent(plan.presentSpec)
      gl.useProgram(presentProgram.program)
      gl.uniform2f(presentProgram.outputResolution, plan.outputWidth, plan.outputHeight)
      if (presentProgram.sourceTexelSize !== null)
        gl.uniform2f(presentProgram.sourceTexelSize, 1 / plan.processingWidth, 1 / plan.processingHeight)
      if (plan.presentSpec.color)
        this.applyColorUniforms(gl, presentProgram, plan)
    }
    this.executionPlan = plan
    this.activeMainProgram = mainProgram
    this.activePresentProgram = presentProgram
    this.uniformOptions = { ...this.options }
  }

  captureRenderedFrame(signal?: AbortSignal): Promise<CaptureFrame | null> {
    if (this.isStopped)
      return Promise.resolve(null)
    const promise = this.frameCaptures.request(signal)
    if (this.frameCaptures.size > 0 && this.captureRafId === undefined) {
      // 截图允许对当前帧做一次有界绘制，保留 targetFps=0 的导出能力。
      this.captureRafId = this.surface.requestCaptureDraw(() => {
        this.captureRafId = undefined
        if (this.isStopped || this.frameCaptures.size === 0)
          return
        try {
          this.renderFrame(true)
        }
        catch (error) {
          this.drawObservation.fail()
          this.onFailure?.(error instanceof Error ? error.message : 'webgl2CaptureFailed')
        }
        this.onRenderFramePresented()
      })
    }
    return promise.finally(() => this.cancelCaptureDraw())
  }

  private cancelCaptureDraw(): void {
    if (this.frameCaptures.size === 0) {
      this.captureReadbackAbort?.abort()
      this.captureReadbackAbort = undefined
      this.frameCaptures.cancel()
    }
    if (this.captureRafId !== undefined && this.frameCaptures.size === 0) {
      this.surface.cancelCaptureDraw(this.captureRafId)
      this.captureRafId = undefined
    }
  }

  protected override onRenderFramePresented(): void {
    if (this.frameCaptures.size === 0)
      return
    this.frameCaptures.complete(() => {
      const gl = this.gl
      if (!this.drewToScreenThisFrame || gl === null || this.currentOutputWidth < 2 || this.currentOutputHeight < 2)
        return null
      const abort = new AbortController()
      this.captureReadbackAbort = abort
      return this.surface.capture(gl, this.currentOutputWidth, this.currentOutputHeight, abort.signal)
    })
    this.cancelCaptureDraw()
  }

  protected renderFrame(capture = false): void {
    const startedAtMs = performance.now()
    this.drewToScreenThisFrame = false
    const frameSource = this.frameSource
    const frame = frameSource.renderSource
    // 暂停后的截图复用最后一次解码帧上传的纹理，保持逐解码帧输入合同。
    if (!frame && (!capture || !this.hasDrawnFrame))
      return
    const sourceWidth = frame?.displayWidth ?? this.currentSourceWidth
    const sourceHeight = frame?.displayHeight ?? this.currentSourceHeight
    if (sourceWidth <= 0 || sourceHeight <= 0)
      return
    const gl = this.gl
    if (gl === null || !this.programCache) {
      return
    }
    if (sourceWidth !== this.currentSourceWidth || sourceHeight !== this.currentSourceHeight) {
      this.currentSourceWidth = sourceWidth
      this.currentSourceHeight = sourceHeight
      this.guard!.assertSize(this.currentSourceWidth, this.currentSourceHeight, Math.max(this.currentOutputWidth, this.currentSourceWidth), Math.max(this.currentOutputHeight, this.currentSourceHeight))
      if (!this.explicitPresentTarget || this.currentOutputWidth < this.currentSourceWidth || this.currentOutputHeight < this.currentSourceHeight) {
        this.currentOutputWidth = this.srEnabled ? this.currentSourceWidth : Math.max(this.currentOutputWidth, this.currentSourceWidth)
        this.currentOutputHeight = this.srEnabled ? this.currentSourceHeight : Math.max(this.currentOutputHeight, this.currentSourceHeight)
        this.canvas.width = this.currentOutputWidth
        this.canvas.height = this.currentOutputHeight
        this.guard!.assertBacking(this.currentOutputWidth, this.currentOutputHeight)
        gl.viewport(0, 0, this.currentOutputWidth, this.currentOutputHeight)
      }
      this.invalidateVideoTexture()
      this.refresh()
    }
    // 截图命令独立退役 fence 资格，实时反馈随后从新提交重新预热。
    if (capture)
      this.guard?.timer.resetCompletion()
    this.guard?.timer.begin(startedAtMs)
    let uploadFinishedAtMs: number
    const uploadStartedAtMs = performance.now()
    try {
      if (this.videoTexture !== null)
        gl.bindTexture(gl.TEXTURE_2D, this.videoTexture)
      if (frame)
        this.uploadVideoFrame(gl, frame, frameSource.lastRenderFrame)
      else
        this.videoTextureReuseCount++
      uploadFinishedAtMs = performance.now()
      this.refresh()
      const plan = this.executionPlan
      const mainProgram = this.activeMainProgram
      if (!plan || !mainProgram)
        return
      if (plan.usesReconstruction) {
        this.reconstruction ??= new Fsr1ReconstructionPass(gl, this.videoImportY === 'sample')
        const rebuilt = this.reconstruction.render(this.videoTexture!, sourceWidth, sourceHeight, this.currentOutputWidth, this.currentOutputHeight)
        gl.bindTexture(gl.TEXTURE_2D, rebuilt)
      }
      if (!this.drawThroughSharpenTarget(gl, plan)) {
        gl.bindFramebuffer?.(gl.FRAMEBUFFER, null)
        gl.useProgram(mainProgram.program)
        gl.drawArrays(gl.TRIANGLES, 0, 3)
      }
    }
    finally { this.guard?.timer.end() }
    this.guard?.check(startedAtMs)
    this.drewToScreenThisFrame = true
    const submittedAtMs = performance.now()
    if (!capture)
      this.guard?.timer.submitted(submittedAtMs, this.frameSource.lastRenderFrame?.videoGeneration, this.frameSource.lastRenderFrame?.localSequence)
    this.drawObservation.record(this.frameSource.lastRenderFrame, capture, submittedAtMs - startedAtMs, uploadFinishedAtMs - uploadStartedAtMs, submittedAtMs - uploadFinishedAtMs, startedAtMs)
    if (!this.hasDrawnFrame) {
      this.hasDrawnFrame = true
      this.surface.setStyle({ opacity: '1' })
      this.onFrameReady?.()
    }
  }

  private uploadVideoFrame(gl: WebGL2RenderingContext, frame: VideoFrame, metadata?: ObservedVideoFrameMetadata): void {
    // 帧源的代际与序号构成身份，截图重绘可以复用同一份纹理内容。
    if (this.textureAllocated && metadata
      && metadata.videoGeneration === this.uploadedVideoGeneration
      && metadata.localSequence === this.uploadedFrameSequence) {
      this.videoTextureReuseCount++
      return
    }
    // 实机基线中 texImage2D 的 VideoFrame 导入更快，新帧沿该入口更新已有纹理。
    if (this.observedUploadEpoch !== this.contextEpoch) {
      // 每个context仅首个导入分段；后续帧保持既有上传和检查成本。
      this.observedUploadEpoch = this.contextEpoch
      const startedAtMs = performance.now()
      let importedAtMs: number | undefined
      let state: 'completed' | 'importFailed' | 'checkFailed' = 'importFailed'
      try {
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, frame)
        importedAtMs = performance.now()
        state = 'checkFailed'
        this.guard?.check(importedAtMs, true)
        state = 'completed'
      }
      finally {
        const finishedAtMs = performance.now()
        this.drawObservation.recordFirstUpload({ contextEpoch: this.contextEpoch, videoGeneration: metadata?.videoGeneration, sequence: metadata?.localSequence, startedAtMs, texImageMs: (importedAtMs ?? finishedAtMs) - startedAtMs, errorCheckMs: importedAtMs === undefined ? undefined : finishedAtMs - importedAtMs, state })
      }
    }
    else {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, frame)
      if (!this.textureAllocated)
        this.guard?.check(performance.now(), true)
    }
    this.videoTextureFullUploads++
    this.textureAllocated = true
    this.uploadedVideoGeneration = metadata?.videoGeneration
    this.uploadedFrameSequence = metadata?.localSequence
  }

  private invalidateVideoTexture(): void {
    this.textureAllocated = false
    this.uploadedVideoGeneration = undefined
    this.uploadedFrameSequence = undefined
  }

  /**
   * 输出尺寸与源尺寸不一致时，先把锐化按 1:1 渲进源尺寸 FBO，再升采样呈现。
   *
   * 单 pass 在非 1:1 采样下会让 5-tap 核落在非整数源像素上：`min/max` 窗口被双线性抹平、
   * 核也不对称，观感会随窗口尺寸漂移（同一档锐度在窗口/全屏下颗粒感不同）。
   */
  private usesSharpenTarget(): boolean {
    return this.options.sharpness > 0 && this.explicitPresentTarget
      && (this.currentOutputWidth !== this.processingWidth || this.currentOutputHeight !== this.processingHeight)
  }

  private usesReconstruction(): boolean {
    return this.srEnabled && (this.currentOutputWidth > this.currentSourceWidth || this.currentOutputHeight > this.currentSourceHeight)
  }

  private get processingWidth(): number { return this.usesReconstruction() ? this.currentOutputWidth : this.currentSourceWidth }
  private get processingHeight(): number { return this.usesReconstruction() ? this.currentOutputHeight : this.currentSourceHeight }

  private drawThroughSharpenTarget(gl: WebGL2RenderingContext, plan: FrameExecutionPlan): boolean {
    if (!plan.usesSharpenTarget || !this.activeMainProgram || !this.activePresentProgram) {
      return false
    }
    if (!this.ensureSharpenTarget(gl)) {
      return false
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.sharpenFramebuffer)
    gl.viewport(0, 0, this.currentSourceWidth, this.currentSourceHeight)
    gl.useProgram(this.activeMainProgram.program)
    gl.drawArrays(gl.TRIANGLES, 0, 3)

    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    gl.viewport(0, 0, this.currentOutputWidth, this.currentOutputHeight)
    gl.useProgram(this.activePresentProgram.program)
    gl.bindTexture(gl.TEXTURE_2D, this.sharpenTexture)
    if (plan.presentSpec?.debanding) {
      gl.activeTexture(gl.TEXTURE1)
      gl.bindTexture(gl.TEXTURE_2D, this.videoTexture)
      gl.activeTexture(gl.TEXTURE0)
    }
    gl.drawArrays(gl.TRIANGLES, 0, 3)

    return true
  }

  /** 源尺寸目标按资源变化创建；硬故障交由播放资源所有者回退。 */
  private ensureSharpenTarget(gl: WebGL2RenderingContext): boolean {
    if (typeof gl.createFramebuffer !== 'function'
      || typeof gl.framebufferTexture2D !== 'function'
      || typeof gl.checkFramebufferStatus !== 'function') {
      throw new TypeError('webgl2FramebufferUnsupported')
    }
    if (this.sharpenFramebuffer !== null
      && this.sharpenTexture !== null
      && this.sharpenTargetWidth === this.currentSourceWidth
      && this.sharpenTargetHeight === this.currentSourceHeight) {
      return true
    }
    this.releaseSharpenTarget()

    const target = createWebglColorTarget(gl, this.currentSourceWidth, this.currentSourceHeight)
    this.sharpenFramebuffer = target.framebuffer
    this.sharpenTexture = target.texture
    this.sharpenTargetWidth = target.width
    this.sharpenTargetHeight = target.height
    this.sharpenTargetPrecision = target.precision
    this.sharpenTargetAllocatedBytes = target.allocatedBytes
    this.guard?.check(performance.now(), true)
    if (this.videoTexture !== null) {
      gl.bindTexture(gl.TEXTURE_2D, this.videoTexture)
    }
    return true
  }

  private releaseSharpenTarget(): void {
    const gl = this.gl
    if (gl === null) {
      this.sharpenFramebuffer = null
      this.sharpenTexture = null
      this.sharpenTargetWidth = 0
      this.sharpenTargetHeight = 0
      this.sharpenTargetPrecision = undefined
      this.sharpenTargetAllocatedBytes = 0
      return
    }
    this.deleteFramebuffer(gl, this.sharpenFramebuffer)
    this.deleteTexture(gl, this.sharpenTexture)
    this.sharpenFramebuffer = null
    this.sharpenTexture = null
    this.sharpenTargetWidth = 0
    this.sharpenTargetHeight = 0
    this.sharpenTargetPrecision = undefined
    this.sharpenTargetAllocatedBytes = 0
  }

  private deleteFramebuffer(gl: WebGL2RenderingContext, framebuffer: WebGLFramebuffer | null): void {
    if (framebuffer !== null && typeof gl.deleteFramebuffer === 'function') {
      gl.deleteFramebuffer(framebuffer)
    }
  }

  private deleteTexture(gl: WebGL2RenderingContext, texture: WebGLTexture | null): void {
    if (texture !== null && typeof gl.deleteTexture === 'function') {
      gl.deleteTexture(texture)
    }
  }

  private releaseGl(): void {
    this.captureReadbackAbort?.abort()
    this.captureReadbackAbort = undefined
    this.frameCaptures.cancel()
    this.reconstruction?.dispose()
    this.reconstruction = undefined
    this.releaseSharpenTarget()
    this.programCache?.dispose()
    this.programCache = undefined
    this.activeMainProgram = undefined
    this.activePresentProgram = undefined
    this.executionPlan = undefined
    this.uniformOptions = undefined
    const gl = this.gl
    if (gl) {
      this.deleteTexture(gl, this.videoTexture)
    }
    this.videoTexture = this.gl = null
    this.contextAttributes = null
    this.guard?.timer.dispose()
    this.guard = undefined
    this.invalidateVideoTexture()
  }

  override destroy(): void {
    this.stopPresentationLoop()
    this.frameCaptures.cancel()
    this.cancelCaptureDraw()
    if (this.contextListenersBound) {
      this.canvas.removeEventListener('webglcontextlost', this.onContextLost as EventListener)
      this.canvas.removeEventListener('webglcontextrestored', this.onContextRestored as EventListener)
      this.contextListenersBound = false
    }
    const gl = this.gl
    try {
      this.releaseGl()
    }
    finally {
      releaseWebglContext(gl)
      super.destroy()
    }
  }
}
