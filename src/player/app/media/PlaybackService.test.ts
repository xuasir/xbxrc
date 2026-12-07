import type { PlayerEvents } from '../../api/events'
import type { RendererRuntimeConfig } from '../../domain/media'
import type { InputService } from '../input/InputService'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { TypedEventEmitter } from '../../api/events'
import { deriveRendererAttachSpec } from '../../domain/media'
import { PlaybackService } from './PlaybackService'

const mocks = vi.hoisted(() => ({ resources: [] as Array<{
  kind: string
  config: RendererRuntimeConfig
  attach: ReturnType<typeof vi.fn>
  update: ReturnType<typeof vi.fn>
  destroy: ReturnType<typeof vi.fn>
  captureRenderedFrame: ReturnType<typeof vi.fn>
  snapshotDiagnostics: ReturnType<typeof vi.fn>
  snapshotResources: ReturnType<typeof vi.fn>
}> }))
vi.mock('../../infra/render/Renderers', () => {
  const make = (kind: string) => class {
    constructor(config: RendererRuntimeConfig) {
      const resource = { kind, config, attach: vi.fn(), update: vi.fn(), destroy: vi.fn(), captureRenderedFrame: vi.fn(async () => null), snapshotDiagnostics: vi.fn(() => ({ evidence: 'domLayout', screenPresentState: 'unavailable', kind })), snapshotResources: vi.fn(() => ({ gpuObjects: 0, frameRequests: 0, animationCallbacks: 0, captureWaiters: 0, domNodes: 0 })) }
      mocks.resources.push(resource)
      return resource
    }
  }
  return { NativeVideoRenderer: make('video'), WebGL2VideoRenderer: make('webgl2'), SuperResolutionWebGL2Renderer: make('webgl2_sr') }
})

class Video extends EventTarget {
  style: Record<string, unknown> = {}
  dataset: Record<string, string> = {}
  videoWidth = 1920
  videoHeight = 1080
  currentTime = 0
  srcObject: unknown = null
  autoplay = false
  muted = false
  playsInline = false
  play = vi.fn(async () => {})
  pause = vi.fn()
  remove = vi.fn()
  callback?: VideoFrameRequestCallback
  requestVideoFrameCallback = vi.fn((callback: VideoFrameRequestCallback) => {
    this.callback = callback
    return 1
  })

  cancelVideoFrameCallback = vi.fn()
  frame(atMs: number, data: Partial<VideoFrameCallbackMetadata>): void {
    const callback = this.callback
    this.callback = undefined
    callback?.(atMs, data as VideoFrameCallbackMetadata)
  }
}

const config: RendererRuntimeConfig = { enabled: true, pipelineType: 'video', mode: 'native', processing: 'usm', processingMode: 'quality', sharpness: 1, targetFps: 60, format: 'Contain', brightness: 100, contrast: 100, saturation: 100 }
async function flush(): Promise<void> {
  for (let i = 0; i < 8; i++) await Promise.resolve()
}
function fixture(fallback = false, configureVideo?: (video: Video) => void) {
  mocks.resources.length = 0
  const elements: Video[] = []
  const page = Object.assign(new EventTarget(), { hidden: false, visibilityState: 'visible', createElement: () => {
    const video = new Video()
    if (fallback)
      Object.assign(video, { requestVideoFrameCallback: undefined })
    configureVideo?.(video)
    elements.push(video)
    return video
  } })
  vi.stubGlobal('document', page)
  const emitter = new TypedEventEmitter<PlayerEvents>()
  const input = { addProcessedFrame: vi.fn(), observeFrameFeedbackAvailability: vi.fn() }
  const service = new PlaybackService(() => ({ appendChild: vi.fn() } as unknown as HTMLElement), input as unknown as InputService, emitter, config, deriveRendererAttachSpec(config))
  const stream = {} as MediaStream
  const setHidden = (hidden: boolean) => {
    page.hidden = hidden
    page.visibilityState = hidden ? 'hidden' : 'visible'
    page.dispatchEvent(new Event('visibilitychange'))
  }
  return { elements, emitter, service, input, stream, page, setHidden }
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('video playback visibility interruptions', () => {
  it('defers hidden startup and resumes the same video once when it becomes visible', async () => {
    const { service, stream, elements, emitter, setHidden } = fixture()
    const resources = vi.fn()
    const errors = vi.fn()
    emitter.on('media.resourcesObserved', resources)
    emitter.on('error', errors)
    setHidden(true)
    service.attachVideoStream(stream)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(0)
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'videoPlaybackDeferred' }))
    setHidden(false)
    setHidden(false)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(1)
    expect(elements).toHaveLength(1)
    expect(mocks.resources).toHaveLength(1)
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'videoPlaybackResumed', resources: expect.objectContaining({ videoPlayback: expect.objectContaining({ source: 'video.play', operation: 'foreground', visibility: 'visible' }) }) }))
    expect(errors).toHaveBeenCalledTimes(0)
    service.destroy()
  })

  it('keeps a background-aborted play local and resumes without replacing its media or renderer', async () => {
    let reject!: (error: unknown) => void
    const { service, stream, elements, emitter, setHidden } = fixture(false, video => video.play.mockReturnValueOnce(new Promise<void>((_resolve, fail) => {
      reject = fail
    })))
    const resources = vi.fn()
    const errors = vi.fn()
    emitter.on('media.resourcesObserved', resources)
    emitter.on('error', errors)
    service.attachVideoStream(stream)
    await flush()
    setHidden(true)
    reject(new DOMException('The operation was aborted.', 'AbortError'))
    await flush()
    expect(errors).toHaveBeenCalledTimes(0)
    expect(elements[0]!.play).toHaveBeenCalledTimes(1)
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'videoPlaybackInterrupted', resources: expect.objectContaining({ videoPlayback: expect.objectContaining({ visibility: 'hidden', error: { name: 'AbortError', message: 'The operation was aborted.' } }) }) }))
    setHidden(false)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(2)
    expect(elements[0]!.srcObject).toBe(stream)
    expect(mocks.resources).toHaveLength(1)
    expect(mocks.resources[0]!.destroy).toHaveBeenCalledTimes(0)
    service.destroy()
  })

  it('resumes a late background rejection after visibility has already returned and coalesces pending requests', async () => {
    let reject!: (error: unknown) => void
    const { service, stream, elements, emitter, setHidden } = fixture(false, video => video.play.mockReturnValueOnce(new Promise<void>((_resolve, fail) => {
      reject = fail
    })))
    const errors = vi.fn()
    emitter.on('error', errors)
    service.attachVideoStream(stream)
    await flush()
    setHidden(true)
    setHidden(false)
    setHidden(false)
    expect(elements[0]!.play).toHaveBeenCalledTimes(1)
    reject(new DOMException('The operation was aborted.', 'AbortError'))
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(2)
    expect(errors).toHaveBeenCalledTimes(0)
    service.destroy()
  })

  it('preserves an AbortError with unchanged visibility as a terminal playback error', async () => {
    const failure = new DOMException('The operation was aborted.', 'AbortError')
    const { service, stream, elements, emitter, setHidden } = fixture(false, video => video.play.mockRejectedValue(failure))
    const errors = vi.fn()
    const resources = vi.fn()
    emitter.on('error', errors)
    emitter.on('media.resourcesObserved', resources)
    service.attachVideoStream(stream)
    await flush()
    expect(errors).toHaveBeenCalledExactlyOnceWith({ error: failure })
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'videoPlaybackFailed', resources: expect.objectContaining({ videoPlayback: expect.objectContaining({ source: 'video.play', visibility: 'visible' }) }) }))
    setHidden(true)
    setHidden(false)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(1)
    service.destroy()
  })

  it('preserves autoplay permission failures across a background transition', async () => {
    let reject!: (error: unknown) => void
    const { service, stream, emitter, setHidden } = fixture(false, video => video.play.mockReturnValueOnce(new Promise<void>((_resolve, fail) => {
      reject = fail
    })))
    const failure = new DOMException('Autoplay requires a user gesture.', 'NotAllowedError')
    const errors = vi.fn()
    emitter.on('error', errors)
    service.attachVideoStream(stream)
    await flush()
    setHidden(true)
    reject(failure)
    await flush()
    expect(errors).toHaveBeenCalledExactlyOnceWith({ error: failure })
    service.destroy()
  })

  it('terminates a failed foreground retry after the visibility interruption', async () => {
    let reject!: (error: unknown) => void
    const failure = new DOMException('The operation was aborted.', 'AbortError')
    const { service, stream, elements, emitter, setHidden } = fixture(false, video => video.play.mockReturnValueOnce(new Promise<void>((_resolve, fail) => {
      reject = fail
    })).mockRejectedValue(failure))
    const errors = vi.fn()
    emitter.on('error', errors)
    service.attachVideoStream(stream)
    await flush()
    setHidden(true)
    reject(failure)
    await flush()
    setHidden(false)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(2)
    expect(errors).toHaveBeenCalledExactlyOnceWith({ error: failure })
    service.destroy()
  })

  it.each(['rebuild', 'stop'])('releases visibility listeners and discards old play results after %s', async (action) => {
    let reject!: (error: unknown) => void
    let first = true
    const { service, stream, elements, emitter, setHidden, page } = fixture(false, (video) => {
      if (first)
        video.play.mockReturnValueOnce(new Promise<void>((_resolve, fail) => { reject = fail }))
      first = false
    })
    const remove = vi.spyOn(page, 'removeEventListener')
    const errors = vi.fn()
    emitter.on('error', errors)
    service.attachVideoStream(stream)
    await flush()
    setHidden(true)
    if (action === 'rebuild')
      service.rebuildVideoPlayback()
    else service.destroy()
    reject(new DOMException('The operation was aborted.', 'AbortError'))
    await flush()
    setHidden(false)
    await flush()
    expect(elements[0]!.play).toHaveBeenCalledTimes(1)
    expect(remove).toHaveBeenCalledWith('visibilitychange', expect.any(Function))
    expect(errors).toHaveBeenCalledTimes(0)
    if (action === 'rebuild')
      expect(elements[1]!.play).toHaveBeenCalledTimes(1)
    service.destroy()
    expect(remove.mock.calls.filter(call => call[0] === 'visibilitychange')).toHaveLength(elements.length)
  })

  it('reports synchronous play failures with the same operation provenance', async () => {
    const failure = new Error('videoPlaybackUnavailable')
    const { service, stream, emitter } = fixture(false, video => video.play.mockImplementation(() => {
      throw failure
    }))
    const errors = vi.fn()
    const resources = vi.fn()
    emitter.on('error', errors)
    emitter.on('media.resourcesObserved', resources)
    service.attachVideoStream(stream)
    await flush()
    expect(errors).toHaveBeenCalledExactlyOnceWith({ error: failure })
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'videoPlaybackFailed', resources: expect.objectContaining({ videoPlayback: expect.objectContaining({ source: 'video.play', operation: 'attach' }) }) }))
    service.destroy()
  })
})

describe('playback resource ownership', () => {
  it('rebuilds a failed Worker renderer on Main with the same SR and color intent', async () => {
    const { service, stream } = fixture()
    const sr = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const, superResolutionEnabled: true, sharpness: 3, brightness: 105, saturation: 110 }
    service.updateRendererState(sr, deriveRendererAttachSpec(sr))
    service.attachVideoStream(stream)
    await flush()
    const worker = mocks.resources[0]!
    worker.config.rendererFrameReadyNotifier?.()
    worker.config.rendererRuntimeFailureNotifier?.('renderWorker:workerError')
    await flush()
    const fallback = mocks.resources[1]!
    expect(fallback.kind).toBe('webgl2_sr')
    expect(fallback.config).toMatchObject({ renderExecution: 'main', sharpness: 3, brightness: 105, saturation: 110, superResolutionEnabled: true })
    expect(worker.destroy).toHaveBeenCalledTimes(1)
    fallback.config.rendererFrameReadyNotifier?.()
    expect(service.snapshotRendererObservation()?.generation).toBe(2)
    service.destroy()
  })
  it('separates attach call, asynchronous readiness and previous release using owned generation clocks', async () => {
    const { service, stream } = fixture()
    let now = 100
    vi.spyOn(performance, 'now').mockImplementation(() => now)
    service.attachVideoStream(stream)
    await flush()
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    now = 200
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    let done!: () => void
    const pending = mocks.resources[1]!
    pending.attach.mockImplementation(() => {
      now += 40
      return new Promise<void>((resolve) => {
        done = resolve
      })
    })
    await flush()
    expect(service.snapshotResources().renderers[1]?.lifecycle).toMatchObject({ requestedAtMs: 200, attachStartedAtMs: 200, attachCallReturnedAtMs: 240 })
    now = 300
    done()
    await flush()
    expect(service.snapshotResources().renderers[1]?.lifecycle.attachCompletedAtMs).toBe(300)
    mocks.resources[0]!.destroy.mockImplementation(() => {
      now += 7
    })
    now = 400
    pending.config.rendererFrameReadyNotifier?.()
    const snapshot = service.snapshotRendererObservation()!
    expect(snapshot.lifecycle).toMatchObject({ frameReadyAtMs: 400, commitStartedAtMs: 400, previousReleasedAtMs: 407, committedAtMs: 407 })
    snapshot.lifecycle!.requestedAtMs = -1
    expect(service.snapshotRendererObservation()!.lifecycle!.requestedAtMs).toBe(200)
    service.destroy()
  })

  it('starts the canvas first-frame deadline after usable media and preserves hard failure handling before media', async () => {
    vi.useFakeTimers()
    const { service, stream, elements, emitter } = fixture()
    const resources = vi.fn()
    emitter.on('media.resourcesObserved', resources)
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    service.attachVideoStream(stream)
    await flush()
    await vi.advanceTimersByTimeAsync(10000)
    expect(mocks.resources).toHaveLength(1)
    expect(service.snapshotResources().readyTimers).toBe(0)
    elements[0]!.frame(10000, { presentedFrames: 1, mediaTime: 0 })
    expect(service.snapshotResources().readyTimers).toBe(1)
    await vi.advanceTimersByTimeAsync(4999)
    expect(mocks.resources).toHaveLength(1)
    await vi.advanceTimersByTimeAsync(1)
    expect(mocks.resources.at(-1)?.kind).toBe('video')
    expect(resources).toHaveBeenCalledWith(expect.objectContaining({ reason: 'rendererFailed', resources: expect.objectContaining({ failedRenderer: { generation: 1, kind: 'webgl2', reason: 'rendererFirstFrameTimeout' } }) }))
    service.destroy()
  })

  it('attributes diagnostic surfaces to committed and pending renderer generations through handoff and stop', async () => {
    const { service, stream } = fixture()
    service.attachVideoStream(stream)
    await flush()
    expect(mocks.resources[0]!.snapshotDiagnostics).not.toHaveBeenCalled()
    service.snapshotRendererObservation()
    service.snapshotResources()
    expect(mocks.resources[0]!.snapshotDiagnostics).not.toHaveBeenCalled()
    expect(service.snapshotDiagnostics()).toMatchObject({ rendererGeneration: 1, rendererKind: 'video', frameIdentity: { videoGeneration: expect.any(Number) }, surface: { kind: 'video' } })
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    await flush()
    expect(service.snapshotDiagnostics()).toMatchObject({ rendererGeneration: 1, rendererKind: 'video', pendingRenderer: { generation: 2, kind: 'webgl2', ready: false, surface: { kind: 'webgl2' } } })
    mocks.resources[1]!.config.rendererFrameReadyNotifier?.()
    const committed = service.snapshotDiagnostics()
    expect(committed).toMatchObject({ rendererGeneration: 2, rendererKind: 'webgl2', surface: { kind: 'webgl2' } })
    expect(committed.pendingRenderer).toBeUndefined()
    service.destroy()
    expect(service.snapshotDiagnostics()).toMatchObject({ rendererGeneration: undefined, frameIdentity: undefined, surface: undefined, pendingRenderer: undefined })
  })

  it('samples each renderer once per resource snapshot and keeps all current facts aligned', async () => {
    const { service, stream } = fixture()
    service.attachVideoStream(stream)
    await flush()
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    await flush()
    const current = mocks.resources[0]!
    const pending = mocks.resources[1]!
    let count = 0
    current.snapshotResources.mockImplementation(() => ({ gpuObjects: 0, frameRequests: 0, animationCallbacks: 0, captureWaiters: 0, domNodes: 0, realtimeDrawCount: ++count, superResolutionActive: true }))
    current.snapshotResources.mockClear()
    pending.snapshotResources.mockClear()
    for (const expected of [1, 2]) {
      const snapshot = service.snapshotResources()
      expect(snapshot.rendererObservation?.resources.realtimeDrawCount).toBe(expected)
      expect(snapshot.renderers[0]?.realtimeDrawCount).toBe(expected)
      expect(snapshot.actualSuperResolutionActive).toBe(true)
      expect(current.snapshotResources).toHaveBeenCalledTimes(expected)
      expect(pending.snapshotResources).toHaveBeenCalledTimes(expected)
    }
    service.destroy()
  })

  it('retains a newer pending renderer when the current pipeline fails during handoff', async () => {
    const { service, stream } = fixture()
    service.attachVideoStream(stream)
    await flush()
    const current = mocks.resources[0]!
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    await flush()
    const pending = mocks.resources[1]!
    current.config.rendererRuntimeFailureNotifier?.('currentFailed')
    expect(pending.destroy).not.toHaveBeenCalled()
    expect(mocks.resources).toHaveLength(2)
    pending.config.rendererFrameReadyNotifier?.()
    service.destroy()
    expect(pending.destroy).toHaveBeenCalledTimes(1)
  })
  it('keeps the current renderer through candidate attach and transfers only after its first frame', async () => {
    const { service, stream } = fixture()
    service.attachVideoStream(stream)
    await flush()
    const current = mocks.resources[0]!
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    await flush()
    const candidate = mocks.resources[1]!
    expect(current.destroy).not.toHaveBeenCalled()
    candidate.config.rendererFrameReadyNotifier?.()
    expect(current.destroy).toHaveBeenCalledTimes(1)
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    expect(candidate.update).not.toHaveBeenCalled()
    service.updateRendererConfig({ targetFps: 0, brightness: 120 })
    expect(candidate.update).toHaveBeenCalledWith(expect.objectContaining({ targetFps: 0, brightness: 120 }))
    service.destroy()
    expect(candidate.destroy).toHaveBeenCalledTimes(1)
    expect(service.snapshotResources()).toMatchObject({ videoElements: 0, audioElements: 0, currentRenderers: 0, pendingRenderers: 0, nativeFrameCallbacks: 0, frameRequests: 0, renderers: [] })
  })

  it('disposes late candidates and ignores old video dimensions and autoplay errors after rebuild/stop', async () => {
    const { service, stream, elements, emitter } = fixture()
    const size = vi.fn()
    const error = vi.fn()
    emitter.on('media.videoReady', size)
    emitter.on('error', error)
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    service.attachVideoStream(stream)
    let resolve!: () => void
    mocks.resources[0]!.attach.mockReturnValue(new Promise<void>((done) => {
      resolve = done
    }))
    await flush()
    const old = elements[0]!
    const lateFrame = old.callback!
    expect(service.rebuildVideoPlayback()).toBe(true)
    service.destroy()
    resolve()
    mocks.resources[0]!.config.rendererFrameReadyNotifier?.()
    lateFrame(100, {} as VideoFrameCallbackMetadata)
    old.dispatchEvent(new Event('resize'))
    await flush()
    expect(old.srcObject).toBeNull()
    expect(size).not.toHaveBeenCalled()
    expect(error).not.toHaveBeenCalled()
    expect(service.rebuildVideoPlayback()).toBe(false)
    expect(mocks.resources.every(resource => resource.destroy.mock.calls.length > 0)).toBe(true)
  })

  it('uses the same owned fallback chain for SR and standard WebGL hard failures and preserves explicit retry', async () => {
    const { service, stream, emitter } = fixture()
    const fallback = vi.fn()
    emitter.on('media.superResolutionFallback', fallback)
    const sr = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const, superResolutionEnabled: true, sharpness: 3, sharpenStrength: 60, saturation: 105, brightness: 102 }
    service.updateRendererState(sr, deriveRendererAttachSpec(sr))
    service.attachVideoStream(stream)
    await flush()
    mocks.resources[0]!.config.rendererRuntimeFailureNotifier?.('srContextLost')
    await flush()
    expect(mocks.resources[1]?.kind).toBe('video')
    expect(mocks.resources[1]?.config.sharpness).toBe(0)
    expect(mocks.resources[1]?.config.sharpenStrength).toBe(0)
    expect(mocks.resources[1]?.config).toMatchObject({ saturation: 100, brightness: 100, superResolutionEnabled: false })
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', actualFallbackReason: 'failed' })
    expect(fallback).toHaveBeenCalledWith({ reason: 'srContextLost' })
    service.retryRendering()
    service.retryRendering()
    expect(mocks.resources).toHaveLength(3)
    await flush()
    expect(mocks.resources.at(-1)?.kind).toBe('webgl2_sr')
    expect(mocks.resources.at(-1)?.config).toMatchObject({ sharpness: 3, sharpenStrength: 60, saturation: 105, brightness: 102, superResolutionEnabled: true })
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', pendingRenderers: 1 })
    expect(mocks.resources[1]?.destroy).not.toHaveBeenCalled()
    mocks.resources[2]!.config.rendererFrameReadyNotifier?.()
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'webgl2_sr', pendingRenderers: 0, actualFallbackReason: undefined })
    expect(mocks.resources[1]?.destroy).toHaveBeenCalledOnce()
    service.destroy()
  })

  it('bounds first-frame handoff and pauses its deadline while the display is hidden', async () => {
    vi.useFakeTimers()
    const { service, stream, elements } = fixture()
    service.attachVideoStream(stream)
    await flush()
    const old = mocks.resources[0]!
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    await flush()
    service.updateRendererConfig({ targetFps: 0 })
    expect(service.snapshotResources().readyTimers).toBe(0)
    expect(old.update).toHaveBeenCalledWith({ targetFps: 0 })
    await vi.advanceTimersByTimeAsync(10000)
    expect(mocks.resources).toHaveLength(2)
    elements[0]!.frame(10000, { presentedFrames: 1, mediaTime: 0 })
    service.updateRendererConfig({ targetFps: 60 })
    await vi.advanceTimersByTimeAsync(5000)
    expect(mocks.resources.at(-1)?.kind).toBe('video')
    expect(service.snapshotResources().pendingRenderers).toBe(0)
    service.destroy()
    expect(service.snapshotResources().readyTimers).toBe(0)
  })

  it('reports committed sharpening updates and falls straight back to default rendering on a standard failure', async () => {
    const { service, stream, emitter } = fixture()
    const updates = vi.fn()
    const srFallback = vi.fn()
    emitter.on('media.resourcesObserved', updates)
    emitter.on('media.superResolutionFallback', srFallback)
    const sharp = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const, sharpness: 3, sharpenStrength: 60 }
    service.updateRendererState(sharp, deriveRendererAttachSpec(sharp))
    service.attachVideoStream(stream)
    await flush()
    mocks.resources[0]!.config.rendererFrameReadyNotifier?.()
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'webgl2', actualSharpness: 3 })
    const soft = { ...sharp, sharpness: 1, sharpenStrength: 20 }
    service.updateRendererState(soft, deriveRendererAttachSpec(soft))
    expect(updates).toHaveBeenCalledWith(expect.objectContaining({ reason: 'rendererUpdated', resources: expect.objectContaining({ actualSharpness: 1, pendingRenderers: 0 }) }))
    mocks.resources[0]!.config.rendererRuntimeFailureNotifier?.('webgl2ContextLost')
    await flush()
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', actualSharpness: 0, actualFallbackReason: 'failed' })
    expect(srFallback).not.toHaveBeenCalled()
    service.updateRendererState(config, deriveRendererAttachSpec(config))
    expect(service.snapshotResources().actualFallbackReason).toBeUndefined()
    service.destroy()
  })

  it('uses native video immediately when source-sized GPU allocation is unavailable', async () => {
    const { service, stream } = fixture()
    const next = { ...config, pipelineType: 'webgl2' as const, mode: 'webgl2' as const, superResolutionEnabled: true }
    service.updateRendererState(next, deriveRendererAttachSpec(next))
    service.attachVideoStream(stream)
    await flush()
    mocks.resources[0]?.config.rendererRuntimeFailureNotifier?.('sourceOrOutputExceedsGpuLimit')
    await flush()
    expect(mocks.resources.at(-1)?.kind).toBe('video')
    expect(service.snapshotRendererObservation()).toMatchObject({ sourceWidth: 1920, sourceHeight: 1080, kind: 'video' })
    service.destroy()
  })
})

describe('owned frame observations', () => {
  it('prefers paired RTP cadence over a distorted media clock and rejects duplicate/reset counters', () => {
    const { service, emitter, elements, stream } = fixture()
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    const video = elements[0]!
    video.frame(1000, { mediaTime: 0, presentedFrames: 1, rtpTimestamp: 90000 })
    video.frame(1017, { mediaTime: 1 / 104, presentedFrames: 2, rtpTimestamp: 91500 })
    expect(frame.mock.calls[1]![0]).toMatchObject({ sourceFpsEstimate: 60, sourceFpsClock: 'rtpTimestamp' })
    video.frame(1034, { mediaTime: 2 / 104, presentedFrames: 2, rtpTimestamp: 91500 })
    expect(frame.mock.calls[2]![0]).toMatchObject({ sourceFpsEstimate: undefined, sourceFpsUnavailableReason: 'nativeCounterUnchanged' })
    video.frame(1050, { mediaTime: 0, presentedFrames: 0, rtpTimestamp: 0 })
    expect(frame.mock.calls[3]![0]).toMatchObject({ sourceFpsEstimate: undefined, sourceFpsUnavailableReason: 'nativeCounterReset' })
    video.frame(1067, { mediaTime: 1 / 60, presentedFrames: 1, rtpTimestamp: 1500 })
    expect(frame.mock.calls[4]![0]).toMatchObject({ sourceFpsEstimate: 60, sourceFpsClock: 'rtpTimestamp' })
    service.destroy()
  })

  it('keeps compatibility progression observable without using it as native source cadence', () => {
    const { service, emitter, elements, stream } = fixture(true)
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    const now = vi.spyOn(performance, 'now').mockReturnValue(1000)
    elements[0]!.currentTime = 1
    elements[0]!.dispatchEvent(new Event('timeupdate'))
    now.mockReturnValue(1017)
    elements[0]!.currentTime += 1 / 60
    elements[0]!.dispatchEvent(new Event('timeupdate'))
    expect(frame.mock.calls[1]![0]).toMatchObject({ trackingSource: 'timeupdate', newFrame: true, sourceFpsEstimate: undefined, sourceFpsUnavailableReason: 'nonNativeObservation' })
    service.destroy()
  })

  it('shares polled frames with presentation facts while retaining original RTP metadata and source fps', () => {
    const rafs = new Map<number, FrameRequestCallback>()
    let nextId = 0
    vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => {
      const id = ++nextId
      rafs.set(id, callback)
      return id
    })
    vi.stubGlobal('cancelAnimationFrame', (id: number) => rafs.delete(id))
    const { service, emitter, elements, stream, input } = fixture()
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    const video = elements[0]!
    let count = 0
    Object.assign(video, { getVideoPlaybackQuality: () => ({ totalVideoFrames: count, droppedVideoFrames: 0 }) })
    const poll = (at: number) => {
      for (const [id, callback] of [...rafs]) {
        rafs.delete(id)
        callback(at)
      }
    }
    poll(0)
    count = 1
    video.frame(1000, { mediaTime: 1 / 60, presentedFrames: 1, rtpTimestamp: 90000, receiveTime: 980 })
    count = 2
    poll(1017)
    expect(input.addProcessedFrame).toHaveBeenCalledTimes(1)
    expect(frame.mock.calls[1]?.[0]).toMatchObject({ trackingSource: 'animationFrame', newFrame: true, presentedFramesDelta: 1, sourceFpsUnavailableReason: 'mediaTimeMissing' })
    count = 4
    video.frame(1050, { mediaTime: 4 / 60, presentedFrames: 4, rtpTimestamp: 94500, receiveTime: 1030 })
    expect(frame.mock.calls[2]?.[0].sourceFpsEstimate).toBeCloseTo(60)
    expect(frame.mock.calls[2]?.[0].presentedFramesDelta).toBe(2)
    expect(input.addProcessedFrame).toHaveBeenLastCalledWith(expect.objectContaining({ serverDataKey: 94500, firstFramePacketArrivalTimeMs: 1030 }))
    video.frame(1051, { mediaTime: 4 / 60, presentedFrames: 4, rtpTimestamp: 94500 })
    expect(frame.mock.calls[3]?.[0]).toMatchObject({ newFrame: false, presentedFramesDelta: 0 })
    service.destroy()
    expect(rafs.size).toBe(0)
    expect(service.snapshotResources()).toMatchObject({ animationCallbacks: 0, frameRequests: 0, nativeFrameCallbacks: 0 })
  })

  it('reports batched frame advancement, zero mediaTime and source fps from the actual playback path', () => {
    const { service, emitter, elements, stream, input } = fixture()
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    elements[0]!.frame(1000, { mediaTime: 0, presentedFrames: 0, expectedDisplayTime: 1007 })
    elements[0]!.frame(1140, { mediaTime: 2 / 30, presentedFrames: 2, expectedDisplayTime: 1152 })
    expect(frame.mock.calls[1]?.[0]).toMatchObject({ presentedFramesDelta: 2, callbackIntervalMs: 140, expectedDisplayLeadMs: 12, droppedLike: true, newFrame: true, localSequence: 2 })
    expect(frame.mock.calls[1]?.[0].sourceFpsEstimate).toBeCloseTo(30)
    expect(input.addProcessedFrame).toHaveBeenCalledTimes(2)
    service.destroy()
  })

  it('uses the RTP clock through zero mediaTime and 32-bit rollover', () => {
    const { service, emitter, elements, stream } = fixture()
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    elements[0]!.frame(1000, { mediaTime: 0, presentedFrames: 1, rtpTimestamp: 0xFFFFFF00 })
    elements[0]!.frame(1033, { mediaTime: 0, presentedFrames: 2, rtpTimestamp: (0xFFFFFF00 + 3000) >>> 0 })
    expect(frame.mock.calls[1]?.[0]).toMatchObject({ sourceFpsEstimate: 30, sourceFpsClock: 'rtpTimestamp', newFrame: true })
    elements[0]!.frame(1100, { mediaTime: 0, presentedFrames: 4, rtpTimestamp: (0xFFFFFF00 + 9000) >>> 0 })
    expect(frame.mock.calls[2]?.[0].sourceFpsEstimate).toBeCloseTo(30)
    elements[0]!.frame(1133, { mediaTime: 0, presentedFrames: 5 })
    elements[0]!.frame(1166, { mediaTime: 0, presentedFrames: 6, rtpTimestamp: (0xFFFFFF00 + 15000) >>> 0 })
    expect(frame.mock.calls[4]?.[0].sourceFpsEstimate).toBeUndefined()
    elements[0]!.frame(1199, { mediaTime: 0, presentedFrames: 7, rtpTimestamp: (0xFFFFFF00 + 18000) >>> 0 })
    expect(frame.mock.calls[5]?.[0]).toMatchObject({ sourceFpsEstimate: 30, sourceFpsClock: 'rtpTimestamp' })
    service.destroy()
  })

  it('preserves missing mediaTime diagnostics and recognizes duplicate frame counters', () => {
    const { service, emitter, elements, stream } = fixture()
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    service.attachVideoStream(stream)
    elements[0]!.frame(1000, { presentedFrames: 1 })
    elements[0]!.frame(1040, { presentedFrames: 1 })
    expect(frame.mock.calls[1]?.[0]).toMatchObject({ sourceFpsUnavailableReason: 'mediaTimeMissing', newFrame: false, presentedFramesDelta: 0 })
    service.destroy()
  })

  it('keeps timeupdate compatibility while tracking only actual playback advancement', () => {
    const { service, emitter, elements, stream } = fixture(true)
    const frame = vi.fn()
    emitter.on('media.videoFramePresented', frame)
    const now = vi.spyOn(performance, 'now').mockReturnValue(1000)
    service.attachVideoStream(stream)
    elements[0]!.currentTime = 1
    elements[0]!.dispatchEvent(new Event('timeupdate'))
    now.mockReturnValue(1130)
    elements[0]!.currentTime = 2
    elements[0]!.dispatchEvent(new Event('timeupdate'))
    expect(frame.mock.calls[1]?.[0]).toMatchObject({ trackingSource: 'timeupdate', callbackIntervalMs: 130, droppedLike: true, newFrame: true })
    service.destroy()
    elements[0]!.dispatchEvent(new Event('timeupdate'))
    expect(frame).toHaveBeenCalledTimes(2)
  })
})
