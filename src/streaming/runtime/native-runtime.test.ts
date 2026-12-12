import type { NativeRtcConnectionState, NativeRtcHostEvent, NativeRtcSnapshotResult } from '@shared/rpc/nativeRtc'
import type { NativePresent } from '../../player/domain/hybrid-video'
import type { RuntimeLaunchSpec } from '../types'
import type { RuntimeEvent } from './runtime-contract'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createNativeRuntime, encodeXboxHomeInputPacket } from './native-runtime'

function createSpec(id = 'native-session-1'): RuntimeLaunchSpec {
  return {
    sessionId: id,
    targetType: 'home',
    turnSource: 'none',
    runtime: {
      mode: 'webrtc-direct',
      turnServer: null,
      microphone: 'browser',
      microphoneStartWithSession: false,
    },
    render: {
      displayOptions: { sharpness: 2, saturation: 105, contrast: 100, brightness: 100, debanding: false },
      enableAudioControl: true,
      videoFormat: 'Contain',
    },
  } as RuntimeLaunchSpec
}

function createHealthSnapshot(sessionId: string): NativeRtcSnapshotResult {
  return {
    activeSessionId: sessionId,
    backendName: 'libwebrtc',
    health: {
      connectionState: 'connected',
      stats: {
        videoFramesReceived: 120,
        videoFramesDecoded: 120,
        videoFramesDropped: 1,
        videoKeyFramesDecoded: 2,
        videoPliCount: 0,
        videoNackCount: 0,
        videoFirCount: 0,
        videoBytesReceived: 2_500_000,
        audioBytesReceived: 120_000,
        videoPacketsLost: 3,
        videoJitterMs: 2.4,
        currentRttMs: 18,
        availableIncomingBitrateBps: 15_000_000,
        videoBitrateKbps: 12_000,
        audioPlayout: {
          recordingActive: true,
          muted: false,
          volume: 0.8,
        },
      },
      recovery: {
        cleanAnchorCommitted: true,
        displayStable: true,
        recoveryCount: 0,
      },
    },
    channels: null,
    videoFramesForwarded: 120,
    droppedExpiredFeedback: 0,
    currentTitleId: null,
  }
}

describe('createNativeRuntime', () => {
  let nowValue = 1000
  let eventListener: ((event: NativeRtcHostEvent) => void) | null = null
  let channelRef: { onmessage: ((frame: NativePresent) => void) | null } | null = null

  beforeEach(() => {
    vi.useFakeTimers()
    nowValue = 1000
    eventListener = null
    channelRef = null
  })

  afterEach(() => {
    vi.clearAllTimers()
    vi.useRealTimers()
  })

  function buildHarness() {
    const invokeMock = vi.fn(async () => undefined)
    const setStreamReadyMock = vi.fn()
    const nativeRtcRpc = {
      getCapabilities: vi.fn(),
      startSession: vi.fn(async () => ({
        sessionId: 'native-session-1',
        backendName: 'libwebrtc',
        localOfferSdp: 'v=0',
        remoteAnswerApplied: true,
        connectionState: 'connecting' as NativeRtcConnectionState,
      })),
      closeSession: vi.fn(async () => ({ closed: true, sessionId: 'native-session-1' })),
      getSnapshot: vi.fn(async () => createHealthSnapshot('native-session-1')),
      updateControls: vi.fn(async () => createHealthSnapshot('native-session-1')),
      setMicrophoneEnabled: vi.fn(async ({ enabled }: { enabled: boolean }) => {
        const snap = createHealthSnapshot('native-session-1')
        snap.health!.stats.audioPlayout.recordingActive = enabled
        return snap
      }),
      sendInputPacket: vi.fn(async () => ({ accepted: true })),
      sendGamepadChanged: vi.fn(async () => ({ sent: true })),
      sendTransaction: vi.fn(async () => ({ sent: true })),
      sendText: vi.fn(async () => ({ sent: true })),
      updateViewport: vi.fn(async () => ({ sent: true })),
      requestKeyframe: vi.fn(async () => ({ requested: true })),
    }
    const eventsEmitted: RuntimeEvent[] = []
    const runtime = createNativeRuntime({
      playerElementId: 'stream-page-video',
      initialAudioVolume: 1,
      deps: {
        invoke: invokeMock as never,
        createChannel: () => {
          const ch = { onmessage: null as ((frame: NativePresent) => void) | null }
          channelRef = ch
          return ch as never
        },
        nativeRtcRpc: nativeRtcRpc as never,
        subscribeNativeRtcEvent: (listener) => {
          eventListener = listener
          return () => {
            if (eventListener === listener)
              eventListener = null
          }
        },
        setStreamReady: setStreamReadyMock,
        nowMs: () => nowValue,
        trace: vi.fn(),
      },
    })
    runtime.subscribe(evt => eventsEmitted.push(evt))
    return { runtime, invokeMock, setStreamReadyMock, nativeRtcRpc, eventsEmitted }
  }

  it('opens native_video surface, starts nativeRtc session, emits connected/mediaReady and cleans up on stop', async () => {
    const { runtime, invokeMock, setStreamReadyMock, nativeRtcRpc, eventsEmitted } = buildHarness()
    await runtime.launch(createSpec())

    expect(invokeMock).toHaveBeenCalledWith('native_video_open', expect.objectContaining({
      epoch: expect.any(Number),
      config: expect.objectContaining({ sharpness: 2, saturation: 105 }),
    }))
    expect(nativeRtcRpc.startSession).toHaveBeenCalledWith(expect.objectContaining({
      sessionId: 'native-session-1',
      channel: 'xhome',
      autoSignal: true,
    }))

    eventListener?.({ kind: 'connectionStateChanged', sessionId: 'native-session-1', state: 'connected' })
    expect(setStreamReadyMock).toHaveBeenCalledWith(true)
    expect(eventsEmitted).toContainEqual({ type: 'connectionStateChanged', state: 'connected' })

    nowValue = 1100
    channelRef?.onmessage?.({
      rtp: 90000,
      ssrc: 1,
      width: 1920,
      height: 1080,
      decodedCount: 1,
      replacedCount: 0,
      submitCount: 1,
      status: 0,
      ingress: 100,
      decodeStart: 101,
      decoded: 103.5,
      submitted: 104,
      presented: 106,
      target: 106,
      frameKind: 0,
    })

    expect(eventsEmitted).toContainEqual(expect.objectContaining({
      type: 'presentationMilestoneChanged',
      milestone: 'mediaReady',
      stage: 'firstPresented',
    }))
    expect(eventsEmitted).toContainEqual({ type: 'frameReady', fresh: true })

    const stats = await runtime.snapshotStats()
    expect(stats.resolution).toBe('1920x1080')
    expect(stats.rtt).toBe('18 ms')
    expect(stats.br).toBe('12.0 Mbps')
    expect(stats.decode).toBe('2.5 ms')
    expect(stats.videoHealth).toBe('healthy')

    await runtime.stop('user-exit')
    expect(setStreamReadyMock).toHaveBeenLastCalledWith(false)
    expect(nativeRtcRpc.closeSession).toHaveBeenCalledWith({ sessionId: 'native-session-1' })
    expect(invokeMock).toHaveBeenCalledWith('native_video_close', expect.objectContaining({ epoch: expect.any(Number) }))
  })

  it('forwards display updates, audio volume, microphone toggle, keyframe retry, and home button pulse', async () => {
    const { runtime, invokeMock, nativeRtcRpc } = buildHarness()
    await runtime.launch(createSpec())

    runtime.applyDisplayState({
      displayOptions: { sharpness: 5, saturation: 110, contrast: 100, brightness: 100, debanding: true },
      render: {
        displayOptions: { sharpness: 5, saturation: 110, contrast: 100, brightness: 100, debanding: true },
        enableAudioControl: true,
        videoFormat: 'Zoom',
      },
      superResolutionExperimental: true,
    })
    expect(invokeMock).toHaveBeenCalledWith('native_video_config', expect.objectContaining({
      config: expect.objectContaining({
        format: 'Zoom',
        sharpness: 5,
        debanding: true,
        superResolutionEnabled: true,
      }),
    }))

    runtime.setAudioVolume(0.4)
    expect(nativeRtcRpc.updateControls).toHaveBeenCalledWith({ audioVolume: 0.4, audioMuted: false })

    const mic = await runtime.setMicrophoneEnabled(true)
    expect(mic).toBe(true)
    expect(nativeRtcRpc.setMicrophoneEnabled).toHaveBeenCalledWith({ enabled: true })

    runtime.retryRendering?.()
    expect(nativeRtcRpc.requestKeyframe).toHaveBeenCalledWith({ reason: 'user-retry-rendering' })

    runtime.pressHome(100)
    expect(nativeRtcRpc.sendInputPacket).toHaveBeenCalledTimes(1)
    const firstPayload = (nativeRtcRpc.sendInputPacket.mock.calls[0] as unknown as [{ payload: number[] }])[0].payload
    expect(firstPayload).toHaveLength(38)
    expect(firstPayload[16]).toBe(2) // Home bitmask = 2

    await vi.advanceTimersByTimeAsync(100)
    expect(nativeRtcRpc.sendInputPacket).toHaveBeenCalledTimes(2)
    const secondPayload = (nativeRtcRpc.sendInputPacket.mock.calls[1] as unknown as [{ payload: number[] }])[0].payload
    expect(secondPayload[16]).toBe(0) // Released

    await runtime.stop('done')
  })

  it('closes native_video surface when nativeRtc.startSession rejects', async () => {
    const { runtime, invokeMock, nativeRtcRpc } = buildHarness()
    nativeRtcRpc.startSession.mockRejectedValueOnce(new Error('offer failed'))

    await expect(runtime.launch(createSpec())).rejects.toThrow('offer failed')
    expect(invokeMock).toHaveBeenCalledWith('native_video_close', expect.objectContaining({ epoch: expect.any(Number) }))
  })

  it('reconciles connected state from healthSnapshot when connectionStateChanged was missed', async () => {
    const { runtime, setStreamReadyMock, eventsEmitted } = buildHarness()
    await runtime.launch(createSpec())

    const snap = createHealthSnapshot('native-session-1')
    eventListener?.({
      kind: 'healthSnapshot',
      sessionId: 'native-session-1',
      health: snap.health!,
      channels: {
        input: 'open',
        control: 'open',
        chat: 'open',
        message: 'open',
        messageHandshakeSent: true,
        messageHandshakeAcked: true,
        controlAuthorized: true,
        inputBootstrapped: true,
      },
      videoFramesForwarded: 120,
    })

    expect(setStreamReadyMock).toHaveBeenCalledWith(true)
    expect(eventsEmitted).toContainEqual({ type: 'connectionStateChanged', state: 'connected' })

    await runtime.stop('done')
  })

  it('does not downgrade connected state back to connecting after startSession resolves', async () => {
    const { runtime, nativeRtcRpc, eventsEmitted } = buildHarness()
    nativeRtcRpc.startSession.mockImplementationOnce(async () => {
      eventListener?.({ kind: 'connectionStateChanged', sessionId: 'native-session-1', state: 'connected' })
      return {
        sessionId: 'native-session-1',
        backendName: 'libwebrtc',
        localOfferSdp: 'v=0',
        remoteAnswerApplied: true,
        connectionState: 'new' as const,
      }
    })

    await runtime.launch(createSpec())

    const connectionEvents = eventsEmitted.filter(
      (event): event is Extract<RuntimeEvent, { type: 'connectionStateChanged' }> => event.type === 'connectionStateChanged',
    )
    expect(connectionEvents).toEqual([{ type: 'connectionStateChanged', state: 'connected' }])

    await runtime.stop('done')
  })

  it('encodes 38-byte Xbox home packet matching protocol contract', () => {
    const packet = encodeXboxHomeInputPacket(7, 123.5, true)
    expect(packet).toHaveLength(38)
    expect(packet[0]).toBe(2) // ReportType::Gamepad
    expect(packet[1]).toBe(0)
    expect(packet[2]).toBe(7) // sequence LE
    expect(packet[14]).toBe(1) // gamepad count
    expect(packet[16]).toBe(2) // Home button bit
  })

  it('forwards frame generation config and isolates generated receipts into genFps and frameLatencyMs', async () => {
    const { runtime, invokeMock } = buildHarness()
    const spec = {
      ...createSpec(),
      frameGenerationEnabled: true,
      frameGenerationPreset: 'lowLatency' as const,
      frameGenerationResolution: '720p' as const,
    }
    await runtime.launch(spec)
    expect(invokeMock).toHaveBeenCalledWith('native_video_open', expect.objectContaining({
      config: expect.objectContaining({
        frameGenerationEnabled: true,
        frameGenerationPreset: 'lowLatency',
        frameGenerationResolution: '720p',
      }),
    }))

    for (let i = 0; i < 6; i++) {
      nowValue += 33.3
      channelRef?.onmessage?.({
        rtp: 9000 + i * 3000,
        ssrc: 1,
        width: 1920,
        height: 1080,
        decodedCount: i + 1,
        replacedCount: 0,
        submitCount: i * 2 + 1,
        status: 0,
        ingress: nowValue - 20,
        decodeStart: nowValue - 18,
        decoded: nowValue - 15,
        submitted: nowValue - 12,
        presented: nowValue,
        target: nowValue,
        frameKind: 0,
      })
      nowValue += 16.7
      channelRef?.onmessage?.({
        rtp: 9000 + i * 3000 + 1500,
        ssrc: 1,
        width: 1920,
        height: 1080,
        decodedCount: i + 1,
        replacedCount: 0,
        submitCount: i * 2 + 2,
        status: 0,
        ingress: nowValue - 10,
        decodeStart: nowValue - 10,
        decoded: nowValue - 10,
        submitted: nowValue - 5,
        presented: nowValue,
        target: nowValue,
        frameKind: 1,
        fgWorkHeight: 720,
        fgGpuMs: 2.3,
      })
    }

    const stats = await runtime.snapshotStats()
    expect(stats.presentFps).toBeGreaterThan(15)
    expect(stats.presentFps).toBeLessThan(26)
    expect(stats.genFps).toBeGreaterThan(15)
    expect(stats.genFps).toBeLessThan(26)
    expect(stats.frameLatencyMs).toBeCloseTo(17.4, 1)
    expect(stats.fgWorkHeight).toBe(720)
    expect(stats.fgGpuMs).toBe(2.3)

    runtime.applyDisplayState({
      displayOptions: spec.render.displayOptions,
      render: spec.render,
      frameGenerationEnabled: false,
      frameGenerationPreset: 'balanced',
      frameGenerationResolution: 'auto',
    })
    expect(invokeMock).toHaveBeenCalledWith('native_video_config', expect.objectContaining({
      config: expect.objectContaining({
        frameGenerationEnabled: false,
        frameGenerationPreset: 'balanced',
        frameGenerationResolution: 'auto',
      }),
    }))
    await runtime.stop('done')
  })
})
