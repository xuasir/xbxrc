import type { NativeRtcConnectionState, NativeRtcHostEvent, NativeRtcSnapshotResult } from '@shared/rpc/nativeRtc'
import type { NativePresent } from '../../player/domain/hybrid-video'
import type { RuntimeLaunchSpec } from '../types'
import type { RuntimeEvent } from './runtime-contract'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createNativeRuntime } from './native-runtime'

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
    const setSystemHomeMock = vi.fn()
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
        setSystemHome: setSystemHomeMock,
        nowMs: () => nowValue,
        trace: vi.fn(),
      },
    })
    runtime.subscribe(evt => eventsEmitted.push(evt))
    return { runtime, invokeMock, setStreamReadyMock, setSystemHomeMock, nativeRtcRpc, eventsEmitted }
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
    const { runtime, invokeMock, nativeRtcRpc, setSystemHomeMock } = buildHarness()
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
    expect(setSystemHomeMock).toHaveBeenCalledWith(true)
    expect(nativeRtcRpc.sendInputPacket).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(100)
    expect(setSystemHomeMock).toHaveBeenLastCalledWith(false)

    await runtime.stop('done')
  })

  it.each([150, 1000])('holds Home for %dms through the shared native input controller', async (duration) => {
    const { runtime, setSystemHomeMock, nativeRtcRpc } = buildHarness()
    await runtime.launch(createSpec())
    runtime.pressHome(duration)
    expect(setSystemHomeMock).toHaveBeenCalledWith(true)
    expect(nativeRtcRpc.sendInputPacket).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(duration - 1)
    expect(setSystemHomeMock).toHaveBeenCalledTimes(1)
    await vi.advanceTimersByTimeAsync(1)
    expect(setSystemHomeMock).toHaveBeenLastCalledWith(false)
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

  it('extends repeated Home holds and clears them when stopping before the deadline', async () => {
    const { runtime, setSystemHomeMock } = buildHarness()
    runtime.pressHome(100)
    expect(setSystemHomeMock).not.toHaveBeenCalled()
    await runtime.launch(createSpec())
    runtime.pressHome(1000)
    await vi.advanceTimersByTimeAsync(100)
    runtime.pressHome(150)
    await vi.advanceTimersByTimeAsync(149)
    expect(setSystemHomeMock.mock.calls).toEqual([[true], [true]])
    await runtime.stop('user-exit')
    expect(setSystemHomeMock.mock.calls).toEqual([[true], [true], [false]])
    await vi.advanceTimersByTimeAsync(2000)
    expect(setSystemHomeMock).toHaveBeenCalledTimes(3)
  })

  it('reports original-only Gen FPS, keeps startup unmeasured and excludes failed receipts', async () => {
    const { runtime } = buildHarness()
    await runtime.launch({ ...createSpec(), frameGenerationEnabled: true })
    expect((await runtime.snapshotStats()).genFps).toBeUndefined()
    const frame = { rtp: 9000, ssrc: 1, width: 1920, height: 1080, decodedCount: 1, replacedCount: 0, submitCount: 1, status: 0, ingress: 1, decodeStart: 1, decoded: 1, submitted: 1, presented: 1, target: 1, frameKind: 0 }
    for (let i = 0; i < 61; i++) {
      nowValue += 1000 / 60
      channelRef?.onmessage?.({ ...frame, rtp: 9000 + i * 1500, submitCount: i + 1 })
    }
    channelRef?.onmessage?.({ ...frame, frameKind: 1, status: -203 })
    const stats = await runtime.snapshotStats()
    expect(stats.presentFps).toBeCloseTo(60, 0)
    expect(stats.genFps).toBeCloseTo(60, 0)
    nowValue += 2100
    expect((await runtime.snapshotStats()).genFps).toBe(0)
  })

  it('forwards frame generation config and reports total presented Gen FPS with original latency', async () => {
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
    expect(stats.genFps).toBeGreaterThan(35)
    expect(stats.genFps).toBeLessThan(46)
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

  it('saves native screenshot directly without base64 and closes titleinfo / SystemUI text loop', async () => {
    const { runtime, invokeMock, nativeRtcRpc, eventsEmitted } = buildHarness()
    await runtime.launch(createSpec())

    eventListener?.({
      kind: 'titleInfoChanged',
      sessionId: 'native-session-1',
      titleIdHex: '1b849b2f',
      titleId: 0x1B84_9B2F,
    })
    expect(eventsEmitted).toContainEqual({
      type: 'titleInfoChanged',
      titleIdHex: '1b849b2f',
      titleId: 0x1B84_9B2F,
    })

    const saved = await runtime.saveRenderedScreenshot?.({ titleName: 'Halo Infinite' })
    expect(saved).toBe(true)
    expect(invokeMock).toHaveBeenCalledWith('native_video_save_screenshot', expect.objectContaining({
      titleName: 'Halo Infinite',
      xboxTitleId: '1b849b2f',
    }))

    eventListener?.({
      kind: 'systemUiTransaction',
      sessionId: 'native-session-1',
      id: 'tx-vk-1',
      target: '/streaming/systemUi/messages/ShowVirtualKeyboard',
      content: '{}',
    })
    expect(eventsEmitted).toContainEqual({
      type: 'systemUiTransaction',
      id: 'tx-vk-1',
      target: '/streaming/systemUi/messages/ShowVirtualKeyboard',
      content: '{}',
    })

    const sent = await runtime.sendText?.('hello xbox')
    expect(sent).toBe(true)
    expect(nativeRtcRpc.sendText).toHaveBeenCalledWith({
      id: 'tx-vk-1',
      text: 'hello xbox',
    })

    const txSent = await runtime.sendTransaction?.('tx-2', { canceled: true })
    expect(txSent).toBe(true)
    expect(nativeRtcRpc.sendTransaction).toHaveBeenCalledWith({
      id: 'tx-2',
      data: { canceled: true },
    })

    await runtime.stop('done')
  })

  it('projects six-dimensional supervision, video pipeline P95/SR/FG metrics, and triggers reconnect on reconnectRequested', async () => {
    const { runtime, nativeRtcRpc, eventsEmitted } = buildHarness()
    await runtime.launch({ ...createSpec(), frameGenerationEnabled: true })

    const snap = createHealthSnapshot('native-session-1')
    snap.health!.stats.audioPlayout.localAudioTrackBound = false
    snap.channels = {
      input: 'open',
      control: 'open',
      chat: 'open',
      message: 'open',
      messageHandshakeSent: true,
      messageHandshakeAcked: true,
      controlAuthorized: true,
      inputBootstrapped: true,
    }
    snap.supervision = {
      recoveryOwnerState: 'degraded-serving',
      recoveryRfcFaultDomain: 'displaySupply',
      primaryIssueChain: 'display:supplyStarved',
      videoHealth: 'displaySupplyStarved',
      presentationHealth: 'degraded',
      networkPressure: 'elevated',
      stallThresholdMs: 1200,
      decodePressureSustainedMs: 450,
      hasInboundProgress: true,
      displayRecoveryActive: true,
      connectionRecoveryActive: false,
      connectionRecoveryExhausted: false,
      activeAudioJitterMinMs: 40,
      activeVideoJitterMinMs: 60,
      lastActionLevel: 'L2',
      lastActionKind: 'rebuildDisplayPipeline',
      lastActionReason: 'present-tail-stalled',
      totalRecoveryActions: 2,
      inboundFpsAvg: 59.8,
      decodeFpsAvg: 58.2,
      presentFpsAvg: 44.5,
      lossAvg: 0.015,
      rttMsAvg: 21,
      jitterMsAvg: 3.2,
      videoPipeline: {
        renderEpoch: 2,
        surfaceRevision: 3,
        overlayVisible: true,
        srActiveBackend: 'metalfx',
        sourceFpsEstimate: 60,
        sourceGapCount: 4,
        displayRefreshHz: 120,
        presentTailP95Ms: 8.4,
        prepareCostP95Ms: 1.9,
        allocatedTextureBytes: 33_554_432,
        textureBudgetBytes: 134_217_728,
        fgEnabled: true,
        fgMode: 'balanced',
        fgWorkHeight: 720,
        fgDegradeLevel: 0,
        fgGeneratedPresentedCount: 50,
        fgOriginalPresentedCount: 100,
        fgGeneratedFailedCount: 2,
        fgLastGpuMs: 2.3,
      },
    }
    nativeRtcRpc.getSnapshot.mockResolvedValueOnce(snap)

    const stats = await runtime.snapshotStats()
    expect(stats.recoveryOwnerState).toBe('degraded-serving')
    expect(stats.recoveryRfcFaultDomain).toBe('displaySupply')
    expect(stats.primaryIssueChain).toBe('display:supplyStarved')
    expect(stats.videoHealth).toBe('displaySupplyStarved')
    expect(stats.presentationHealth).toBe('degraded')
    expect(stats.lastRecoveryActionLevel).toBe('L2')
    expect(stats.lastRecoveryAction).toBe('rebuildDisplayPipeline')
    expect(stats.lastRecoveryReason).toBe('present-tail-stalled')
    expect(stats.recoveryCause).toBe('renderStarvation')
    expect(stats.bandwidthState).toBe('warning')
    expect(stats.bandwidthAction).toBe('playbackRebuild')
    expect(stats.networkPacketLossRatio).toBeCloseTo(0.015, 4)
    expect(stats.jitterBufferMs).toBe(60)
    expect(stats.renderPipelineType).toBe('metal')
    expect(stats.renderSuperResolutionActive).toBe(true)
    expect(stats.renderSuperResolutionAlgorithm).toBe('metalfx')
    expect(stats.renderDisplayRefreshHz).toBe(120)
    expect(stats.rendererTiming?.interval.p95Ms).toBe(8.4)
    expect(stats.fgWorkHeight).toBe(720)
    expect(stats.latestDecisionSummary).toContain('displaySupply')
    nowValue += 1000
    snap.supervision.videoPipeline!.fgOriginalPresentedCount += 60
    snap.supervision.videoPipeline!.fgGeneratedPresentedCount += 50
    nativeRtcRpc.getSnapshot.mockResolvedValueOnce(snap)
    const measured = await runtime.snapshotStats()
    expect(measured.presentFps).toBe(60)
    expect(measured.genFps).toBe(110)
    expect(measured.rendererSubmitFps).toBe(110)
    expect(measured.fgGpuMs).toBe(2.3)
    nowValue += 1000
    snap.supervision.videoPipeline!.surfaceRevision++
    nativeRtcRpc.getSnapshot.mockResolvedValueOnce(snap)
    expect((await runtime.snapshotStats()).genFps).toBeUndefined()

    // G7: when localAudioTrackBound is false, setMicrophoneEnabled reports false
    nativeRtcRpc.setMicrophoneEnabled.mockResolvedValueOnce(snap)
    const micBoundFalse = await runtime.setMicrophoneEnabled(true)
    expect(micBoundFalse).toBe(false)

    // L3 reconnectRequested triggers reconnect once (deduplicated)
    eventListener?.({ kind: 'reconnectRequested', sessionId: 'native-session-1', reason: 'ice-transport-failed' })
    eventListener?.({ kind: 'reconnectRequested', sessionId: 'native-session-1', reason: 'ice-transport-failed' })
    for (let i = 0; i < 12; i++) {
      await Promise.resolve()
    }
    expect(eventsEmitted).toContainEqual({ type: 'phaseChanged', phase: 'reconnecting' })
    expect(nativeRtcRpc.closeSession).toHaveBeenCalledTimes(1)
    expect(nativeRtcRpc.startSession).toHaveBeenCalledTimes(2)

    await runtime.stop('done')
  })
})
