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
