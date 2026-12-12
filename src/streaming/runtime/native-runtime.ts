import type { NativeRtcHostEvent, NativeRtcSnapshotResult, NativeRtcVideoDiagnosticsSummary } from '@shared/rpc/nativeRtc'
import type { StreamStats } from '../media'
import type { NativePresent, NativeVideoRenderConfigPayload } from '../native-video'
import type { RuntimeLaunchSpec } from '../types'
import type { ConnectionRecoveryOperation } from './connection-recovery'
import type {
  RuntimeDisplayState,
  RuntimeEvent,
  RuntimePort,
  StreamRenderState,
  StreamRuntimePhase,
  StreamRuntimeReconnectReason,
} from './runtime-contract'
import { Channel, invoke } from '@tauri-apps/api/core'
import { events } from '../../services/events'
import { rpc } from '../../services/rpc'
import { recordStreamTrace } from '../../services/runtime-trace'
import { inputController } from '../../shared/gamepad/runtime'
import { monotonicNowMs } from '../clock'
import { normalizeDisplayOptions } from '../utils'

function resolveSuperResolutionUserIntent(input: { superResolutionPreference?: string, displaySuperResolutionExperimental?: boolean }): boolean {
  return input.displaySuperResolutionExperimental ?? input.superResolutionPreference === 'fsr1Experimental'
}

const PRESENT_FPS_WINDOW_MS = 2_000
const RESIZE_DEBOUNCE_MS = 150

export interface NativeRuntimeDeps {
  invoke: typeof invoke
  createChannel: () => Channel<NativePresent>
  nativeRtcRpc: typeof rpc.nativeRtc
  subscribeNativeRtcEvent: (listener: (event: NativeRtcHostEvent) => void) => () => void
  setStreamReady: (ready: boolean) => void
  setSystemHome: (pressed: boolean) => void
  nowMs: () => number
  trace: (event: string, payload: Record<string, unknown>, sessionId?: string | null) => void
}

export interface CreateNativeRuntimeOptions {
  playerElementId: string
  initialAudioVolume?: number
  deps?: Partial<NativeRuntimeDeps>
}

function defaultDeps(): NativeRuntimeDeps {
  return {
    invoke,
    createChannel: () => new Channel<NativePresent>(),
    nativeRtcRpc: rpc.nativeRtc,
    subscribeNativeRtcEvent: listener => events.on('nativeRtc.event', listener),
    setStreamReady: ready => inputController.setStreamReady(ready),
    setSystemHome: pressed => inputController.setSystemHome(pressed),
    nowMs: monotonicNowMs,
    trace: (event, payload, sessionId) => {
      void recordStreamTrace('runtimeHost', {
        event,
        sessionId: sessionId ?? null,
        payload: { source: 'native-runtime', ...payload },
      }).catch(() => {})
    },
  }
}

export function decodeNativeCaptureToCanvas(payload: ArrayBuffer | Uint8Array): HTMLCanvasElement | null {
  const bytes = payload instanceof Uint8Array ? payload : new Uint8Array(payload)
  if (bytes.byteLength < 8)
    return null
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const width = view.getUint32(0, true)
  const height = view.getUint32(4, true)
  const expected = width * height * 4
  if (width < 1 || height < 1 || bytes.byteLength < 8 + expected)
    return null
  if (typeof document === 'undefined' || typeof ImageData === 'undefined')
    return null
  const canvas = document.createElement('canvas')
  canvas.width = width
  canvas.height = height
  const ctx = canvas.getContext('2d')
  if (!ctx)
    return null
  const pixels = new Uint8ClampedArray(bytes.buffer, bytes.byteOffset + 8, expected)
  ctx.putImageData(new ImageData(pixels.slice(), width, height), 0, 0)
  return canvas
}

export function buildNativeVideoConfigFromDisplayState(
  state: RuntimeDisplayState,
  superResolutionOverride?: boolean,
): NativeVideoRenderConfigPayload {
  const normalized = normalizeDisplayOptions(state.displayOptions)
  const srEnabled = superResolutionOverride ?? resolveSuperResolutionUserIntent({
    superResolutionPreference: state.render.superResolutionPreference,
    displaySuperResolutionExperimental: state.superResolutionExperimental,
  })
  const processing = state.render.fallbackProcessing === 'cas' ? 'cas' : 'usm'
  const fgEnabled = state.render.pipelinePreference !== 'video' && state.frameGenerationEnabled === true
  return {
    format: state.render.videoFormat || undefined,
    sharpness: normalized.sharpness,
    sharpenStrength: normalized.sharpness > 0 ? Math.min(1, normalized.sharpness / 10) : 0,
    processing,
    saturation: normalized.saturation,
    contrast: normalized.contrast,
    brightness: normalized.brightness,
    debanding: normalized.debanding === true,
    superResolutionEnabled: srEnabled,
    superResolutionAlgorithm: srEnabled ? 'auto' : undefined,
    frameGenerationEnabled: fgEnabled,
    frameGenerationPreset: state.frameGenerationPreset ?? 'balanced',
    frameGenerationResolution: state.frameGenerationResolution ?? 'auto',
  }
}

function readViewportDimensions(playerElementId: string): { width: number, height: number } {
  if (typeof document !== 'undefined') {
    const el = document.getElementById(playerElementId)
    if (el && el.clientWidth >= 320 && el.clientHeight >= 180) {
      return {
        width: Math.round(el.clientWidth),
        height: Math.round(el.clientHeight),
      }
    }
  }
  if (typeof window !== 'undefined' && window.innerWidth >= 320 && window.innerHeight >= 180) {
    return {
      width: Math.round(window.innerWidth),
      height: Math.round(window.innerHeight),
    }
  }
  return { width: 1920, height: 1080 }
}

function nextVideoEpoch(): number {
  if (typeof crypto !== 'undefined' && typeof crypto.getRandomValues === 'function') {
    const value = crypto.getRandomValues(new Uint32Array(1))[0]
    if (value && value > 0)
      return value
  }
  return Math.max(1, Math.floor(Math.random() * 0x7FFF_FFFF))
}

function buildNativeRenderState(config: NativeVideoRenderConfigPayload, srActive: boolean, pending = false): StreamRenderState {
  const srEnabled = config.superResolutionEnabled === true
  return {
    engine: 'passthrough',
    superResolution: srEnabled,
    superResolutionActive: srEnabled && srActive,
    frameGeneration: config.frameGenerationEnabled === true,
    sharpening: config.sharpness > 0 ? (config.processing === 'cas' ? 'clear' : 'soft') : undefined,
    pending,
  }
}

export function createNativeRuntime(options: CreateNativeRuntimeOptions): RuntimePort {
  const deps: NativeRuntimeDeps = {
    ...defaultDeps(),
    ...(options.deps ?? {}),
  }
  const listeners = new Set<(event: RuntimeEvent) => void>()

  let generation = 0
  let activeSessionId: string | null = null
  let lastLaunchSpec: RuntimeLaunchSpec | null = null
  let videoEpoch = 0
  let nativeVideoOpened = false
  let disposeNativeEvent: (() => void) | null = null
  let removeResizeListener: (() => void) | null = null
  let resizeTimer: ReturnType<typeof setTimeout> | null = null
  let homeReleaseTimer: ReturnType<typeof setTimeout> | null = null
  let homePressed = false

  let currentAudioVolume = Math.max(0, Math.min(1, options.initialAudioVolume ?? 1))
  let currentConfig: NativeVideoRenderConfigPayload | null = null
  let currentConfigDigest = ''
  let launchStartedAtMs: number | null = null
  let connectedAtMs: number | null = null
  let mediaReadyAtMs: number | null = null
  let firstFrameEmitted = false
  let reconnectInFlight = false
  let lastConnectionState: RTCPeerConnectionState = 'new'
  let videoWidth = 0
  let videoHeight = 0
  let lastPresent: NativePresent | null = null
  let presentTimestamps: number[] = []
  let generatedPresentTimestamps: number[] = []
  let originalDecodeToPresentSamples: number[] = []
  let lastFgWorkHeight: number | undefined
  let lastFgGpuMs: number | undefined
  let lastSnapshot: NativeRtcSnapshotResult | null = null
  let currentTitleId: string | null = null
  let pendingTextTransactionId: string | null = null
  let textTransactionSequence = 0
  let prevPresentationSample: { atMs: number, video: NativeRtcVideoDiagnosticsSummary, fgEnabled: boolean } | null = null
  let prevStatsSample: {
    atMs: number
    decoded: number
    received: number
    videoBytes: number
    audioBytes: number
  } | null = null

  function emit(event: RuntimeEvent): void {
    for (const listener of listeners) {
      try {
        listener(event)
      }
      catch {
        // 单个监听者异常不得阻断其他监听者接收生命周期事件
      }
    }
  }

  function emitPhase(phase: StreamRuntimePhase): void {
    emit({ type: 'phaseChanged', phase })
  }

  function clearTimersAndListeners(): void {
    if (resizeTimer !== null) {
      clearTimeout(resizeTimer)
      resizeTimer = null
    }
    if (homeReleaseTimer !== null) {
      clearTimeout(homeReleaseTimer)
      homeReleaseTimer = null
    }
    releaseHome()
    removeResizeListener?.()
    removeResizeListener = null
    disposeNativeEvent?.()
    disposeNativeEvent = null
  }

  function computeWindowFps(timestamps: number[], nowMs: number): number {
    const cutoff = nowMs - PRESENT_FPS_WINDOW_MS
    while (timestamps.length > 0 && timestamps[0]! < cutoff) {
      timestamps.shift()
    }
    if (timestamps.length < 2) {
      return timestamps.length > 0 ? 1 : 0
    }
    const spanMs = Math.max(250, nowMs - timestamps[0]!)
    return Number((((timestamps.length - 1) * 1000) / spanMs).toFixed(1))
  }

  function handleConnectionState(state: RTCPeerConnectionState, token: number): void {
    if (token !== generation || state === lastConnectionState)
      return
    lastConnectionState = state
    if (state === 'connecting') {
      emitPhase('connecting')
    }
    if (state === 'connected') {
      connectedAtMs ??= deps.nowMs()
      deps.setStreamReady(true)
      emit({
        type: 'presentationMilestoneChanged',
        milestone: 'connected',
        connectedAtMs,
        mediaReadyAtMs,
        stage: 'connected',
      })
    }
    else if (state === 'failed' || state === 'closed') {
      deps.setStreamReady(false)
      emit({
        type: 'presentationMilestoneChanged',
        milestone: state,
        connectedAtMs,
        mediaReadyAtMs,
        stage: state,
      })
    }
    emit({ type: 'connectionStateChanged', state })
  }

  function handlePresentReceipt(frame: NativePresent, token: number): void {
    if (token !== generation)
      return
    lastPresent = frame
    if (frame.width > 0 && frame.height > 0) {
      videoWidth = frame.width
      videoHeight = frame.height
    }
    const isOriginal = (frame.frameKind ?? 0) === 0
    const nowMs = deps.nowMs()
    if (frame.status === 0 && frame.presented > 0) {
      const bucket = isOriginal ? presentTimestamps : generatedPresentTimestamps
      bucket.push(nowMs)
      const cutoff = nowMs - PRESENT_FPS_WINDOW_MS
      while (bucket.length > 0 && bucket[0]! < cutoff) {
        bucket.shift()
      }
      if (isOriginal && frame.decoded > 0 && frame.presented >= frame.decoded) {
        originalDecodeToPresentSamples.push(frame.presented - frame.decoded)
        if (originalDecodeToPresentSamples.length > 60) {
          originalDecodeToPresentSamples.shift()
        }
      }
    }
    if ((frame.fgWorkHeight ?? 0) > 0) {
      lastFgWorkHeight = frame.fgWorkHeight
    }
    if (frame.fgGpuMs !== undefined && Number.isFinite(frame.fgGpuMs) && frame.fgGpuMs > 0) {
      lastFgGpuMs = frame.fgGpuMs
    }
    if (!firstFrameEmitted && frame.status === 0 && frame.presented > 0) {
      firstFrameEmitted = true
      mediaReadyAtMs = nowMs
      emit({
        type: 'presentationMilestoneChanged',
        milestone: 'mediaReady',
        connectedAtMs,
        mediaReadyAtMs,
        stage: 'firstPresented',
      })
      if (currentConfig) {
        emit({
          type: 'renderStateChanged',
          state: buildNativeRenderState(currentConfig, (frame.srActive ?? 0) > 0, false),
        })
      }
    }

    emit({ type: 'frameReady', fresh: isOriginal })
  }

  function bindResizeObserver(token: number): void {
    if (typeof window === 'undefined' || typeof window.addEventListener !== 'function')
      return
    const onResize = () => {
      if (token !== generation || !activeSessionId)
        return
      if (resizeTimer !== null)
        clearTimeout(resizeTimer)
      resizeTimer = setTimeout(() => {
        resizeTimer = null
        if (token !== generation || !activeSessionId)
          return
        const viewport = readViewportDimensions(options.playerElementId)
        void deps.nativeRtcRpc.updateViewport(viewport).catch(() => {})
      }, RESIZE_DEBOUNCE_MS)
    }
    window.addEventListener('resize', onResize)
    removeResizeListener = () => {
      window.removeEventListener('resize', onResize)
    }
  }

  async function closeVideoSurface(epochToClose: number): Promise<void> {
    if (epochToClose <= 0)
      return
    try {
      await deps.invoke('native_video_close', { epoch: epochToClose })
    }
    catch {
      // 底层显示面可能已先关闭，静默吸收退出阶段清理误差
    }
  }

  async function launch(spec: RuntimeLaunchSpec, operation?: ConnectionRecoveryOperation): Promise<void> {
    const token = ++generation
    clearTimersAndListeners()
    if (nativeVideoOpened && videoEpoch > 0) {
      const prevEpoch = videoEpoch
      nativeVideoOpened = false
      videoEpoch = 0
      await closeVideoSurface(prevEpoch)
    }
    if (token !== generation || operation?.signal.aborted)
      return

    activeSessionId = spec.sessionId
    lastLaunchSpec = spec
    launchStartedAtMs = deps.nowMs()
    connectedAtMs = null
    mediaReadyAtMs = null
    firstFrameEmitted = false
    lastConnectionState = 'new'
    videoWidth = 0
    videoHeight = 0
    lastPresent = null
    presentTimestamps = []
    generatedPresentTimestamps = []
    originalDecodeToPresentSamples = []
    lastFgWorkHeight = undefined
    lastFgGpuMs = undefined
    lastSnapshot = null
    currentTitleId = null
    pendingTextTransactionId = null
    prevStatsSample = null
    prevPresentationSample = null

    emitPhase('binding')

    const initialConfig = buildNativeVideoConfigFromDisplayState(
      {
        displayOptions: spec.render.displayOptions,
        render: spec.render,
        superResolutionExperimental: spec.clientExperimentalSuperResolution,
        frameGenerationEnabled: spec.frameGenerationEnabled,
        frameGenerationPreset: spec.frameGenerationPreset,
        frameGenerationResolution: spec.frameGenerationResolution,
      },
      spec.clientExperimentalSuperResolution,
    )
    currentConfig = initialConfig
    currentConfigDigest = JSON.stringify(initialConfig)
    emit({
      type: 'renderStateChanged',
      state: buildNativeRenderState(initialConfig, false, true),
    })

    const nextEpoch = nextVideoEpoch()
    videoEpoch = nextEpoch
    const presentChannel = deps.createChannel()
    presentChannel.onmessage = frame => handlePresentReceipt(frame, token)

    await deps.invoke('native_video_open', {
      epoch: nextEpoch,
      events: presentChannel,
      config: initialConfig,
    })
    if (token !== generation || operation?.signal.aborted) {
      await closeVideoSurface(nextEpoch)
      return
    }
    nativeVideoOpened = true

    disposeNativeEvent = deps.subscribeNativeRtcEvent((event) => {
      if (token !== generation || event.sessionId !== activeSessionId)
        return
      if (event.kind === 'connectionStateChanged') {
        handleConnectionState(event.state, token)
        return
      }
      if (event.kind === 'healthSnapshot') {
        lastSnapshot = {
          activeSessionId: event.sessionId,
          backendName: lastSnapshot?.backendName ?? 'libwebrtc',
          health: event.health,
          channels: event.channels,
          videoFramesForwarded: event.videoFramesForwarded,
          droppedExpiredFeedback: lastSnapshot?.droppedExpiredFeedback ?? 0,
          currentTitleId: lastSnapshot?.currentTitleId ?? null,
          supervision: event.supervision ?? lastSnapshot?.supervision ?? null,
        }
        // 以周期性 healthSnapshot 中的权威连接态兜底，防止异步事件订阅窗口错过单次边沿通知。
        if (event.health?.connectionState && event.health.connectionState !== lastConnectionState) {
          handleConnectionState(event.health.connectionState, token)
        }
        return
      }
      if (event.kind === 'reconnectRequested') {
        deps.trace('nativeRtcReconnectRequested', { reason: event.reason }, event.sessionId)
        if (reconnectInFlight)
          return
        const lower = event.reason.toLowerCase()
        const reconnectReason: StreamRuntimeReconnectReason = (
          lower.includes('ice')
          || lower.includes('transport')
          || lower.includes('network')
          || lower.includes('disconnect')
        )
          ? 'ice-failed'
          : 'media-stalled'
        reconnectInFlight = true
        void requestReconnect(reconnectReason)
          .catch((error) => {
            emit({ type: 'error', error })
          })
          .finally(() => {
            reconnectInFlight = false
          })
        return
      }
      if (event.kind === 'titleInfoChanged') {
        currentTitleId = event.titleIdHex || null
        if (lastSnapshot) {
          lastSnapshot = {
            ...lastSnapshot,
            currentTitleId,
          }
        }
        emit({
          type: 'titleInfoChanged',
          titleIdHex: event.titleIdHex,
          titleId: event.titleId,
        })
        return
      }
      if (event.kind === 'systemUiTransaction') {
        const lowerTarget = event.target.toLowerCase()
        if (lowerTarget.includes('virtualkeyboard') || lowerTarget.includes('sendtext') || lowerTarget.includes('text')) {
          pendingTextTransactionId = event.id
        }
        emit({
          type: 'systemUiTransaction',
          id: event.id,
          target: event.target,
          content: event.content,
        })
        return
      }
      if (event.kind === 'warning') {
        deps.trace('nativeRtcWarning', { code: event.code, message: event.message }, event.sessionId)
        return
      }
      if (event.kind === 'sessionClosed') {
        handleConnectionState('closed', token)
      }
    })

    emitPhase('exchangingOffer')
    const viewport = readViewportDimensions(options.playerElementId)
    const channel = spec.targetType === 'home' ? 'xhome' : 'xcloud'

    try {
      const started = await deps.nativeRtcRpc.startSession({
        sessionId: spec.sessionId,
        channel,
        viewportWidth: viewport.width,
        viewportHeight: viewport.height,
        autoSignal: true,
      })
      if (token !== generation || operation?.signal.aborted) {
        await deps.nativeRtcRpc.closeSession({ sessionId: spec.sessionId }).catch(() => {})
        await closeVideoSurface(nextEpoch)
        nativeVideoOpened = false
        return
      }
      deps.trace('nativeRtcStarted', {
        backendName: started.backendName,
        connectionState: started.connectionState,
        channel,
        viewport,
      }, spec.sessionId)
      bindResizeObserver(token)
      if (started.connectionState === 'connected') {
        handleConnectionState('connected', token)
      }
      else if (lastConnectionState === 'new') {
        handleConnectionState('connecting', token)
      }
      if (currentAudioVolume < 0.999) {
        void deps.nativeRtcRpc.updateControls({
          audioVolume: currentAudioVolume,
          audioMuted: currentAudioVolume <= 0.001,
        }).catch(() => {})
      }
    }
    catch (error) {
      clearTimersAndListeners()
      nativeVideoOpened = false
      videoEpoch = 0
      activeSessionId = null
      deps.setStreamReady(false)
      await closeVideoSurface(nextEpoch)
      throw error
    }
  }

  async function stop(reason = 'unspecified'): Promise<void> {
    generation += 1
    clearTimersAndListeners()
    deps.setStreamReady(false)

    const sessionToClose = activeSessionId
    activeSessionId = null
    const epochToClose = nativeVideoOpened ? videoEpoch : 0
    nativeVideoOpened = false
    videoEpoch = 0
    currentTitleId = null
    pendingTextTransactionId = null
    lastConnectionState = 'closed'

    deps.trace('nativeRuntimeStop', { reason }, sessionToClose)

    await Promise.all([
      sessionToClose
        ? deps.nativeRtcRpc.closeSession({ sessionId: sessionToClose }).catch(() => {})
        : Promise.resolve(),
      epochToClose > 0 ? closeVideoSurface(epochToClose) : Promise.resolve(),
    ])
  }

  async function requestReconnect(
    reason: StreamRuntimeReconnectReason,
    operation?: ConnectionRecoveryOperation,
  ): Promise<void> {
    const spec = lastLaunchSpec
    if (!spec)
      return
    emitPhase('reconnecting')
    await stop(`reconnect:${reason}`)
    if (operation?.signal.aborted)
      return
    await launch(spec, operation)
  }

  function applyDisplayState(state: RuntimeDisplayState): void {
    const nextConfig = buildNativeVideoConfigFromDisplayState(state)
    const digest = JSON.stringify(nextConfig)
    currentConfig = nextConfig
    emit({
      type: 'renderStateChanged',
      state: buildNativeRenderState(nextConfig, (lastPresent?.srActive ?? 0) > 0, false),
    })
    if (!nativeVideoOpened || videoEpoch <= 0 || digest === currentConfigDigest)
      return
    currentConfigDigest = digest
    void deps.invoke('native_video_config', { epoch: videoEpoch, config: nextConfig }).catch(() => {})
  }

  function setAudioVolume(value: number): void {
    const clamped = Math.max(0, Math.min(1, Number.isFinite(value) ? value : 1))
    currentAudioVolume = clamped
    if (!activeSessionId)
      return
    void deps.nativeRtcRpc.updateControls({
      audioVolume: clamped,
      audioMuted: clamped <= 0.001,
    }).catch(() => {})
  }

  async function setMicrophoneEnabled(enabled: boolean): Promise<boolean> {
    if (!activeSessionId)
      return false
    const snapshot = await deps.nativeRtcRpc.setMicrophoneEnabled({ enabled })
    lastSnapshot = snapshot
    const playout = snapshot.health?.stats.audioPlayout
    const actual = playout
      ? (playout.recordingActive && (playout.localAudioTrackBound ?? true))
      : enabled
    emit({
      type: 'microphoneStateChanged',
      capturing: actual,
      paused: !actual,
    })
    return actual
  }

  function releaseHome(): void {
    if (!homePressed)
      return
    homePressed = false
    deps.setSystemHome(false)
    deps.trace('nativeHomeStateRequested', { pressed: false }, activeSessionId)
  }

  function pressHome(durationMs: number): void {
    if (!activeSessionId)
      return
    const holdMs = Math.max(40, Math.min(3_000, Number.isFinite(durationMs) ? durationMs : 120))
    const token = generation
    if (homeReleaseTimer !== null)
      clearTimeout(homeReleaseTimer)
    // Home 与物理/键盘输入共用 Rust 状态、序列号和会话时钟，持续采样保留长按。
    homePressed = true
    deps.setSystemHome(true)
    deps.trace('nativeHomeStateRequested', { pressed: true, durationMs: holdMs }, activeSessionId)
    homeReleaseTimer = setTimeout(() => {
      homeReleaseTimer = null
      if (token === generation && activeSessionId)
        releaseHome()
    }, holdMs)
  }

  async function snapshotStats(): Promise<StreamStats> {
    let snapshot = lastSnapshot
    if (activeSessionId) {
      try {
        snapshot = await deps.nativeRtcRpc.getSnapshot()
        lastSnapshot = snapshot
      }
      catch {
        // 若单次快照读取失败，沿用最近事件推送的 healthSnapshot
      }
    }

    const nowMs = deps.nowMs()
    const stats = snapshot?.health?.stats
    const recovery = snapshot?.health?.recovery
    const presentFps = computeWindowFps(presentTimestamps, nowMs)
    const generatedFps = computeWindowFps(generatedPresentTimestamps, nowMs)
    // Gen FPS 共用实际呈现窗口，包含原帧和生成帧；启动缺测保持未定义。
    let genFps = currentConfig?.frameGenerationEnabled === true && firstFrameEmitted
      ? computeWindowFps([...presentTimestamps, ...generatedPresentTimestamps].sort((a, b) => a - b), nowMs)
      : undefined
    let decodeFps: number | undefined
    let inboundVideoFps: number | undefined
    let inboundVideoBitrateKbps = stats?.videoBitrateKbps ?? undefined
    let inboundAudioBitrateKbps: number | undefined

    if (stats) {
      if (prevStatsSample && nowMs > prevStatsSample.atMs) {
        const dtSec = (nowMs - prevStatsSample.atMs) / 1000
        if (dtSec >= 0.2) {
          const dDecoded = Math.max(0, stats.videoFramesDecoded - prevStatsSample.decoded)
          const dReceived = Math.max(0, stats.videoFramesReceived - prevStatsSample.received)
          const dVideoBytes = Math.max(0, stats.videoBytesReceived - prevStatsSample.videoBytes)
          const dAudioBytes = Math.max(0, stats.audioBytesReceived - prevStatsSample.audioBytes)
          decodeFps = Number((dDecoded / dtSec).toFixed(1))
          inboundVideoFps = Number((dReceived / dtSec).toFixed(1))
          if (inboundVideoBitrateKbps === undefined && dVideoBytes > 0) {
            inboundVideoBitrateKbps = Math.round((dVideoBytes * 8) / dtSec / 1000)
          }
          if (dAudioBytes > 0) {
            inboundAudioBitrateKbps = Math.round((dAudioBytes * 8) / dtSec / 1000)
          }
        }
      }
      prevStatsSample = {
        atMs: nowMs,
        decoded: stats.videoFramesDecoded,
        received: stats.videoFramesReceived,
        videoBytes: stats.videoBytesReceived,
        audioBytes: stats.audioBytesReceived,
      }
    }

    const decodeMs = lastPresent && lastPresent.decoded >= lastPresent.decodeStart && lastPresent.decodeStart > 0
      ? Number((lastPresent.decoded - lastPresent.decodeStart).toFixed(2))
      : undefined
    const origD2pMeanMs = originalDecodeToPresentSamples.length > 0
      ? originalDecodeToPresentSamples.reduce((acc, value) => acc + value, 0) / originalDecodeToPresentSamples.length
      : undefined
    const frameLatencyMs = origD2pMeanMs !== undefined
      ? Number(((stats?.videoJitterMs ?? 0) + origD2pMeanMs).toFixed(2))
      : decodeMs !== undefined
        ? Number(((stats?.videoJitterMs ?? 0) + decodeMs).toFixed(2))
        : undefined
    const sup = snapshot?.supervision ?? null
    const vp = sup?.videoPipeline ?? null
    const channels = snapshot?.channels ?? null
    let counterPresentFps: number | undefined
    let counterGeneratedFps: number | undefined
    if (vp) {
      const prev = prevPresentationSample
      const dtMs = prev ? nowMs - prev.atMs : 0
      const fgEnabled = currentConfig?.frameGenerationEnabled === true
      const comparable = prev && prev.video.renderEpoch === vp.renderEpoch
        && prev.video.surfaceRevision === vp.surfaceRevision && prev.video.overlayVisible === vp.overlayVisible
        && prev.fgEnabled === fgEnabled && vp.fgOriginalPresentedCount >= prev.video.fgOriginalPresentedCount
        && vp.fgGeneratedPresentedCount >= prev.video.fgGeneratedPresentedCount
      // 原生累计有效回执在同一单调窗口求差，避免 IPC 回调合批改变 FPS。
      if (prev && comparable && dtMs >= 200 && dtMs <= 3000) {
        counterPresentFps = Number(((vp.fgOriginalPresentedCount - prev.video.fgOriginalPresentedCount) * 1000 / dtMs).toFixed(1))
        counterGeneratedFps = Number(((vp.fgGeneratedPresentedCount - prev.video.fgGeneratedPresentedCount) * 1000 / dtMs).toFixed(1))
        genFps = fgEnabled ? Number((counterPresentFps + counterGeneratedFps).toFixed(1)) : undefined
      }
      if (prev && !comparable) {
        presentTimestamps = []
        generatedPresentTimestamps = []
        genFps = undefined
      }
      prevPresentationSample = { atMs: nowMs, video: { ...vp }, fgEnabled }
    }
    else {
      prevPresentationSample = null
    }

    const resolvedPresentFps = counterPresentFps ?? (presentFps > 0
      ? presentFps
      : (sup?.presentFpsAvg != null && Number.isFinite(sup.presentFpsAvg) ? Number(sup.presentFpsAvg.toFixed(1)) : 0))
    const resolvedDecodeFps = decodeFps
      ?? (sup?.decodeFpsAvg != null && Number.isFinite(sup.decodeFpsAvg) ? Number(sup.decodeFpsAvg.toFixed(1)) : undefined)
      ?? resolvedPresentFps
    const resolvedInboundFps = inboundVideoFps
      ?? (sup?.inboundFpsAvg != null && Number.isFinite(sup.inboundFpsAvg) ? Number(sup.inboundFpsAvg.toFixed(1)) : undefined)
      ?? resolvedDecodeFps
      ?? resolvedPresentFps
    const effectiveFps = resolvedPresentFps > 0 ? resolvedPresentFps : resolvedDecodeFps
    const displayHealthy = recovery?.displayStable === true || firstFrameEmitted
    const rttMs = stats?.currentRttMs ?? sup?.rttMsAvg ?? undefined
    const jitterMs = stats?.videoJitterMs ?? sup?.jitterMsAvg ?? undefined
    const lossRatio = sup?.lossAvg != null && Number.isFinite(sup.lossAvg)
      ? Math.max(0, Math.min(1, sup.lossAvg))
      : undefined
    const bandwidthState: StreamStats['bandwidthState'] = sup
      ? (sup.networkPressure === 'high' || sup.networkPressure === 'severe'
          ? 'congested'
          : sup.networkPressure === 'elevated' || sup.networkPressure === 'moderate'
            ? 'warning'
            : sup.connectionRecoveryActive || sup.displayRecoveryActive
              ? 'recovering'
              : 'stable')
      : undefined
    const bandwidthAction: StreamStats['bandwidthAction'] = sup?.lastActionKind === 'requestKeyframe'
      ? 'keyframeRequest'
      : sup?.lastActionKind === 'rebuildDisplayPipeline'
        ? 'playbackRebuild'
        : sup?.lastActionKind === 'triggerReconnect'
          ? 'reconnect'
          : sup ? 'none' : undefined
    const faultDomainLower = sup?.recoveryRfcFaultDomain?.toLowerCase() ?? ''
    const recoveryCause: StreamStats['recoveryCause'] = faultDomainLower.includes('network')
      ? 'networkCongestion'
      : faultDomainLower.includes('decode')
        ? 'decodeBackpressure'
        : faultDomainLower.includes('display') || faultDomainLower.includes('present') || faultDomainLower.includes('supply')
          ? 'renderStarvation'
          : faultDomainLower.includes('control')
            ? 'controlChannelUnhealthy'
            : undefined
    const srActive = ((lastPresent?.srActive ?? 0) > 0)
      || (vp != null && vp.srActiveBackend !== '' && vp.srActiveBackend !== 'none' && vp.srActiveBackend !== 'passthrough')
    const srAlgorithm = vp?.srActiveBackend && vp.srActiveBackend !== 'none' && vp.srActiveBackend !== 'passthrough'
      ? vp.srActiveBackend
      : currentConfig?.superResolutionAlgorithm
    const latestDecisionSummary = sup
      ? `[${sup.recoveryOwnerState}] domain=${sup.recoveryRfcFaultDomain} chain=${sup.primaryIssueChain}${sup.lastActionLevel && sup.lastActionKind ? ` action=${sup.lastActionLevel}:${sup.lastActionKind}` : ''}`
      : undefined
    const decisionDigest = sup
      ? `${sup.recoveryOwnerState} | ${sup.recoveryRfcFaultDomain} | ${sup.primaryIssueChain}${sup.activeVideoJitterMinMs != null ? ` | vJit=${Math.round(sup.activeVideoJitterMinMs)}ms` : ''}${sup.activeAudioJitterMinMs != null ? ` | aJit=${Math.round(sup.activeAudioJitterMinMs)}ms` : ''}`
      : undefined
    const emptyLatency = { count: 0, retained: 0, capacity: 1, meanMs: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, maxMs: 0 }
    const rendererTiming: StreamStats['rendererTiming'] = vp && (vp.presentTailP95Ms > 0 || vp.prepareCostP95Ms > 0)
      ? {
          duration: { ...emptyLatency, count: 1, retained: 1, meanMs: vp.prepareCostP95Ms, p95Ms: vp.prepareCostP95Ms, p99Ms: vp.prepareCostP95Ms, maxMs: vp.prepareCostP95Ms },
          upload: emptyLatency,
          submit: emptyLatency,
          interval: { ...emptyLatency, count: 1, retained: 1, meanMs: vp.presentTailP95Ms, p95Ms: vp.presentTailP95Ms, p99Ms: vp.presentTailP95Ms, maxMs: vp.presentTailP95Ms },
        }
      : undefined
    const streamLifecyclePhase = sup?.connectionRecoveryActive || sup?.displayRecoveryActive
      ? 'active-recovery'
      : firstFrameEmitted
        ? 'steady'
        : 'startup'

    return {
      resolution: videoWidth > 0 && videoHeight > 0 ? `${videoWidth}x${videoHeight}` : '-',
      rtt: rttMs != null ? `${Math.round(rttMs)} ms` : '-',
      fps: Math.round(effectiveFps),
      presentFps: resolvedPresentFps,
      videoPresentFps: resolvedPresentFps,
      rendererSubmitFps: Number((resolvedPresentFps + (counterGeneratedFps ?? generatedFps)).toFixed(1)),
      genFps,
      frameLatencyMs,
      fgWorkHeight: lastFgWorkHeight ?? (vp && vp.fgWorkHeight > 0 ? vp.fgWorkHeight : undefined),
      fgGpuMs: lastFgGpuMs ?? (vp && vp.fgLastGpuMs > 0 ? vp.fgLastGpuMs : undefined),
      decodeFps: resolvedDecodeFps,
      inboundVideoFps: resolvedInboundFps,
      networkRttMs: rttMs,
      networkJitterMs: jitterMs,
      networkPacketLossRatio: lossRatio,
      jitterBufferMs: sup?.activeVideoJitterMinMs ?? undefined,
      pl: lossRatio != null
        ? `${(lossRatio * 100).toFixed(1)}% (${stats?.videoPacketsLost ?? 0})`
        : (stats ? String(stats.videoPacketsLost) : '0'),
      fl: stats ? String(stats.videoFramesDropped) : '0',
      jit: jitterMs != null ? `${jitterMs.toFixed(1)} ms` : '-',
      br: inboundVideoBitrateKbps != null ? `${(inboundVideoBitrateKbps / 1000).toFixed(1)} Mbps` : '-',
      decode: decodeMs != null ? `${decodeMs.toFixed(1)} ms` : '-',
      inboundVideoBitrateKbps,
      inboundAudioBitrateKbps,
      inboundBitrateKbps: inboundVideoBitrateKbps != null
        ? inboundVideoBitrateKbps + (inboundAudioBitrateKbps ?? 0)
        : undefined,
      audioPlayoutLatencyMs: stats?.audioPlayout?.playoutDelayMs ?? undefined,
      streamLifecyclePhase,
      presentationMilestone: firstFrameEmitted
        ? 'mediaReady'
        : (connectedAtMs !== null ? 'connected' : 'idle'),
      connectedMilestoneElapsedMs: connectedAtMs !== null && launchStartedAtMs !== null
        ? Math.max(0, Math.round(connectedAtMs - launchStartedAtMs))
        : undefined,
      mediaReadyMilestoneElapsedMs: mediaReadyAtMs !== null && launchStartedAtMs !== null
        ? Math.max(0, Math.round(mediaReadyAtMs - launchStartedAtMs))
        : undefined,
      recoveryOwnerState: sup?.recoveryOwnerState,
      recoveryRfcFaultDomain: sup?.recoveryRfcFaultDomain,
      primaryIssueChain: sup?.primaryIssueChain ?? (displayHealthy ? 'steady:healthy' : 'startup:priming'),
      videoHealth: sup?.videoHealth ?? (displayHealthy ? 'healthy' : 'startupPriming'),
      presentationHealth: sup?.presentationHealth ?? (displayHealthy ? 'healthy' : 'startupPriming'),
      latestDecisionSummary,
      decisionDigest,
      lastRecoveryActionLevel: sup?.lastActionLevel ?? undefined,
      lastRecoveryAction: sup?.lastActionKind ?? undefined,
      lastRecoveryReason: sup?.lastActionReason ?? recovery?.lastRecoveryReason ?? undefined,
      recoveryCause,
      recoveryKeyframeRequestCount: stats?.videoPliCount,
      bandwidthState,
      bandwidthAction,
      controlChannelState: channels?.control,
      controlChannelOpenRatio: channels ? (channels.control === 'open' ? 1 : 0) : undefined,
      rendererKind: 'metal',
      renderPipelineType: 'metal',
      renderSourceWidth: videoWidth > 0 ? videoWidth : undefined,
      renderSourceHeight: videoHeight > 0 ? videoHeight : undefined,
      renderActualOutputWidth: videoWidth > 0 ? videoWidth : undefined,
      renderActualOutputHeight: videoHeight > 0 ? videoHeight : undefined,
      renderDisplayRefreshHz: vp && vp.displayRefreshHz > 0 ? vp.displayRefreshHz : undefined,
      renderSuperResolutionEnabled: currentConfig?.superResolutionEnabled === true,
      renderSuperResolutionActive: srActive,
      renderSuperResolutionAlgorithm: srAlgorithm,
      renderProcessing: currentConfig?.processing === 'cas'
        ? 'cas'
        : (currentConfig?.processing === 'usm' ? 'usm' : undefined),
      renderShaderPath: currentConfig && currentConfig.sharpness > 0
        ? (currentConfig.processing === 'cas' ? 'cas' : 'usm')
        : 'none',
      renderSharpenStrength: currentConfig?.sharpenStrength !== undefined
        ? Math.round(currentConfig.sharpenStrength * 100)
        : undefined,
      renderCallbackGapCount: vp?.sourceGapCount,
      renderDrawDurationMsAvg: vp && vp.prepareCostP95Ms > 0
        ? Number(vp.prepareCostP95Ms.toFixed(2))
        : undefined,
      rendererTiming,
      transportState: snapshot?.health?.connectionState ?? lastConnectionState,
      statsObservationState: 'fresh',
    }
  }

  async function captureRenderedFrame(): Promise<HTMLCanvasElement | null> {
    if (!nativeVideoOpened || videoEpoch <= 0)
      return null
    try {
      const raw = await deps.invoke<ArrayBuffer | Uint8Array>('native_video_capture', { epoch: videoEpoch })
      return decodeNativeCaptureToCanvas(raw)
    }
    catch {
      return null
    }
  }

  async function saveRenderedScreenshot(input: { titleName: string, xboxTitleId?: string }): Promise<boolean> {
    if (!nativeVideoOpened || videoEpoch <= 0)
      return false
    const resolvedTitleId = input.xboxTitleId ?? currentTitleId ?? undefined
    await deps.invoke('native_video_save_screenshot', {
      epoch: videoEpoch,
      titleName: input.titleName,
      xboxTitleId: resolvedTitleId,
    })
    return true
  }

  async function sendText(text: string, transactionId?: string): Promise<boolean> {
    if (!activeSessionId)
      return false
    const id = transactionId ?? pendingTextTransactionId ?? `native-text-${++textTransactionSequence}`
    const result = await deps.nativeRtcRpc.sendText({ id, text })
    if (result.sent && id === pendingTextTransactionId) {
      pendingTextTransactionId = null
    }
    return result.sent
  }

  async function sendTransaction(id: string, data: Record<string, unknown>): Promise<boolean> {
    if (!activeSessionId)
      return false
    const result = await deps.nativeRtcRpc.sendTransaction({ id, data })
    if (result.sent && id === pendingTextTransactionId) {
      pendingTextTransactionId = null
    }
    return result.sent
  }

  function retryRendering(): void {
    if (!activeSessionId)
      return
    void deps.nativeRtcRpc.requestKeyframe({ reason: 'user-retry-rendering' }).catch(() => {})
  }

  function subscribe(listener: (event: RuntimeEvent) => void): () => void {
    listeners.add(listener)
    return () => {
      listeners.delete(listener)
    }
  }

  return {
    launch,
    stop,
    requestReconnect,
    applyDisplayState,
    setAudioVolume,
    setMicrophoneEnabled,
    pressHome,
    snapshotStats,
    captureRenderedFrame,
    saveRenderedScreenshot,
    sendText,
    sendTransaction,
    retryRendering,
    subscribe,
  }
}
