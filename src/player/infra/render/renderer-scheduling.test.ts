import type { PlayerEvents } from '../../api/events'
import type { InputService } from '../../app/input/InputService'
import type { RendererRuntimeConfig } from '../../domain/media'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { TypedEventEmitter } from '../../api/events'
import { PlaybackService } from '../../app/media/PlaybackService'
import { deriveRendererAttachSpec } from '../../domain/media'
import { GpuFrameTimer } from './gpu-frame-timer'
import { SuperResolutionWebGL2Renderer, WebGL2VideoRenderer } from './Renderers'
import { gpuProbe } from './video-frame-gpu.test-support'
import { getVideoFrameSource } from './video-frame-source'

const config: RendererRuntimeConfig = {
  enabled: true,
  pipelineType: 'webgl2',
  mode: 'webgl2',
  processing: 'cas',
  processingMode: 'quality',
  sharpness: 1,
  targetFps: 60,
  format: 'Contain',
  brightness: 100,
  contrast: 100,
  saturation: 100,
}

async function harness(kind: 'webgl2' | 'webgl2_sr', options: Partial<RendererRuntimeConfig> = {}, dualPass = false, counter: 'none' | 'playbackQuality' | 'webkit' = 'none', prepareProbe?: (video: HTMLVideoElement, spend: (ms: number) => void) => void, duringInit?: (renderer: WebGL2VideoRenderer | SuperResolutionWebGL2Renderer) => void) {
  let atMs = 0
  let presentedFrames = 0
  let droppedFrames = 0
  let nextId = 0
  const rafs = new Map<number, FrameRequestCallback>()
  const frames = new Map<number, VideoFrameRequestCallback>()
  vi.spyOn(performance, 'now').mockImplementation(() => atMs)
  vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => {
    const id = ++nextId
    rafs.set(id, callback)
    return id
  })
  vi.stubGlobal('cancelAnimationFrame', (id: number) => rafs.delete(id))
  const gl = {
    spend: (ms: number) => { atMs += ms },
    TEXTURE_2D: 0x0DE1,
    RGB: 0x1907,
    RGBA: 0x1908,
    UNSIGNED_BYTE: 0x1401,
    UNPACK_FLIP_Y_WEBGL: 0x9240,
    MAX_TEXTURE_SIZE: 0x0D33,
    MAX_VIEWPORT_DIMS: 0x0D3A,
    NO_ERROR: 0,
    FRAMEBUFFER_COMPLETE: 1,
    getParameter: vi.fn((p: number) => p === 0x0D3A ? new Int32Array([8192, 8192]) : 8192),
    getError: vi.fn(() => 0),
    getShaderParameter: vi.fn((_shader?: { source: string }, _parameter?: number) => true),
    getProgramParameter: vi.fn((program: { shaders: { source: string }[] }) => kind !== 'webgl2_sr' || !dualPass || !program.shaders.some(shader => shader.source.includes('void FsrMobile('))),
    getUniformLocation: vi.fn((_p: unknown, name: string) => name),
    getShaderInfoLog: vi.fn(() => ''),
    getProgramInfoLog: vi.fn(() => 'mobileUnsupported'),
    checkFramebufferStatus: vi.fn(() => 1),
    createProgram: vi.fn(() => ({ id: gl.createProgram.mock.calls.length, shaders: [] })),
    createShader: vi.fn(() => ({ source: '' })),
    createBuffer: vi.fn(() => ({})),
    createTexture: vi.fn(() => ({})),
    createFramebuffer: vi.fn(() => ({})),
    drawArrays: vi.fn(),
    texImage2D: vi.fn(),
    texSubImage2D: vi.fn(),
    uniform1i: vi.fn(),
    uniform1f: vi.fn(),
    uniform2f: vi.fn(),
    uniform4fv: vi.fn(),
    readPixels: vi.fn(),
    deleteTexture: vi.fn(),
    deleteFramebuffer: vi.fn(),
    deleteProgram: vi.fn(),
    deleteShader: vi.fn(),
    deleteBuffer: vi.fn(),
    useProgram: vi.fn(),
    bindBuffer: vi.fn(),
    bufferData: vi.fn(),
    enableVertexAttribArray: vi.fn(),
    vertexAttribPointer: vi.fn(),
    bindTexture: vi.fn(),
    pixelStorei: vi.fn(),
    texParameteri: vi.fn(),
    activeTexture: vi.fn(),
    bindFramebuffer: vi.fn(),
    framebufferTexture2D: vi.fn(),
    viewport: vi.fn(),
    shaderSource: vi.fn((shader: { source: string }, source: string) => { shader.source = source }),
    compileShader: vi.fn(),
    attachShader: vi.fn((program: { shaders: { source: string }[] }, shader: { source: string }) => { program.shaders.push(shader) }),
    linkProgram: vi.fn(),
  }
  let currentCanvas: (() => Canvas) | undefined
  class Canvas extends EventTarget {
    width = 0
    height = 0
    style: Record<string, string> = {}
    isConnected = true
    remove = vi.fn(() => { this.isConnected = false })
    getContext = vi.fn((type: string) => {
      if (type === '2d')
        return { putImageData: vi.fn() }
      currentCanvas = () => this
      return gl
    })
  }
  const canvases: Canvas[] = []
  vi.stubGlobal('document', { createElement: () => {
    const canvas = new Canvas()
    canvases.push(canvas)
    return canvas
  } })
  vi.stubGlobal('ImageData', class {})
  Object.defineProperties(gl, {
    drawingBufferWidth: { get: () => currentCanvas?.()?.width ?? 0 },
    drawingBufferHeight: { get: () => currentCanvas?.()?.height ?? 0 },
  })
  const clone = { stop: vi.fn() }
  class MockWorker {
    static instance: MockWorker
    onmessage?: (event: MessageEvent) => void
    onerror?: () => void
    postMessage = vi.fn((message: { type: string }) => {
      if (message.type === 'stop')
        this.emit({ type: 'stopped' })
    })

    terminate = vi.fn()
    constructor() { MockWorker.instance = this }
    emit(data: unknown) { this.onmessage?.({ data } as MessageEvent) }
  }
  vi.stubGlobal('Worker', MockWorker)
  const video = {
    srcObject: { getVideoTracks: () => [{ readyState: 'live', muted: true, clone: () => clone }] } as unknown as MediaStream,
    videoWidth: options.renderSourceWidth ?? 1920,
    videoHeight: options.renderSourceHeight ?? 1080,
    currentTime: 0,
    dataset: {},
    insertAdjacentElement: vi.fn(),
    requestVideoFrameCallback: vi.fn((callback: VideoFrameRequestCallback) => {
      const id = ++nextId
      frames.set(id, callback)
      return id
    }),
    cancelVideoFrameCallback: vi.fn((id: number) => frames.delete(id)),
  }
  if (counter === 'playbackQuality')
    Object.assign(video, { getVideoPlaybackQuality: () => ({ totalVideoFrames: presentedFrames + droppedFrames, droppedVideoFrames: droppedFrames }) })
  if (counter === 'webkit') {
    Object.defineProperties(video, {
      webkitDecodedFrameCount: { get: () => presentedFrames + droppedFrames },
      webkitDroppedFrameCount: { get: () => droppedFrames },
    })
  }
  prepareProbe?.(video as unknown as HTMLVideoElement, gl.spend)
  const failure = vi.fn()
  const cfg = { ...config, superResolutionOutputWidth: video.videoWidth, superResolutionOutputHeight: video.videoHeight, ...options, rendererRuntimeFailureNotifier: failure }
  const renderer = kind === 'webgl2_sr' ? new SuperResolutionWebGL2Renderer(cfg) : new WebGL2VideoRenderer(cfg)
  const attaching = renderer.attach(video as unknown as HTMLVideoElement)
  duringInit?.(renderer)
  await attaching
  MockWorker.instance?.emit({ type: 'ready' })
  let lastDecodedSequence: number | undefined
  const decodedFrames: VideoFrame[] = []
  const decoded = (at: number, sequence: number, timestamp = 0) => {
    atMs = at
    if (lastDecodedSequence === sequence)
      return
    lastDecodedSequence = sequence
    const frame = { timestamp, displayWidth: video.videoWidth, displayHeight: video.videoHeight, close: vi.fn(), copyTo: vi.fn(() => {
      throw new Error('unexpected realtime CPU pixel copy')
    }) } as unknown as VideoFrame
    decodedFrames.push(frame)
    MockWorker.instance?.emit({ type: 'frame', frame })
  }
  const supply = (sequence: number, dropped = 0) => {
    presentedFrames = sequence
    droppedFrames = dropped
  }
  const native = (at: number, sequence: number, mediaTime = sequence / 60, playbackFrames = sequence) => {
    atMs = at
    supply(playbackFrames, droppedFrames)
    for (const [id, callback] of [...frames]) {
      frames.delete(id)
      callback(at, { presentedFrames: sequence, mediaTime, rtpTimestamp: sequence * 3000 } as VideoFrameCallbackMetadata)
    }
  }
  const frame = (at: number, sequence: number, mediaTime = sequence / 60, playbackFrames = sequence) => {
    native(at, sequence, mediaTime, playbackFrames)
    decoded(at, sequence)
  }
  const raf = (at: number) => {
    atMs = at
    for (const [id, callback] of [...rafs]) {
      rafs.delete(id)
      callback(at)
    }
  }
  const run = (duration: number, sourceInterval: number, refresh: number) => {
    let sourceAt = 0
    let displayAt = 0
    let sequence = 0
    while (Math.min(sourceAt, displayAt) <= duration) {
      if (sourceAt <= displayAt) {
        frame(sourceAt, ++sequence)
        sourceAt = sequence * sourceInterval
      }
      else {
        raf(displayAt)
        displayAt += 1000 / refresh
      }
    }
    raf(duration + 1000 / refresh)
    return sequence
  }
  const runSparse = (duration: number, sourceFps: number, refresh: number) => {
    let sourceAt = 0
    let displayAt = 0
    let nativeAt = 1000 / 15
    let displaySlot = 0
    let nativeSlot = 1
    let sequence = 0
    while (Math.min(sourceAt, displayAt, nativeAt) <= duration) {
      if (sourceAt <= displayAt && sourceAt <= nativeAt) {
        supply(++sequence)
        decoded(sourceAt, sequence)
        sourceAt = sequence * 1000 / sourceFps
      }
      else if (displayAt <= nativeAt) {
        raf(displayAt)
        displayAt = ++displaySlot * 1000 / refresh
      }
      else {
        frame(nativeAt, sequence, 0)
        nativeAt = ++nativeSlot * 1000 / 15
      }
    }
    raf(duration + 1000 / refresh)
    return sequence
  }
  return { renderer, gl, video, canvases, failure, rafs, frames, frame, raf, run, supply, runSparse, native, decoded, decodedFrames, clone, worker: () => MockWorker.instance }
}

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

describe.each(['webgl2', 'webgl2_sr'] as const)('%s new-frame scheduling', (kind) => {
  it('drops pressure microbursts before video import and immediately resumes after pause', async () => {
    const h = await harness(kind, { renderAdmission: 'gpu-pressure' })
    vi.spyOn(GpuFrameTimer.prototype, 'pressureSample').mockImplementation(atMs => ({ generation: 1, sampleId: atMs < 2000 ? 1 : 2, submission: 1, requestedAtMs: atMs - 60, submittedAtMs: atMs - 60, insertedAtMs: atMs - 59, observedAtMs: atMs - 1, insertionDispatchMs: 1, pollDispatchMaxMs: 1, lowerBoundMs: 40, upperBoundMs: 59, polls: 4, outcome: 'completed' }))
    h.decoded(1000, 1, 0)
    h.decoded(2000, 2, 16667)
    h.decoded(2100, 3, 33334)
    const imports = h.gl.texImage2D.mock.calls.length
    h.decoded(2101, 4, 50001)
    expect(h.gl.texImage2D.mock.calls.length).toBe(imports)
    expect(h.renderer.snapshotResources()?.admission).toMatchObject({ mode: 'pressure', pressureDrops: 1 })
    h.renderer.update({ targetFps: 0 })
    h.renderer.update({ targetFps: 60 })
    h.decoded(2200, 5, 66668)
    expect(h.gl.texImage2D.mock.calls.length).toBe(imports + 1)
    expect(h.renderer.snapshotResources()?.admission?.mode).toBe('normal')
    h.renderer.destroy()
    expect(h.failure).toHaveBeenCalledTimes(0)
  })

  it('switches video import Y mapping synchronously and reimports the same frame for capture', async () => {
    const h = await harness(kind, { renderVideoImportY: 'sample', debanding: true })
    expect(h.gl.pixelStorei).toHaveBeenCalledWith(expect.anything(), false)
    h.decoded(20, 1, 16667)
    expect(h.renderer.snapshotResources()?.plan?.videoImportY).toBe('sample')
    h.renderer.update({ renderVideoImportY: 'upload' })
    expect(h.gl.pixelStorei).toHaveBeenLastCalledWith(expect.anything(), true)
    const capturing = h.renderer.captureRenderedFrame()
    h.raf(30)
    await capturing
    expect(h.renderer.snapshotResources()?.plan?.videoImportY).toBe('upload')
    expect(h.renderer.snapshotResources()?.videoTextureFullUploads).toBe(2)
    h.renderer.destroy()
  })

  it('requests ordinary compositing for the WebGL drawing buffer', async () => {
    const h = await harness(kind)
    expect(h.canvases[0]?.getContext).toHaveBeenCalledWith('webgl2', expect.objectContaining({ desynchronized: false }))
    h.renderer.destroy()
  })

  it('applies initialization-time FPS updates and repeated init through one request chain', async () => {
    const h = await harness(kind, {}, false, 'none', undefined, (renderer) => {
      const internal = renderer as unknown as { player?: { init: () => Promise<void> }, processor?: { init: () => Promise<void> } }
      const processor = internal.player ?? internal.processor!
      expect(processor.init()).toBe(processor.init())
      expect(() => {
        renderer.update({ targetFps: 0 })
        renderer.update({ targetFps: 60 })
        renderer.update({ brightness: 110 })
      }).not.toThrow()
    })
    const source = getVideoFrameSource(h.video as unknown as HTMLVideoElement)
    expect(source.snapshotResources().frameRequests).toBe(1)
    for (let i = 1; i <= 5; i++) {
      h.frame(i * 20, i)
      expect(source.snapshotResources().frameRequests).toBe(1)
    }
    h.renderer.destroy()
    expect(source.snapshotResources().frameRequests).toBe(0)
    expect(h.frames.size).toBe(0)
  })

  it('ignores a canceled frame callback after pause and resume', async () => {
    const h = await harness(kind)
    const source = getVideoFrameSource(h.video as unknown as HTMLVideoElement)
    const pending = (source as unknown as { pending: Map<number, { callback: (at: number) => void }> }).pending
    const late = [...pending.values()][0]!.callback
    h.renderer.update({ targetFps: 0 })
    h.renderer.update({ targetFps: 60 })
    const expected = [...pending.keys()]
    late(10)
    expect([...pending.keys()]).toEqual(expected)
    expect(source.snapshotResources().frameRequests).toBe(1)
    h.renderer.destroy()
    expect(source.snapshotResources().frameRequests).toBe(0)
  })

  it('loses the context once after terminal cleanup and isolates extension errors', async () => {
    const h = await harness(kind)
    const loseContext = vi.fn(() => {
      expect(h.renderer.snapshotResources()).toMatchObject({ frameRequests: 0, animationCallbacks: 0, captureWaiters: 0, gpuObjects: 0 })
      h.canvases[0]!.dispatchEvent(new Event('webglcontextlost', { cancelable: true }))
      throw new Error('driverCleanupFailed')
    })
    Object.assign(h.gl, { getExtension: (name: string) => name === 'WEBGL_lose_context' ? { loseContext } : null })
    expect(() => h.renderer.destroy()).not.toThrow()
    expect(loseContext).toHaveBeenCalledTimes(1)
    expect(h.failure).not.toHaveBeenCalled()
    expect(h.canvases[0]).toMatchObject({ width: 1, height: 1, isConnected: false })
    h.renderer.destroy()
    expect(loseContext).toHaveBeenCalledTimes(1)
  })

  it('submits each jittering 60fps candidate immediately with one shared source callback', async () => {
    const h = await harness(kind)
    for (let frame = 0; frame < 600; frame++) {
      const at = 100 + Math.round(frame * 1000 / 60) + [-3, 0, 3][frame % 3]!
      h.frame(at, frame + 1)
      expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: frame + 1, lastDrawSequence: frame + 1, animationCallbacks: 0 })
      expect(h.rafs.size).toBe(0)
      expect(h.frames.size).toBe(0)
    }
    expect(h.renderer.snapshotResources()).toMatchObject({ rateLimitDropCount: 0, duplicateDrawCount: 0 })
    h.renderer.destroy()
  })

  it('bounds a fresh microburst to two submissions and resumes immediately after a stall', async () => {
    const h = await harness(kind)
    h.frame(0, 1)
    h.frame(1, 2)
    h.frame(2, 3)
    h.raf(100)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, lastDrawSequence: 2, burstDropCount: 1, rateLimitDropCount: 0, animationCallbacks: 0 })
    h.frame(2000, 4)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 3, lastDrawSequence: 4 })
    h.raf(3000)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(3)
    h.renderer.destroy()
  })

  it.each([53, 60])('submits every %ifps candidate through phase drift and quantized jitter', async (sourceFps) => {
    const h = await harness(kind)
    for (let frame = 0; frame < sourceFps * 10; frame++) {
      const drift = frame >= sourceFps ? 7 + (frame % 2 ? 4 : -4) : 0
      const at = Math.round(frame * 1000 / sourceFps + drift)
      h.frame(at, frame + 1, 0)
      expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: frame + 1, lastDrawSequence: frame + 1, rateLimitDropCount: 0, animationCallbacks: 0 })
      expect(h.frames.size).toBe(0)
    }
    h.renderer.destroy()
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it('submits the adjacent native entry pairs from the device trace immediately', async () => {
    const h = await harness(kind)
    for (const [index, at] of [74675, 79416, 79432, 79916, 79932].entries()) {
      h.frame(at, index + 1, 0)
      expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: index + 1, lastDrawSequence: index + 1, rateLimitDropCount: 0 })
    }
    h.renderer.destroy()
  })

  it.each([30, 45])('maintains an explicit %ifps budget and submits the newest candidate after a stall', async (targetFps) => {
    const h = await harness(kind, { targetFps })
    for (let frame = 0; frame < 600; frame++)
      h.frame(Math.round(frame * 1000 / 60), frame + 1, 0)
    const count = h.renderer.snapshotResources()!.realtimeDrawCount!
    expect(count).toBeGreaterThanOrEqual(targetFps * 10 - 1)
    expect(count).toBeLessThanOrEqual(targetFps * 10 + 1)
    expect(h.renderer.snapshotResources()).toMatchObject({ rateLimitDropCount: 600 - count, duplicateDrawCount: 0, animationCallbacks: 0 })
    h.raf(20000)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(count)
    h.frame(20001, 601, 0)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: count + 1, lastDrawSequence: 601 })
    h.frame(20002, 602, 0)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(count + 1)
    h.renderer.destroy()
  })

  it('records submit interval and upload percentiles independently of screenshot draws', async () => {
    const h = await harness(kind)
    h.gl.texImage2D.mockImplementation(() => h.gl.spend(2))
    h.gl.texSubImage2D.mockImplementation(() => h.gl.spend(2))
    h.frame(0, 1)
    h.frame(20, 2)
    h.frame(45, 3)
    expect(h.renderer.snapshotResources()?.timing).toMatchObject({ upload: { count: 3, p95Ms: 2 }, interval: { count: 2, p95Ms: 25 } })
    expect(h.renderer.snapshotResources()?.gpuTiming?.state).toBe('unavailable')
    h.renderer.update({ targetFps: 0 })
    h.renderer.update({ targetFps: 60 })
    h.frame(2000, 4)
    h.raf(2001)
    expect(h.renderer.snapshotResources()?.timing?.interval.count).toBe(0)
    h.renderer.destroy()
  })
  it.each([false, true])('keeps sparse candidate delivery identical with diagnostic pixels / static %s', async (staticImage) => {
    const results: number[][] = []
    for (const diagnostic of [false, true]) {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      let p!: ReturnType<typeof gpuProbe>
      const h = await harness(kind, {}, false, 'playbackQuality', (video) => {
        p = gpuProbe(video)
      })
      const source = getVideoFrameSource(h.video as unknown as HTMLVideoElement)
      expect(p.canvas.getContext).not.toHaveBeenCalled()
      if (diagnostic)
        source.snapshotDiagnostics({ videoPixels: true })
      const imported: number[] = []
      let image = 0
      const observeImport = (...args: unknown[]) => {
        if (args.at(-1) === h.decodedFrames.at(-1))
          imported.push(image)
      }
      h.gl.texImage2D.mockImplementation(observeImport)
      h.gl.texSubImage2D.mockImplementation(observeImport)
      for (let slot = 0; slot < 600; slot++) {
        const at = slot * 1000 / 60
        image = slot + 1
        p.image(staticImage ? 20 : image % 255)
        const counted = Math.floor(slot / 15) * 15 + 1
        h.supply(counted)
        h.decoded(at, image)
        if ((slot + 1) % 4)
          h.frame(at, image, 0, counted)
        h.raf(at + 0.2)
        await Promise.resolve()
        h.gl.spend(1)
        vi.advanceTimersByTime(1)
      }
      expect(imported).toHaveLength(600)
      expect(new Set(imported).size).toBe(imported.length)
      expect(h.renderer.snapshotResources()).toMatchObject({ animationCallbacks: 0, duplicateDrawCount: 0, submitFailureCount: 0 })
      const pixels = source.snapshotDiagnostics().videoPixels
      expect(pixels).toMatchObject({ supplyMode: 'diagnostic', deliveredFrameCount: 0 })
      expect(pixels.readCount).toBeLessThanOrEqual(40)
      if (diagnostic)
        expect(pixels.readCount).toBeGreaterThan(0)
      else
        expect(p.canvas.getContext).not.toHaveBeenCalled()
      results.push(imported)
      h.renderer.destroy()
      expect(source.snapshotResources()).toMatchObject({ frameRequests: 0, pixelProbeCanvases: 0, pixelProbeGpuReads: 0, pixelProbeTimers: 0 })
    }
    expect(results[0]).toEqual(results[1])
  })

  it('separates completed preparation, first usable candidate and successful draw clocks', async () => {
    const h = await harness(kind)
    expect(h.renderer.snapshotResources()?.preparation).toMatchObject({ startedAtMs: 0, finishedAtMs: 0 })
    expect(h.renderer.snapshotResources()?.preparation?.firstCandidateAtMs).toBeUndefined()
    h.gl.texImage2D.mockImplementation(() => {
      h.gl.spend(2)
    })
    h.frame(100, 1)
    expect(h.renderer.snapshotResources()?.preparation).toMatchObject({ firstCandidateAtMs: 100, firstCandidateSequence: 1, firstDrawStartedAtMs: 100, firstDrawSubmittedAtMs: 102 })
    h.frame(200, 2)
    const snapshot = h.renderer.snapshotResources()!
    expect(snapshot.preparation?.firstDrawSubmittedAtMs).toBe(102)
    snapshot.preparation!.firstCandidateAtMs = -1
    expect(h.renderer.snapshotResources()?.preparation?.firstCandidateAtMs).toBe(100)
    h.renderer.destroy()
  })

  it('cancels initialization through the renderer chain while pixel resources stay idle', async () => {
    let p!: ReturnType<typeof gpuProbe>
    const h = await harness(kind, {}, false, 'playbackQuality', (video) => {
      p = gpuProbe(video)
    }, renderer => renderer.destroy())
    expect(p.canvas.getContext).not.toHaveBeenCalled()
    expect(getVideoFrameSource(h.video as unknown as HTMLVideoElement).snapshotResources()).toMatchObject({ frameRequests: 0, pixelProbeCanvases: 0, pixelProbeGpuReads: 0, pixelProbeTimers: 0 })
  })

  it.each([[406, 0], [0, 406], [200, 206]])('splits the first import %ims and error check %ims while preserving total upload', async (importMs, checkMs) => {
    const h = await harness(kind)
    h.gl.texImage2D.mockImplementation(() => h.gl.spend(importMs))
    h.gl.getError.mockImplementation(() => {
      h.gl.spend(checkMs)
      return 0
    })
    h.frame(100, 1)
    expect(h.renderer.snapshotResources()).toMatchObject({ preparation: { firstUpload: { contextEpoch: 1, sequence: 1, texImageMs: importMs, errorCheckMs: checkMs, state: 'completed' } }, uploadDurationTotalMs: 406, drawDurationTotalMs: 406, submitDurationTotalMs: 0 })
    const calls = h.gl.getError.mock.calls.length
    h.gl.texImage2D.mockImplementation(() => h.gl.spend(1))
    h.frame(600, 2)
    expect(h.gl.getError).toHaveBeenCalledTimes(calls)
    expect(h.renderer.snapshotResources()?.uploadDurationTotalMs).toBe(407)
    const snapshot = h.renderer.snapshotResources()!
    snapshot.preparation!.firstUpload!.texImageMs = -1
    expect(h.renderer.snapshotResources()?.preparation?.firstUpload?.texImageMs).toBe(importMs)
    h.renderer.destroy()
  })

  it.each(['importFailed', 'checkFailed'] as const)('retains first-upload %s stages before failure and measures a restored context', async (state) => {
    const h = await harness(kind)
    h.gl.texImage2D.mockImplementation(() => {
      h.gl.spend(200)
      if (state === 'importFailed')
        throw new Error('import failure')
    })
    h.gl.getError.mockImplementation(() => {
      h.gl.spend(206)
      return 1
    })
    h.frame(100, 1)
    expect(h.renderer.snapshotResources()?.preparation?.firstUpload).toMatchObject({ state, texImageMs: 200, errorCheckMs: state === 'checkFailed' ? 206 : undefined })
    expect(h.failure).toHaveBeenCalled()
    h.gl.getError.mockImplementation(() => 0)
    h.gl.texImage2D.mockImplementation(() => h.gl.spend(1))
    h.canvases[0]!.dispatchEvent(new Event('webglcontextrestored'))
    h.frame(600, 2)
    expect(h.renderer.snapshotResources()?.preparation?.firstUpload).toMatchObject({ contextEpoch: 2, sequence: 2, state: 'completed', texImageMs: 1, errorCheckMs: 0 })
    h.renderer.destroy()
  })

  it('preserves 60fps candidates with a millisecond callback clock', async () => {
    const h = await harness(kind)
    for (let frame = 0; frame < 600; frame++) {
      const at = Math.round(frame * 1000 / 60)
      h.frame(at, frame + 1, 0)
      h.raf(at)
    }
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 600, latestOverwriteCount: 0, duplicateDrawCount: 0 })
    h.renderer.destroy()
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it('recovers sparse native callbacks after background counter divergence with another consumer still subscribed', async () => {
    const h = await harness(kind, {}, false, 'playbackQuality')
    const source = getVideoFrameSource(h.video as unknown as HTMLVideoElement)
    let requestId = 0
    const observe = () => source.request(() => {
      requestId = observe()
    })
    requestId = observe()
    h.renderer.update({ targetFps: 0 })
    for (let frame = 0; frame <= 6120; frame++)
      h.frame(frame * 1000 / 60, frame, 0, 0)
    h.renderer.update({ targetFps: 60 })
    for (let frame = 1; frame <= 600; frame++) {
      const at = 102000 + frame * 1000 / 60
      h.supply(frame)
      h.decoded(at, 6120 + frame)
      if (frame % 4)
        h.frame(at, 6120 + frame, 0, frame)
      h.raf(at + 0.2)
    }
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 600, duplicateDrawCount: 0, latestOverwriteCount: 0 })
    expect(source.snapshotResources().polledFrameCount).toBe(0)
    h.renderer.destroy()
    source.cancel(requestId)
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it('updates stable-sized video frames through one source texture and preserves zero-timestamp frame identities', async () => {
    const h = await harness(kind)
    const format = h.gl.RGBA
    h.frame(0, 1)
    const textures = h.gl.createTexture.mock.calls.length
    h.frame(20, 2)
    h.frame(40, 2)
    expect(h.gl.texImage2D.mock.calls.filter(args => h.decodedFrames.includes(args.at(-1) as VideoFrame))).toEqual([
      [h.gl.TEXTURE_2D, 0, format, format, h.gl.UNSIGNED_BYTE, h.decodedFrames[0]],
      [h.gl.TEXTURE_2D, 0, format, format, h.gl.UNSIGNED_BYTE, h.decodedFrames[1]],
    ])
    expect(h.gl.texSubImage2D).toHaveBeenCalledTimes(0)
    expect(h.decodedFrames.map(frame => frame.timestamp)).toEqual([0, 0])
    expect(h.gl.createTexture).toHaveBeenCalledTimes(textures)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, duplicateDrawCount: 0, videoUploadMethod: 'texImage2D', videoTextureFullUploads: 2, videoTextureSubUploads: 0, videoTextureReuseCount: 0 })
    h.renderer.destroy()
  })

  it('captures the current frame after output resizing while reusing its uploaded texture', async () => {
    const h = await harness(kind, { sharpness: 0, renderSourceWidth: 32, renderSourceHeight: 18 })
    h.frame(0, 1)
    const firstCapture = h.renderer.captureRenderedFrame()
    h.raf(1)
    expect(await firstCapture).toBeTruthy()
    h.frame(20, 2)
    h.renderer.update({ renderOutputWidth: 64, renderOutputHeight: 36, superResolutionOutputWidth: 64, superResolutionOutputHeight: 36 })
    const secondCapture = h.renderer.captureRenderedFrame()
    h.raf(21)
    expect(await secondCapture).toBeTruthy()
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, captureDrawCount: 2, videoTextureFullUploads: 2, videoTextureSubUploads: 0, videoTextureReuseCount: 2, outputWidth: 64, outputHeight: 36 })
    expect(h.gl.texImage2D.mock.calls.filter(args => h.decodedFrames.includes(args.at(-1) as VideoFrame))).toHaveLength(2)
    expect(h.gl.texSubImage2D).toHaveBeenCalledTimes(0)
    expect(h.failure).toHaveBeenCalledTimes(0)
    h.renderer.destroy()
  })

  it('uploads a newer rate-limited candidate when capturing while preserving realtime draw counts', async () => {
    const h = await harness(kind, { targetFps: 30, renderSourceWidth: 32, renderSourceHeight: 18 })
    h.frame(0, 1)
    h.frame(10, 2)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 1, rateLimitDropCount: 1, videoTextureFullUploads: 1, videoTextureSubUploads: 0 })
    const capture = h.renderer.captureRenderedFrame()
    h.raf(11)
    expect(await capture).toBeTruthy()
    expect(h.gl.texImage2D).toHaveBeenLastCalledWith(h.gl.TEXTURE_2D, 0, h.gl.RGBA, h.gl.RGBA, h.gl.UNSIGNED_BYTE, h.decodedFrames[1])
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 1, captureDrawCount: 1, videoTextureFullUploads: 2, videoTextureSubUploads: 0, videoTextureReuseCount: 0 })
    h.frame(40, 3)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, videoTextureFullUploads: 3, videoTextureSubUploads: 0 })
    h.renderer.destroy()
  })

  it('reinitializes source texture storage when the decoded source grows and shrinks', async () => {
    const h = await harness(kind)
    h.frame(0, 1)
    h.video.videoWidth = 2560
    h.video.videoHeight = 1440
    h.frame(20, 2)
    h.frame(40, 3)
    h.video.videoWidth = 1280
    h.video.videoHeight = 720
    h.frame(60, 4)
    h.frame(80, 5)
    expect(h.gl.texImage2D.mock.calls.filter(args => h.decodedFrames.includes(args.at(-1) as VideoFrame)).map(args => args.at(-1))).toEqual(h.decodedFrames)
    expect(h.gl.texSubImage2D).toHaveBeenCalledTimes(0)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 5, videoTextureFullUploads: 5, videoTextureSubUploads: 0, videoTextureReuseCount: 0 })
    expect(h.failure).toHaveBeenCalledTimes(0)
    h.renderer.destroy()
  })

  it.each(['unavailable', 'exception', 'expensive'] as const)('keeps full VideoFrame imports selected when subimage is %s', async (fault) => {
    const h = await harness(kind)
    const subImage = h.gl.texSubImage2D
    if (fault === 'unavailable')
      Object.defineProperty(h.gl, 'texSubImage2D', { value: undefined })
    else if (fault === 'exception')
      subImage.mockImplementation(() => { throw new TypeError('unsupportedVideoFrameImport') })
    else
      subImage.mockImplementation(() => h.gl.spend(8))
    h.gl.texImage2D.mockImplementation((...args: unknown[]) => {
      if (h.decodedFrames.includes(args.at(-1) as VideoFrame))
        h.gl.spend(0.3)
    })
    for (let frame = 1; frame <= 3; frame++)
      h.frame(frame * 20, frame)
    expect(h.gl.texImage2D.mock.calls.filter(args => h.decodedFrames.includes(args.at(-1) as VideoFrame)).map(args => args.at(-1))).toEqual(h.decodedFrames)
    expect(subImage).toHaveBeenCalledTimes(0)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 3, videoUploadMethod: 'texImage2D', videoTextureFullUploads: 3, videoTextureSubUploads: 0 })
    expect(h.renderer.snapshotResources()?.uploadDurationTotalMs).toBeCloseTo(0.9)
    expect(h.failure).toHaveBeenCalledTimes(0)
    h.renderer.destroy()
  })

  it('reports context loss during initial full import through the renderer failure owner', async () => {
    const h = await harness(kind)
    h.gl.texImage2D.mockImplementationOnce(() => {
      h.gl.getError.mockReturnValueOnce(0x9242)
    })
    h.frame(0, 1)
    expect(h.failure).toHaveBeenCalledWith('gpuRuntimeError:37442')
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 0, submitFailureCount: 1, videoTextureFullUploads: 0, videoTextureSubUploads: 0 })
    h.renderer.destroy()
  })

  it('measures video upload and command submission separately for each realtime processing', async () => {
    const h = await harness(kind)
    h.gl.texImage2D.mockImplementation((...args: unknown[]) => {
      if (args.at(-1) === h.decodedFrames.at(-1))
        h.gl.spend(8)
    })
    h.gl.drawArrays.mockImplementation(() => h.gl.spend(3))
    h.frame(100, 1)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 1, drawCostSampleCount: 1, drawDurationTotalMs: 11, uploadDurationTotalMs: 8, submitDurationTotalMs: 3, uploadDurationMaxMs: 8, submitDurationMaxMs: 3 })
    h.renderer.destroy()
  })

  it.each([90, 144, 165])('preserves 30/60fps supply on a %iHz display with one processing per new frame', async (refresh) => {
    for (const sourceFps of [30, 60]) {
      const h = await harness(kind)
      const offered = h.run(10000, 1000 / sourceFps, refresh)
      const stats = h.renderer.snapshotResources()!
      expect(stats.realtimeDrawCount).toBeGreaterThanOrEqual(offered - 2)
      expect(stats.realtimeDrawCount).toBeLessThanOrEqual(offered)
      expect(stats.duplicateDrawCount).toBe(0)
      expect(h.rafs.size).toBeLessThanOrEqual(2)
      expect(h.frames.size).toBe(0)
      expect(h.gl.getParameter).toHaveBeenCalledTimes(2)
      expect(h.gl.getError.mock.calls.length).toBeLessThanOrEqual(12)
      h.renderer.destroy()
      expect(h.rafs.size + h.frames.size).toBe(0)
    }
  })

  it.each([32, 34])('immediately submits every %ims source frame', async (interval) => {
    const h = await harness(kind)
    const offered = h.run(10000, interval, 144)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(offered)
    h.renderer.destroy()
  })

  it.each([60, 144])('preserves 30fps processing after a batched playback counter gains 48 frames on a %iHz display', async (refresh) => {
    const h = await harness(kind, {}, false, 'playbackQuality')
    let sourceAt = 0
    let displayAt = 0
    let sequence = 0
    let displaySlot = 0
    const counterAt = (at: number) => Math.floor(Math.floor(at / 250) * 250 * 30 / 1000) + (at >= 2000 ? 48 : 0)
    while (Math.min(sourceAt, displayAt) < 10000 - 0.001) {
      if (sourceAt <= displayAt + 0.001) {
        h.frame(sourceAt, ++sequence, 0, counterAt(sourceAt))
        sourceAt = sequence * 1000 / 30
      }
      else {
        h.supply(counterAt(displayAt))
        h.raf(displayAt)
        displayAt = ++displaySlot * 1000 / refresh
      }
    }
    h.raf(10000)
    expect(sequence).toBe(300)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBeGreaterThanOrEqual(sequence - 2)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBeLessThanOrEqual(sequence + 1)
    expect(h.renderer.snapshotResources()?.duplicateDrawCount).toBe(0)
    h.renderer.destroy()
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it.each([60, 144])('preserves 30/60fps decoded supply alongside 15fps RVFC on a %iHz display with zero mediaTime', async (refresh) => {
    for (const sourceFps of [30, 60]) {
      const h = await harness(kind, {}, false, 'playbackQuality')
      const offered = h.runSparse(10000, sourceFps, refresh)
      expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBeGreaterThanOrEqual(offered - 2)
      expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBeLessThanOrEqual(offered)
      expect(h.renderer.snapshotResources()?.duplicateDrawCount).toBe(0)
      expect(h.video.requestVideoFrameCallback.mock.calls.length).toBeLessThanOrEqual(152)
      expect(h.rafs.size).toBeLessThanOrEqual(2)
      h.renderer.destroy()
      expect(h.rafs.size + h.frames.size).toBe(0)
    }
  })

  it('waits for decoded frames while WebKit counters advance and resumes from the latest decoded frame', async () => {
    const h = await harness(kind, {}, false, 'webkit')
    h.supply(1)
    h.raf(0)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(0)
    h.decoded(1, 1)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(1)
    h.renderer.update({ targetFps: 0 })
    h.supply(120)
    expect(h.rafs.size + h.frames.size).toBe(0)
    h.renderer.update({ targetFps: 60 })
    h.raf(2000)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(1)
    h.decoded(2000, 120)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(2)
    h.frame(2001, 120, 0)
    h.raf(2010)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(2)
    expect(h.renderer.snapshotResources()?.duplicateDrawCount).toBe(0)
    h.renderer.destroy()
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it('prepares only the active shader path for equal-sized source and output', async () => {
    const h = await harness(kind)
    expect(h.gl.createProgram).toHaveBeenCalledTimes(1)
    h.frame(0, 1)
    expect(h.gl.createProgram).toHaveBeenCalledTimes(1)
    expect(h.gl.drawArrays).toHaveBeenCalledTimes(1)
    expect(h.gl.createFramebuffer).not.toHaveBeenCalled()
    h.renderer.destroy()
  })

  it.each(['usm', 'cas'] as const)('imports decoded frames through GPU textures for %s', async (processing) => {
    const h = await harness(kind, { processing, renderSourceWidth: 32, renderSourceHeight: 18, superResolutionOutputWidth: 64, superResolutionOutputHeight: 36 })
    h.frame(0, 1)
    h.frame(20, 2)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(2)
    const importedFrames = [...h.gl.texImage2D.mock.calls, ...h.gl.texSubImage2D.mock.calls]
      .map(args => args.at(-1))
      .filter(frame => h.decodedFrames.includes(frame as VideoFrame))
    expect(importedFrames).toEqual(h.decodedFrames)
    for (const frame of h.decodedFrames)
      expect(frame.copyTo).not.toHaveBeenCalled()
    expect(h.gl.readPixels).not.toHaveBeenCalled()
    for (const canvas of h.canvases)
      expect(canvas.getContext).not.toHaveBeenCalledWith('2d')
    expect(h.failure).not.toHaveBeenCalled()
    h.renderer.destroy()
    for (const frame of h.decodedFrames)
      expect(frame.close).toHaveBeenCalledOnce()
  })

  it('rebuilds the active program after context restore and presents another frame', async () => {
    const h = await harness(kind, { renderSourceWidth: 32, renderSourceHeight: 18 })
    h.frame(0, 1)
    h.canvases[0]?.dispatchEvent(new Event('webglcontextlost', { cancelable: true }))
    h.canvases[0]?.dispatchEvent(new Event('webglcontextrestored'))
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 1, duplicateDrawCount: 0, rateLimitDropCount: 0 })
    const capture = h.renderer.captureRenderedFrame()
    h.raf(10)
    expect(await capture).toBeTruthy()
    expect(h.renderer.snapshotResources()).toMatchObject({ videoTextureFullUploads: 2, videoTextureSubUploads: 0, videoTextureReuseCount: 0 })
    h.frame(34, 2)
    expect(h.failure.mock.calls).toEqual([['webgl2ContextLost']])
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, duplicateDrawCount: 0, rateLimitDropCount: 0, videoTextureFullUploads: 3, videoTextureSubUploads: 0, videoTextureReuseCount: 0 })
    expect(h.canvases[0]?.style.opacity).toBe('1')
    expect(h.gl.createProgram).toHaveBeenCalledTimes(2)
    h.renderer.destroy()
    expect(h.rafs.size + h.frames.size).toBe(0)
  })

  it('keeps repeated options and FPS-only updates from rewriting active uniforms', async () => {
    const h = await harness(kind)
    h.frame(0, 1)
    const uniforms = h.gl.uniform1i.mock.calls.length + h.gl.uniform1f.mock.calls.length + h.gl.uniform2f.mock.calls.length + h.gl.uniform4fv.mock.calls.length
    h.renderer.update({ brightness: 100, contrast: 100, saturation: 100 })
    h.renderer.update({ targetFps: 30 })
    h.frame(40, 2)
    expect(h.gl.uniform1i.mock.calls.length + h.gl.uniform1f.mock.calls.length + h.gl.uniform2f.mock.calls.length + h.gl.uniform4fv.mock.calls.length).toBe(uniforms)
    h.renderer.destroy()
  })

  it('bypasses neutral color arithmetic and applies changed color options', async () => {
    const h = await harness(kind)
    h.frame(0, 1)
    expect(h.renderer.snapshotResources()?.plan?.programKey).toContain(':col0')
    expect(h.gl.uniform1f).not.toHaveBeenCalledWith('brightness', expect.anything())
    h.renderer.update({ brightness: 120 })
    h.frame(34, 2)
    expect(h.renderer.snapshotResources()?.plan?.programKey).toContain(':col1')
    expect(h.gl.uniform1f).toHaveBeenCalledWith('brightness', 120)
    h.renderer.destroy()
  })

  it('bounds latest candidates, preserves pause/resume and isolates screenshot draws', async () => {
    const h = await harness(kind, { targetFps: 30, renderSourceWidth: 32, renderSourceHeight: 18 })
    h.frame(0, 1)
    h.raf(0)
    h.frame(10, 2)
    h.raf(10)
    h.raf(34)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 1, lastDrawSequence: 1, rateLimitDropCount: 1 })
    h.frame(40, 3)
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, lastDrawSequence: 3, rateLimitDropCount: 1 })
    h.renderer.update({ targetFps: 0 })
    expect(h.frames.size + h.rafs.size).toBe(0)
    const capture = h.renderer.captureRenderedFrame()
    h.raf(40)
    expect(await capture).toBeTruthy()
    expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, captureDrawCount: 1 })
    h.renderer.update({ targetFps: 60 })
    h.frame(50, 4)
    h.raf(50)
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(3)
    h.renderer.destroy()
  })

  it('reuses stable uniforms/textures and keeps FBO checks on resource changes', async () => {
    const h = await harness(kind, { renderOutputWidth: 2560, renderOutputHeight: 1440, superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440 }, true)
    h.frame(0, 1)
    h.raf(0)
    const allocations = () => h.gl.texImage2D.mock.calls.filter(args => args.at(-1) === null).length
    const allocated = allocations()
    const textures = h.gl.createTexture.mock.calls.length
    const uniforms = h.gl.uniform2f.mock.calls.length + h.gl.uniform1f.mock.calls.length
    const checks = h.gl.checkFramebufferStatus.mock.calls.length
    for (let i = 2; i < 10; i++) {
      h.frame(i * 20, i)
      h.raf(i * 20)
    }
    expect(allocations()).toBe(allocated)
    expect(h.gl.createTexture).toHaveBeenCalledTimes(textures)
    expect(h.gl.checkFramebufferStatus).toHaveBeenCalledTimes(checks)
    expect(h.gl.uniform2f.mock.calls.length + h.gl.uniform1f.mock.calls.length).toBe(uniforms)
    expect(h.failure).toHaveBeenCalledTimes(0)
    h.renderer.destroy()
  })

  it('preserves actual source dimensions when the source grows after attach', async () => {
    const h = await harness(kind)
    h.frame(0, 1)
    h.raf(0)
    h.video.videoWidth = 2560
    h.video.videoHeight = 1440
    h.frame(40, 2)
    h.raf(40)
    expect(h.renderer.snapshotResources()).toMatchObject({ outputWidth: 2560, outputHeight: 1440 })
    h.renderer.destroy()
  })

  it('reports a real FBO allocation fault through the owned failure notifier', async () => {
    const h = await harness(kind, { renderOutputWidth: 2560, renderOutputHeight: 1440, superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440 }, true)
    h.gl.checkFramebufferStatus.mockReturnValue(0)
    h.frame(0, 1)
    h.raf(0)
    expect(h.failure).toHaveBeenCalledWith(expect.stringContaining('FramebufferIncomplete'))
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(0)
    h.renderer.destroy()
  })

  it('reports actual texture limits and context loss through the same failure owner', async () => {
    const h = await harness(kind)
    h.video.videoWidth = 10000
    h.video.videoHeight = 6000
    h.frame(0, 1)
    h.raf(0)
    expect(h.failure).toHaveBeenCalledWith('sourceOrOutputExceedsGpuLimit')
    expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(0)
    h.renderer.destroy()
    const restored = await harness(kind)
    restored.canvases[0]?.dispatchEvent(new Event('webglcontextlost', { cancelable: true }))
    expect(restored.failure).toHaveBeenCalledWith(expect.stringContaining('ContextLost'))
    restored.renderer.destroy()
  })
})

it('uses one direct WebGL pass for zero sharpening and prepares the sharpen target only when enabled', async () => {
  const h = await harness('webgl2', { sharpness: 0, renderOutputWidth: 2560, renderOutputHeight: 1440, brightness: 120 })
  h.frame(0, 1)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(1)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(0)
  expect(h.gl.createProgram).toHaveBeenCalledTimes(1)
  expect(h.gl.uniform1f).toHaveBeenCalledWith('brightness', 120)
  expect(h.renderer.snapshotResources()?.plan).toMatchObject({ passes: 1, programKey: 'main:none:deb0:col1', intermediateTarget: { precision: 'none', allocatedBytes: 0 } })
  expect(h.gl.viewport).toHaveBeenCalledTimes(1)
  h.renderer.update({ sharpness: 1 })
  h.frame(34, 2)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(3)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(1)
  expect(h.gl.viewport).toHaveBeenLastCalledWith(0, 0, 2560, 1440)
  expect(h.gl.createProgram).toHaveBeenCalledTimes(3)
  expect(h.renderer.snapshotResources()?.plan).toMatchObject({ passes: 2, programKey: 'main:cas:deb0:col0+present:deb0:col1' })
  h.renderer.update({ sharpness: 0 })
  h.frame(68, 3)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(4)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(1)
  // 切回已缓存原画 variant 零重编译。
  expect(h.gl.createProgram).toHaveBeenCalledTimes(3)
  h.renderer.destroy()
})

it('reconstructs before one shared sharpening pass and bypasses reconstruction at the source size', async () => {
  const h = await harness('webgl2_sr', { superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440, sharpness: 3, brightness: 120 })
  h.frame(0, 1)
  expect(h.gl.createProgram).toHaveBeenCalledTimes(2)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(1)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(2)
  expect(h.gl.uniform1f).toHaveBeenCalledWith('sharpenFactor', 0.6)
  expect(h.gl.uniform2f).toHaveBeenCalledWith('outputResolution', 2560, 1440)
  expect(h.gl.uniform2f).toHaveBeenCalledWith('sourceTexelSize', 1 / 2560, 1 / 1440)
  expect(h.gl.uniform1f).toHaveBeenCalledWith('brightness', 120)
  expect(h.renderer.snapshotResources()?.plan).toMatchObject({ passes: 2, programKey: 'easu+main:cas:deb0:col1' })
  const initialGpuObjects = h.renderer.snapshotResources()!.gpuObjects
  const initialTarget = h.gl.createTexture.mock.results.at(-1)!.value
  const initialFramebuffer = h.gl.createFramebuffer.mock.results[0]!.value
  h.video.videoWidth = 2560
  h.video.videoHeight = 1440
  h.frame(34, 2)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(3)
  expect(h.renderer.snapshotResources()?.superResolutionActive).toBe(false)
  expect(h.renderer.snapshotResources()).toMatchObject({ gpuObjects: initialGpuObjects - 2, plan: { passes: 1, intermediateTarget: { precision: 'none', width: 0, height: 0, allocatedBytes: 0 } } })
  expect(h.gl.deleteTexture).toHaveBeenCalledExactlyOnceWith(initialTarget)
  expect(h.gl.deleteFramebuffer).toHaveBeenCalledExactlyOnceWith(initialFramebuffer)
  expect(h.gl.deleteProgram).not.toHaveBeenCalled()
  h.video.videoWidth = 1920
  h.video.videoHeight = 1080
  h.frame(68, 3)
  expect(h.gl.createProgram).toHaveBeenCalledTimes(2)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(2)
  expect(h.renderer.snapshotResources()).toMatchObject({ gpuObjects: initialGpuObjects, superResolutionActive: true, plan: { passes: 2, intermediateTarget: { width: 2560, height: 1440, allocatedBytes: expect.any(Number) } } })
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(5)
  h.renderer.destroy()
  expect(h.gl.deleteFramebuffer).toHaveBeenCalledTimes(2)
  expect(h.gl.deleteTexture).toHaveBeenCalledTimes(3)
  expect(h.rafs.size + h.frames.size).toBe(0)
})

it('turns SR and sharpening off in the same engine and skips their passes', async () => {
  const h = await harness('webgl2', { superResolutionEnabled: true, superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440, sharpness: 1 })
  h.frame(0, 1)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(2)
  h.renderer.update({ superResolutionEnabled: false, sharpness: 0, brightness: 100, contrast: 100, saturation: 100 })
  h.frame(34, 2)
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(3)
  expect(h.renderer.snapshotResources()?.plan).toMatchObject({ passes: 1, programKey: 'main:none:deb0:col0', intermediateTarget: { precision: 'none', allocatedBytes: 0 } })
  expect(h.canvases).toHaveLength(1)
  expect(h.gl.deleteFramebuffer).toHaveBeenCalledTimes(1)
  expect(h.failure).not.toHaveBeenCalled()
  h.renderer.destroy()
})

it('submits every zero-timestamp decoded frame in the original picture path before RVFC', async () => {
  let controller!: ReadableStreamDefaultController<VideoFrame>
  const readable = new ReadableStream<VideoFrame>({
    start(value) { controller = value },
  })
  const clone = { stop: vi.fn() }
  vi.stubGlobal('MediaStreamTrackProcessor', class { readonly readable = readable })
  const h = await harness('webgl2', { sharpness: 0 }, false, 'none', (video) => {
    video.srcObject = { getVideoTracks: () => [{ readyState: 'live', clone: () => clone }] } as unknown as MediaStream
  })
  const frames = [1, 2].map(() => ({ timestamp: 0, displayWidth: 1920, displayHeight: 1080, close: vi.fn() }) as unknown as VideoFrame)
  for (const frame of frames) {
    controller.enqueue(frame)
    await Promise.resolve()
    await Promise.resolve()
    expect(h.gl.texImage2D).toHaveBeenLastCalledWith(h.gl.TEXTURE_2D, 0, h.gl.RGBA, h.gl.RGBA, h.gl.UNSIGNED_BYTE, frame)
  }
  expect(h.renderer.snapshotResources()).toMatchObject({ realtimeDrawCount: 2, renderFrameSource: 'main-thread', duplicateDrawCount: 0, submitFailureCount: 0, videoTextureFullUploads: 2, videoTextureSubUploads: 0 })
  expect(h.gl.drawArrays).toHaveBeenCalledTimes(2)
  expect(h.gl.createFramebuffer).not.toHaveBeenCalled()
  h.renderer.destroy()
  expect(frames[1]!.close).toHaveBeenCalledOnce()
  expect(clone.stop).toHaveBeenCalledOnce()
})

it('uses the existing gather compatibility shader for an unsupported reconstruction shader', async () => {
  const h = await harness('webgl2_sr', { superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440 })
  h.gl.getShaderParameter.mockImplementation(shader => !shader?.source.includes('textureGather('))
  h.gl.getShaderInfoLog.mockReturnValue('textureGather unsupported')
  h.frame(0, 1)
  h.frame(34, 2)
  expect(h.renderer.snapshotResources()?.realtimeDrawCount).toBe(2)
  expect(h.gl.createProgram).toHaveBeenCalledTimes(2)
  expect(h.gl.createFramebuffer).toHaveBeenCalledTimes(1)
  expect(h.failure).not.toHaveBeenCalled()
  h.renderer.destroy()
})

it('updates the SR viewport only on size changes and selects texture unit zero once per context', async () => {
  const h = await harness('webgl2_sr', { superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440 }, true)
  const sampledTextures: unknown[] = []
  h.gl.drawArrays.mockImplementation(() => {
    sampledTextures.push(h.gl.bindTexture.mock.calls.at(-1)?.[1])
  })
  const sourceTexture = h.gl.createTexture.mock.results[0]?.value
  h.frame(0, 1)
  h.frame(34, 2)
  const firstIntermediate = h.gl.createTexture.mock.results[1]?.value
  expect(sampledTextures).toEqual([sourceTexture, firstIntermediate, sourceTexture, firstIntermediate])
  expect(h.gl.viewport).toHaveBeenCalledTimes(1)
  expect(h.gl.viewport).toHaveBeenLastCalledWith(0, 0, 2560, 1440)
  expect(h.gl.activeTexture).toHaveBeenCalledTimes(1)
  h.renderer.update({ superResolutionOutputWidth: 3840, superResolutionOutputHeight: 2160 })
  h.frame(68, 3)
  expect(sampledTextures.slice(-2)).toEqual([sourceTexture, h.gl.createTexture.mock.results[2]?.value])
  expect(h.gl.viewport).toHaveBeenCalledTimes(2)
  expect(h.gl.viewport).toHaveBeenLastCalledWith(0, 0, 3840, 2160)
  expect(h.gl.activeTexture).toHaveBeenCalledTimes(1)
  h.renderer.destroy()
})

it('keeps the standard SR target and maps an arbitrary viewport with CSS', async () => {
  const h = await harness('webgl2_sr', {
    renderSourceWidth: 1280,
    renderSourceHeight: 720,
    superResolutionOutputWidth: 1920,
    superResolutionOutputHeight: 1080,
    renderOutputWidth: 1600,
    renderOutputHeight: 900,
    renderViewportWidth: 1600,
    renderViewportHeight: 900,
  })
  h.frame(0, 1)
  expect(h.renderer.snapshotResources()).toMatchObject({ outputWidth: 1920, outputHeight: 1080 })
  expect(h.canvases[0]?.style).toMatchObject({ width: '1600px', height: '900px' })
  h.renderer.update({ renderOutputWidth: 1707, renderOutputHeight: 960, renderViewportWidth: 1707, renderViewportHeight: 960 })
  expect(h.renderer.snapshotResources()).toMatchObject({ outputWidth: 1920, outputHeight: 1080 })
  h.renderer.destroy()
})

it('preserves both source dimensions after a width-only change beyond the standard SR output', async () => {
  const h = await harness('webgl2_sr', { superResolutionOutputWidth: 2560, superResolutionOutputHeight: 1440 })
  h.frame(0, 1)
  h.video.videoWidth = 2800
  h.frame(34, 2)
  expect(h.renderer.snapshotResources()).toMatchObject({ outputWidth: 2800, outputHeight: 1080 })
  h.renderer.destroy()
})

// 使用实际PlaybackService与renderer验证供给故障最终呈现归属。
describe.each(['webgl2', 'webgl2_sr'] as const)('%s decoded-only fallback integration', (kind) => {
  it.each(['unsupported', 'readerFailed', 'firstFrameTimeout'] as const)('falls back to video on %s and restores decoded rendering only after an explicit retry', async (reason) => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const h = await harness(kind, { sharpness: 0 })
    h.renderer.destroy()
    const video = h.video as unknown as HTMLVideoElement
    const events = new EventTarget()
    Object.assign(video, {
      style: {},
      play: vi.fn(async () => {}),
      pause: vi.fn(),
      remove: vi.fn(),
      addEventListener: events.addEventListener.bind(events),
      removeEventListener: events.removeEventListener.bind(events),
    })
    const createElement = document.createElement.bind(document)
    document.createElement = ((tag: string) => tag === 'video' ? video : createElement(tag)) as typeof document.createElement
    const pageEvents = new EventTarget()
    Object.assign(document, { documentElement: { appendChild: vi.fn() }, hidden: false, visibilityState: 'visible', addEventListener: pageEvents.addEventListener.bind(pageEvents), removeEventListener: pageEvents.removeEventListener.bind(pageEvents) })
    const emitter = new TypedEventEmitter<PlayerEvents>()
    const observations = vi.fn()
    emitter.on('media.resourcesObserved', observations)
    const cfg = { ...config, sharpness: 3, brightness: 110, superResolutionEnabled: kind === 'webgl2_sr', superResolutionOutputWidth: 1920, superResolutionOutputHeight: 1080, mode: 'webgl2' as const, pipelineType: 'webgl2' as const }
    const service = new PlaybackService(() => ({ appendChild: vi.fn() } as unknown as HTMLElement), { addProcessedFrame: vi.fn(), observeFrameFeedbackAvailability: vi.fn() } as unknown as InputService, emitter, cfg, deriveRendererAttachSpec(cfg))
    const flush = async () => {
      for (let i = 0; i < 12; i++)
        await Promise.resolve()
    }
    service.attachVideoStream(video.srcObject as MediaStream)
    await flush()
    const source = getVideoFrameSource(video)
    const worker = h.worker()
    worker.emit({ type: 'ready' })
    h.native(100, 1)
    expect(h.gl.drawArrays).toHaveBeenCalledTimes(0)
    expect(source.lastRenderFrame).toBeUndefined()
    expect(service.snapshotResources()).toMatchObject({ currentRenderers: 0, pendingRenderers: 1 })
    if (reason === 'readerFailed') {
      h.decoded(101, 1)
      expect(service.snapshotResources()).toMatchObject({ actualPipeline: kind, currentRenderers: 1, pendingRenderers: 0 })
      worker.emit({ type: 'failed', reason })
    }
    else if (reason === 'firstFrameTimeout') {
      vi.advanceTimersByTime(2000)
    }
    else {
      worker.emit({ type: 'failed', reason })
    }
    await flush()
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', actualFallbackReason: 'failed', actualSharpness: 0, actualBrightness: 100, actualSuperResolutionActive: undefined, currentRenderers: 1, pendingRenderers: 0, decodedFrameReaders: 0, retainedDecodedFrames: 0 })
    expect(observations).toHaveBeenCalledWith(expect.objectContaining({ reason: 'rendererFailed', resources: expect.objectContaining({ failedRenderer: expect.objectContaining({ kind, reason: `decodedFrame:${reason}` }) }) }))
    expect(video.dataset.renderPipeline).toBe('video')
    expect(h.canvases[1]?.isConnected).toBe(false)
    const drawsAtFallback = h.gl.drawArrays.mock.calls.length
    h.native(200, 2)
    expect(h.gl.drawArrays).toHaveBeenCalledTimes(drawsAtFallback)
    const late = { timestamp: 0, close: vi.fn() } as unknown as VideoFrame
    worker.emit({ type: 'frame', frame: late })
    expect(late.close).toHaveBeenCalledOnce()
    service.updateRendererConfig({ brightness: 120 })
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', decodedFrameReaders: 0 })
    service.retryRendering()
    service.retryRendering()
    await flush()
    h.worker().emit({ type: 'ready' })
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: 'video', pendingRenderers: 1, decodedFrameReaders: 1 })
    h.decoded(201, 3)
    expect(service.snapshotResources()).toMatchObject({ actualPipeline: kind, actualSharpness: 3, actualBrightness: 120, actualFallbackReason: undefined, currentRenderers: 1, pendingRenderers: 0, renderFrameSource: 'worker' })
    expect(h.gl.texImage2D.mock.calls.filter(args => args.at(-1) === video)).toHaveLength(0)
    service.destroy()
    expect(source.snapshotResources()).toMatchObject({ decodedFrameReaders: 0, retainedDecodedFrames: 0, frameRequests: 0, nativeFrameCallbacks: 0, animationCallbacks: 0 })
    expect(h.decodedFrames.at(-1)?.close).toHaveBeenCalledOnce()
    expect(h.rafs.size + h.frames.size + vi.getTimerCount()).toBe(0)
  })
})
