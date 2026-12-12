import type { PlayerEvents } from '../../../api/events'
import type { InputService } from '../../../app/input/InputService'
import type { NativePresent } from '../../../domain/hybrid-video'
import type { RendererRuntimeConfig } from '../../../domain/media'
import { afterEach, expect, it, vi } from 'vitest'
import { TypedEventEmitter } from '../../../api/events'
import { PlaybackService } from '../../../app/media/PlaybackService'
import { deriveRendererAttachSpec } from '../../../domain/media'

const bridge = vi.hoisted(() => ({
  call: vi.fn(),
  event: undefined as ((frame: NativePresent) => void) | undefined,
}))
vi.mock('@tauri-apps/api/core', () => ({
  Channel: class {
    get onmessage() { return bridge.event }
    set onmessage(cb: typeof bridge.event) { bridge.event = cb }
  },
  invoke: bridge.call,
}))
vi.mock('../../../../services/runtime-trace', () => ({ recordStreamTrace: vi.fn() }))

afterEach(() => {
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('同一接收器从绑定到失败只创建原生视频，Xbox 反馈只接收实际呈现的原帧', async () => {
  let notice!: (event: { data: unknown }) => void
  const commands = vi.fn()
  vi.stubGlobal('Worker', class {
    get onmessage() { return notice }
    set onmessage(cb: typeof notice) { notice = cb }
    postMessage = commands
    terminate = vi.fn()
  })
  vi.stubGlobal('RTCRtpScriptTransform', class {})
  vi.stubGlobal('window', new EventTarget())
  vi.stubGlobal('navigator', { mediaDevices: new EventTarget() })
  const createElement = vi.fn()
  vi.stubGlobal('document', { createElement })
  bridge.call.mockImplementation(async (cmd: string) => cmd === 'native_video_clock' ? performance.now() : undefined)

  const config: RendererRuntimeConfig = { enabled: true, pipelineType: 'video', mode: 'native', processing: 'usm', processingMode: 'quality', sharpness: 0, targetFps: 60, format: 'Contain', brightness: 100, contrast: 100, saturation: 100 }
  const bus = new TypedEventEmitter<PlayerEvents>()
  const failure = vi.fn()
  bus.on('error', failure)
  const input = { observeFrameFeedbackAvailability: vi.fn(), addProcessedFrame: vi.fn() }
  const playback = new PlaybackService(() => ({} as HTMLElement), input as unknown as InputService, bus, config, deriveRendererAttachSpec(config))
  const receiver = {} as RTCRtpReceiver
  try {
    playback.bindHybridReceiver('video', receiver, vi.fn())
    playback.bindHybridReceiver('video', receiver, vi.fn())
    playback.attachVideoStream({} as MediaStream)
    await vi.waitFor(() => expect(commands).toHaveBeenCalledWith('ready'))
    expect(receiver.transform).toBeDefined()
    expect(playback.snapshotDiagnostics().hybridVideo?.mode).toBe('waiting-idr')
    const frame: NativePresent = { ssrc: 31, rtp: 0, width: 640, height: 360, decodedCount: 1, submitCount: 1, replacedCount: 0, status: 0, ingress: 10, decodeStart: 11, decoded: 12, target: 15, submitted: 13, presented: 16 }
    notice({ data: { kind: 'key', ssrc: frame.ssrc } })
    bridge.event!({ ...frame, status: -203, presented: 0 })
    expect(input.addProcessedFrame).toHaveBeenCalledTimes(0)
    bridge.event!(frame)
    bridge.event!(frame)
    expect(input.addProcessedFrame).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ serverDataKey: 0, feedbackEligible: true }))
    expect(playback.rebuildVideoPlayback()).toBe(true)
    notice({ data: { kind: 'key', ssrc: frame.ssrc } })
    expect(playback.snapshotDiagnostics().hybridVideo?.mode).toBe('waiting-idr')
    notice({ data: { kind: 'wait', reason: 'decoderReset', received: 1, skipped: 0 } })
    notice({ data: { kind: 'key', ssrc: frame.ssrc } })
    bridge.event!({ ...frame, rtp: 1500, submitCount: 2, presented: 33 })
    expect(input.addProcessedFrame).toHaveBeenLastCalledWith(expect.objectContaining({ serverDataKey: 1500 }))
    expect(playback.snapshotDiagnostics().hybridVideo?.timingMs).toEqual(expect.objectContaining({
      samples: 2,
      ingressToDecodeStartP50: 1,
      decodeP50: 1,
      decodeToSubmitP50: 1,
      submitToPresentP50: 3,
      submitToPresentP95: 20,
      ingressToPresentP95: 23,
    }))
    bridge.event!({ ...frame, status: -204, presented: 0 })
    expect(playback.snapshotDiagnostics().hybridVideo?.mode).toBe('failed')
    expect(failure).toHaveBeenCalledTimes(1)
    expect(playback.rebuildVideoPlayback()).toBe(false)
    playback.retryRendering()
    playback.attachVideoStream({} as MediaStream)
    expect(createElement).toHaveBeenCalledTimes(0)
    expect(commands).toHaveBeenCalledWith('stop')
  }
  finally {
    playback.destroy()
  }
})

it('实时画质参数更新会同步下发 native_video_config，且原生截图返回包含正确像素的 canvas', async () => {
  const commands = vi.fn()
  vi.stubGlobal('Worker', class {
    onmessage: unknown
    postMessage = commands
    terminate = vi.fn()
  })
  vi.stubGlobal('RTCRtpScriptTransform', class {})
  vi.stubGlobal('window', new EventTarget())
  vi.stubGlobal('navigator', { mediaDevices: new EventTarget() })

  const putImageData = vi.fn()
  const fakeCanvas = { width: 0, height: 0, getContext: () => ({ putImageData }) } as unknown as HTMLCanvasElement
  vi.stubGlobal('document', { createElement: vi.fn(() => fakeCanvas) })
  vi.stubGlobal('ImageData', class {
    constructor(public data: Uint8ClampedArray, public width: number, public height: number) {}
  })

  // 构造 2x2 RGBA8 二进制截图载荷（8 字节小端宽高头 + 16 字节像素）
  const captureBuf = new ArrayBuffer(8 + 2 * 2 * 4)
  const view = new DataView(captureBuf)
  view.setUint32(0, 2, true)
  view.setUint32(4, 2, true)
  new Uint8Array(captureBuf, 8).set([10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255])

  bridge.call.mockImplementation(async (cmd: string) => {
    if (cmd === 'native_video_clock')
      return performance.now()
    if (cmd === 'native_video_capture')
      return captureBuf
    return undefined
  })

  const config: RendererRuntimeConfig = {
    enabled: true,
    pipelineType: 'webgl2',
    mode: 'webgl2',
    processing: 'cas',
    processingMode: 'quality',
    sharpness: 5,
    debanding: true,
    targetFps: 60,
    format: 'Contain',
    brightness: 105,
    contrast: 110,
    saturation: 115,
  }
  const bus = new TypedEventEmitter<PlayerEvents>()
  const input = { observeFrameFeedbackAvailability: vi.fn(), addProcessedFrame: vi.fn() }
  const playback = new PlaybackService(() => ({} as HTMLElement), input as unknown as InputService, bus, config, deriveRendererAttachSpec(config))
  try {
    playback.bindHybridReceiver('video', {} as RTCRtpReceiver, vi.fn())
    await vi.waitFor(() => expect(commands).toHaveBeenCalledWith('ready'))

    playback.updateRendererConfig({ format: 'Zoom', sharpness: 7, debanding: true, processing: 'usm', saturation: 120 })
    expect(bridge.call).toHaveBeenCalledWith('native_video_config', expect.objectContaining({
      config: expect.objectContaining({
        format: 'Zoom',
        sharpness: 7,
        debanding: true,
        processing: 'usm',
        saturation: 120,
      }),
    }))
    expect(playback.snapshotResources().actualSharpness).toBe(7)

    const canvas = await playback.captureRenderedFrame()
    expect(canvas).toBe(fakeCanvas)
    expect(canvas?.width).toBe(2)
    expect(canvas?.height).toBe(2)
    expect(putImageData).toHaveBeenCalledTimes(1)
  }
  finally {
    playback.destroy()
  }
})

it('页面隐藏或窗口被遮挡持续返回零呈现回执(-203)时不会误判停滞中止，恢复可见后重校准时钟', async () => {
  vi.useFakeTimers()
  try {
    let notice!: (event: { data: unknown }) => void
    const commands = vi.fn()
    vi.stubGlobal('Worker', class {
      get onmessage() { return notice }
      set onmessage(cb: typeof notice) { notice = cb }
      postMessage = commands
      terminate = vi.fn()
    })
    vi.stubGlobal('RTCRtpScriptTransform', class {})
    vi.stubGlobal('window', new EventTarget())
    vi.stubGlobal('navigator', { mediaDevices: new EventTarget() })
    const doc = Object.assign(new EventTarget(), {
      visibilityState: 'visible' as DocumentVisibilityState,
      createElement: vi.fn(),
    })
    vi.stubGlobal('document', doc)
    let clockCalls = 0
    bridge.call.mockImplementation(async (cmd: string) => {
      if (cmd === 'native_video_clock') {
        clockCalls++
        return performance.now()
      }
      return undefined
    })

    const config: RendererRuntimeConfig = { enabled: true, pipelineType: 'video', mode: 'native', processing: 'usm', processingMode: 'quality', sharpness: 0, targetFps: 60, format: 'Contain', brightness: 100, contrast: 100, saturation: 100 }
    const bus = new TypedEventEmitter<PlayerEvents>()
    const failure = vi.fn()
    bus.on('error', failure)
    const input = { observeFrameFeedbackAvailability: vi.fn(), addProcessedFrame: vi.fn() }
    const playback = new PlaybackService(() => ({} as HTMLElement), input as unknown as InputService, bus, config, deriveRendererAttachSpec(config))
    const receiver = {} as RTCRtpReceiver
    try {
      playback.bindHybridReceiver('video', receiver, vi.fn())
      playback.hybridConnected()
      await vi.advanceTimersByTimeAsync(10)
      expect(clockCalls).toBe(5)
      notice({ data: { kind: 'firstInput' } })
      notice({ data: { kind: 'key', ssrc: 42 } })

      for (let i = 1; i <= 16; i++) {
        bridge.event!({ ssrc: 42, rtp: i * 1500, width: 1280, height: 720, decodedCount: i, submitCount: i, replacedCount: 0, status: -203, ingress: i * 500, decodeStart: i * 500, decoded: i * 500, target: i * 500, submitted: i * 500, presented: 0 })
        await vi.advanceTimersByTimeAsync(500)
      }
      expect(failure).not.toHaveBeenCalled()
      expect(playback.snapshotDiagnostics().hybridVideo?.mode).toBe('native')
      const obs = playback.snapshotRendererObservation()
      expect(playback.snapshotDiagnostics().hybridVideo?.undisplayed).toBe(16)
      expect(obs?.sourceWidth).toBe(1280)
      expect(obs?.sourceHeight).toBe(720)
      expect(obs?.resources.realtimeDrawCount).toBe(16)

      doc.visibilityState = 'hidden'
      doc.dispatchEvent(new Event('visibilitychange'))
      await vi.advanceTimersByTimeAsync(10000)
      expect(failure).not.toHaveBeenCalled()
      expect(playback.snapshotDiagnostics().hybridVideo?.mode).toBe('native')

      doc.visibilityState = 'visible'
      doc.dispatchEvent(new Event('visibilitychange'))
      await vi.advanceTimersByTimeAsync(10)
      expect(clockCalls).toBe(10)
      expect(failure).not.toHaveBeenCalled()
    }
    finally {
      playback.destroy()
    }
  }
  finally {
    vi.useRealTimers()
  }
})

it('空间超分配置以 auto 下发给原生后端，并从呈现回执投影 MetalFX/FSR1 激活态与显存占用', async () => {
  const commands = vi.fn()
  const workers: Array<{ onmessage?: (event: { data: unknown }) => void }> = []
  vi.stubGlobal('Worker', class {
    onmessage?: (event: { data: unknown }) => void
    postMessage = commands
    terminate = vi.fn()
    constructor() {
      workers.push(this)
    }
  })
  vi.stubGlobal('RTCRtpScriptTransform', class {})
  vi.stubGlobal('window', new EventTarget())
  vi.stubGlobal('navigator', { mediaDevices: new EventTarget() })
  vi.stubGlobal('document', { createElement: vi.fn() })
  bridge.call.mockImplementation(async (cmd: string) => cmd === 'native_video_clock' ? performance.now() : undefined)

  const config: RendererRuntimeConfig = {
    enabled: true,
    pipelineType: 'webgl2',
    mode: 'webgl2',
    processing: 'cas',
    processingMode: 'quality',
    sharpness: 2,
    targetFps: 60,
    format: 'Contain',
    brightness: 100,
    contrast: 100,
    saturation: 100,
    debanding: false,
  }
  const bus = new TypedEventEmitter<PlayerEvents>()
  const input = { observeFrameFeedbackAvailability: vi.fn(), addProcessedFrame: vi.fn() }
  const playback = new PlaybackService(() => ({} as HTMLElement), input as unknown as InputService, bus, config, deriveRendererAttachSpec(config))
  try {
    playback.bindHybridReceiver('video', {} as RTCRtpReceiver, vi.fn())
    await vi.waitFor(() => expect(commands).toHaveBeenCalledWith('ready'))

    playback.updateRendererConfig({
      superResolutionEnabled: true,
      superResolutionAlgorithm: 'fsr1',
      superResolutionOutputWidth: 2560,
      superResolutionOutputHeight: 1440,
    })
    expect(bridge.call).toHaveBeenCalledWith('native_video_config', expect.objectContaining({
      config: expect.objectContaining({
        superResolutionEnabled: true,
        superResolutionAlgorithm: 'auto',
        superResolutionOutputWidth: 2560,
        superResolutionOutputHeight: 1440,
      }),
    }))

    const openCall = bridge.call.mock.calls.find(([cmd]) => cmd === 'native_video_open')
    const eventsChannel = (openCall?.[1] as { events?: { onmessage?: (frame: unknown) => void } } | undefined)?.events
    workers[0]?.onmessage?.({ data: { kind: 'key', ssrc: 77 } })
    const now = performance.now()
    eventsChannel?.onmessage?.({
      rtp: 90000,
      ssrc: 77,
      width: 1280,
      height: 720,
      decodedCount: 1,
      replacedCount: 0,
      submitCount: 1,
      status: 0,
      ingress: now - 10,
      decodeStart: now - 9,
      decoded: now - 8,
      submitted: now - 6,
      gpuCompleted: now - 3,
      presented: now,
      target: now,
      srActive: 1,
      allocatedTextureBytes: 73_728_000,
    })

    const resources = playback.snapshotResources()
    expect(resources.actualSuperResolutionActive).toBe(true)
    expect(resources.rendererObservation?.hybrid?.srBackend).toBe('metalfx')
    expect(resources.rendererObservation?.hybrid?.allocatedTextureBytes).toBe(73_728_000)

    eventsChannel?.onmessage?.({
      rtp: 91500,
      ssrc: 77,
      width: 2560,
      height: 1440,
      decodedCount: 2,
      replacedCount: 0,
      submitCount: 2,
      status: 0,
      ingress: now + 6,
      decodeStart: now + 7,
      decoded: now + 8,
      submitted: now + 10,
      gpuCompleted: now + 13,
      presented: now + 16,
      target: now + 16,
      srActive: 0,
      allocatedTextureBytes: 0,
    })
    const afterOff = playback.snapshotResources()
    expect(afterOff.actualSuperResolutionActive).toBe(false)
    expect(afterOff.rendererObservation?.hybrid?.srBackend).toBe('off')
    expect(afterOff.rendererObservation?.hybrid?.allocatedTextureBytes).toBe(0)
  }
  finally {
    playback.destroy()
  }
})

it('帧生成配置准确透传，生成帧严禁进入 Xbox 反馈与原帧 FPS，且独立统计 Gen FPS 与原帧解码到呈现均值', async () => {
  let notice!: (event: { data: unknown }) => void
  const commands = vi.fn()
  vi.stubGlobal('Worker', class {
    get onmessage() { return notice }
    set onmessage(cb: typeof notice) { notice = cb }
    postMessage = commands
    terminate = vi.fn()
  })
  vi.stubGlobal('RTCRtpScriptTransform', class {})
  vi.stubGlobal('window', new EventTarget())
  vi.stubGlobal('navigator', { mediaDevices: new EventTarget() })
  vi.stubGlobal('document', { createElement: vi.fn() })
  bridge.call.mockImplementation(async (cmd: string) => cmd === 'native_video_clock' ? 1000 : undefined)

  const config: RendererRuntimeConfig = {
    enabled: true,
    pipelineType: 'video',
    mode: 'native',
    processing: 'usm',
    processingMode: 'quality',
    sharpness: 0,
    targetFps: 60,
    format: 'Contain',
    brightness: 100,
    contrast: 100,
    saturation: 100,
    frameGenerationEnabled: true,
    frameGenerationPreset: 'balanced',
    frameGenerationResolution: '720p',
  }
  const bus = new TypedEventEmitter<PlayerEvents>()
  const presentedEvents: Array<{ frameKind?: string }> = []
  bus.on('media.videoFramePresented', e => presentedEvents.push({ frameKind: e.frameKind }))
  const input = { observeFrameFeedbackAvailability: vi.fn(), addProcessedFrame: vi.fn() }
  const playback = new PlaybackService(() => ({} as HTMLElement), input as unknown as InputService, bus, config, deriveRendererAttachSpec(config))
  const receiver = {} as RTCRtpReceiver
  try {
    playback.bindHybridReceiver('video', receiver, vi.fn())
    await vi.waitFor(() => expect(commands).toHaveBeenCalledWith('ready'))
    expect(bridge.call).toHaveBeenCalledWith('native_video_open', expect.objectContaining({
      config: expect.objectContaining({
        frameGenerationEnabled: true,
        frameGenerationPreset: 'balanced',
        frameGenerationResolution: '720p',
      }),
    }))

    notice({ data: { kind: 'key', ssrc: 99 } })

    // 原帧 1（decodeStart=1010 -> presented=1022 => d2p = 12ms）
    bridge.event!({
      ssrc: 99,
      rtp: 3000,
      width: 1920,
      height: 1080,
      decodedCount: 1,
      replacedCount: 0,
      submitCount: 1,
      status: 0,
      ingress: 1008,
      decodeStart: 1010,
      decoded: 1012,
      submitted: 1014,
      gpuCompleted: 1018,
      presented: 1022,
      target: 1022,
      frameKind: 0,
    })

    // 生成中间帧 G(1,2)：严禁进入 Xbox addProcessedFrame，也不污染原帧延迟均值与 realtimeDrawCount
    bridge.event!({
      ssrc: 99,
      rtp: 6000,
      width: 1920,
      height: 1080,
      decodedCount: 2,
      replacedCount: 0,
      submitCount: 2,
      status: 0,
      ingress: 1024,
      decodeStart: 1025,
      decoded: 1026,
      submitted: 1027,
      gpuCompleted: 1029,
      presented: 1039,
      target: 1039,
      frameKind: 1,
      fgWorkHeight: 720,
      fgGpuMs: 1.45,
      fgSceneCut: 0,
    })

    // 原帧 2（decodeStart=1040 -> presented=1056 => d2p = 16ms；原帧均值应为 (12+16)/2 = 14ms）
    bridge.event!({
      ssrc: 99,
      rtp: 6000,
      width: 1920,
      height: 1080,
      decodedCount: 2,
      replacedCount: 0,
      submitCount: 3,
      status: 0,
      ingress: 1038,
      decodeStart: 1040,
      decoded: 1042,
      submitted: 1046,
      gpuCompleted: 1050,
      presented: 1056,
      target: 1056,
      frameKind: 0,
    })

    expect(input.addProcessedFrame).toHaveBeenCalledTimes(2)
    expect(presentedEvents.map(e => e.frameKind)).toEqual(['original', 'generated', 'original'])

    const obs = playback.snapshotRendererObservation()
    expect(obs?.resources.realtimeDrawCount).toBe(2)
    expect(obs?.hybrid?.presented).toBe(3)
    expect(obs?.hybrid?.originalPresented).toBe(2)
    expect(obs?.hybrid?.generatedPresented).toBe(1)
    expect(obs?.hybrid?.fgWorkHeight).toBe(720)
    expect(obs?.hybrid?.fgGpuMs).toBe(1.45)
    expect(obs?.hybrid?.originalDecodeToPresentMeanMs).toBe(14)

    // 动态关闭帧生成应下发 frameGenerationEnabled: false
    playback.updateRendererConfig({ frameGenerationEnabled: false })
    expect(bridge.call).toHaveBeenCalledWith('native_video_config', expect.objectContaining({
      config: expect.objectContaining({ frameGenerationEnabled: false }),
    }))
  }
  finally {
    playback.destroy()
  }
})
