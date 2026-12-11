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
  bridge.call.mockImplementation(async (cmd: string) => cmd === 'mac_hybrid_clock' ? performance.now() : undefined)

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
      if (cmd === 'mac_hybrid_clock') {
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

      // 窗口被遮挡（页面仍 visible，但持续返回 -203 且 decodedCount 推进）超过 8 秒不判死。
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

      // 切换为隐藏 10 秒，同样不判死；切回可见后触发时钟重校准。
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
