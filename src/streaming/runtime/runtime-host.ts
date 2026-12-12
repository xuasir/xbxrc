import type { StreamStats } from '../../player'
import type { RenderControlsValue } from '../../shared/config/render-controls'
import type { StreamingEngineMode } from '../../shared/config/runtime-features'
import type {
  RuntimeLaunchSpec,
  StreamMicrophoneActivationSource,
  StreamMicrophoneSnapshot,
  StreamPresentationMilestone,
  StreamRenderProjection,
} from '../types'
import type { ConnectionRecoveryOperation } from './connection-recovery'
import type { RuntimePort, StreamRenderState, StreamRuntimePhase } from './runtime-contract'
import { computed, nextTick, ref, shallowRef } from 'vue'
import { rpc } from '../../services/rpc'
import { recordStreamTrace } from '../../services/runtime-trace'
import { projectRenderControls } from '../../shared/config/render-controls'
import { resolveEffectiveEngine } from '../../shared/config/runtime-features'
import { monotonicNowMs } from '../clock'
import { sleep } from '../utils'
import { createBrowserRuntime } from './browser-runtime'
import { createConnectionRecoveryCoordinator } from './connection-recovery'
import { createNativeRuntime } from './native-runtime'
import {
  buildRuntimeAttemptSpec,
  canRetryFallbackTurn,
  resolveLaunchDelayMs,
  shouldAttemptRecovery,
  shouldUseDirectFirstFallback,
} from './runtime-host-policy'

type BrowserInterval = number
type BrowserTimeout = number

export const INITIAL_CONNECTION_TIMEOUT_MS = 15_000

function debugLog(..._args: Array<unknown>): void {}

interface UseStreamRuntimeHostOptions {
  playerElementId: string
  /** 每次启动、重连与更新都读取当前会话的完整显示意图。 */
  getRenderControls: () => RenderControlsValue
  onConnectionStateChange: (state: RTCPeerConnectionState) => void
  onPresentationMilestoneChange: (input: {
    milestone: StreamPresentationMilestone
    connectedAtMs?: number | null
    mediaReadyAtMs?: number | null
    stage?: string | null
  }) => void
  onRuntimeError: (message: string) => void
  onRuntimePhaseChange: (phase: StreamRuntimePhase) => void
  onFrameReady: () => void
}

/**
 * host 只做 UI/runtime 协议编排；launch 后的 client/display/frame 生命周期由 runtime 自己管理。
 */
export function useStreamRuntimeHost(options: UseStreamRuntimeHostOptions) {
  const runtime = shallowRef<RuntimePort | null>(null)
  const runtimeStarted = ref(false)
  const performanceTimer = ref<BrowserInterval | null>(null)
  let performancePollGeneration = 0
  let directExhaustionProbeTimer: BrowserTimeout | null = null
  let initialConnectionTimer: BrowserTimeout | null = null
  const audioVolume = ref(1)
  const microphoneState = ref<StreamMicrophoneSnapshot>(createIdleMicrophoneState('browser'))
  let microphoneIntentVersion = 0
  const experienceMetricsEnabled = ref(false)
  const browserDiagnosticsEnabled = ref(false)
  const performanceSnapshot = ref<StreamStats | null>(null)
  const renderState = shallowRef<StreamRenderState>({ engine: null, superResolution: false, pending: false })
  const renderProjection = shallowRef<StreamRenderProjection | null>(null)
  const lastFrameAt = ref<number | null>(null)
  const activeEngineRef = ref<StreamingEngineMode | null>(null)
  const currentTitleId = ref<string | null>(null)
  const pendingSystemUiTransaction = ref<{ id: string, target: string, content: string } | null>(null)
  let runtimeCleanup: (() => void) | null = null
  let runtimeToken = 0
  let launchGeneration = 0
  let stopPromise: Promise<void> | null = null
  let pendingStopRuntime: RuntimePort | null = null
  let activeSessionId: string | null = null
  let activeMode: RuntimeLaunchSpec['runtime']['mode'] | null = null
  let activeEngine: StreamingEngineMode | null = null
  let activeLaunchSpec: RuntimeLaunchSpec | null = null
  let activeConnected = false
  let fallbackRetryConsumed = false
  const connectionRecovery = createConnectionRecoveryCoordinator({
    trace: (event, payload) => { void recordRuntimeTraceEvent(event, { source: 'runtime-host', ...payload }) },
  })

  async function recordRuntimeTraceEvent(
    event: string,
    payload: Record<string, unknown>,
    sessionId: string | null = activeSessionId,
  ): Promise<void> {
    try {
      await recordStreamTrace('runtimeHost', {
        event,
        sessionId: typeof payload.sessionId === 'string' ? payload.sessionId : sessionId,
        payload,
      })
    }
    catch {
      // trace 失败不能反向影响串流主链
    }
  }

  function clearPerformancePolling(): void {
    // 停止或重新开启轮询后，旧读取结果应由原轮询生命周期吸收。
    performancePollGeneration += 1
    if (performanceTimer.value !== null) {
      clearInterval(performanceTimer.value)
      performanceTimer.value = null
    }
    if (performanceSnapshot.value !== null)
      performanceSnapshot.value = { ...performanceSnapshot.value, statsObservationState: 'stale' }
  }

  function clearDirectExhaustionProbe(): void {
    if (directExhaustionProbeTimer !== null) {
      clearTimeout(directExhaustionProbeTimer)
      directExhaustionProbeTimer = null
    }
  }

  function isRuntimeTokenActive(token: number): boolean {
    return token === runtimeToken
  }

  async function resolveLaunchEngine(): Promise<StreamingEngineMode> {
    if (typeof rpc.config?.getRuntimeFeatures !== 'function')
      return 'browser'
    try {
      const features = await rpc.config.getRuntimeFeatures()
      return resolveEffectiveEngine(features)
    }
    catch {
      return 'browser'
    }
  }

  function createRuntimePort(
    mode: RuntimeLaunchSpec['runtime']['mode'],
    engine: StreamingEngineMode,
  ): RuntimePort {
    if (engine === 'native') {
      return createNativeRuntime({
        playerElementId: options.playerElementId,
        initialAudioVolume: audioVolume.value,
      })
    }

    if (mode !== 'webrtc-direct')
      throw new Error('runtimeUnavailable: browser edition')

    return createBrowserRuntime({
      playerElementId: options.playerElementId,
      initialAudioVolume: audioVolume.value,
      connectionRecovery,
    })
  }

  function bindRuntimeEvents(nextRuntime: RuntimePort, token: number): void {
    runtimeCleanup?.()
    runtimeCleanup = nextRuntime.subscribe((event) => {
      if (!isRuntimeTokenActive(token)) {
        return
      }

      if (event.type === 'phaseChanged') {
        options.onRuntimePhaseChange(event.phase)
        return
      }

      if (event.type === 'connectionStateChanged') {
        if (event.state === 'connected') {
          activeConnected = true
          clearInitialConnectionTimer()
          clearDirectExhaustionProbe()
          refreshStatsPolling()
        }
        if (event.state === 'closed' || event.state === 'failed') {
          clearInitialConnectionTimer()
          clearDirectExhaustionProbe()
          clearPerformancePolling()
          lastFrameAt.value = null
          void tryFallbackTurnRetry(token, { directPathExhausted: true }).then((retriedWithFallbackTurn) => {
            if (retriedWithFallbackTurn) {
              return
            }
            return tryRecoverByTransportState(event.state, token).then((recovered) => {
              if (!recovered && isRuntimeTokenActive(token)) {
                options.onConnectionStateChange(event.state)
              }
            })
          }).catch(error => failCurrentRuntime(error, token, `runtime-event:${event.state}:recovery-handler-threw`))
          return
        }
        options.onConnectionStateChange(event.state)
        return
      }

      if (event.type === 'presentationMilestoneChanged') {
        options.onPresentationMilestoneChange({
          milestone: event.milestone,
          connectedAtMs: event.connectedAtMs ?? null,
          mediaReadyAtMs: event.mediaReadyAtMs ?? null,
          stage: event.stage ?? null,
        })
        return
      }

      if (event.type === 'microphoneStateChanged') {
        microphoneState.value = {
          ...microphoneState.value,
          open: event.capturing && !event.paused,
          capturing: event.capturing,
          paused: event.paused,
          phase: resolveMicrophonePhase(microphoneState.value.desiredEnabled, event.capturing, event.paused),
        }
        return
      }

      if (event.type === 'frameReady') {
        if (event.fresh === false)
          return
        lastFrameAt.value = monotonicNowMs()
        connectionRecovery.observeFrame()
        options.onFrameReady()
        return
      }

      if (event.type === 'renderStateChanged') {
        renderState.value = event.state
        return
      }

      if (event.type === 'titleInfoChanged') {
        currentTitleId.value = event.titleIdHex || null
        return
      }

      if (event.type === 'systemUiTransaction') {
        pendingSystemUiTransaction.value = {
          id: event.id,
          target: event.target,
          content: event.content,
        }
        return
      }

      options.onRuntimeError(event.error instanceof Error ? event.error.message : String(event.error))
    })
  }

  function failCurrentRuntime(error: unknown, token: number, reason: string): void {
    if (!isRuntimeTokenActive(token))
      return
    // 先确认本轮上报资格；close 会即时撤销 token，随后仍须把原始错误交给 execution。
    void closeRuntime(reason).catch((cleanupError: unknown) => {
      void recordRuntimeTraceEvent('runtimeCleanupFailed', { reason, error: String(cleanupError) })
    })
    options.onRuntimeError(error instanceof Error ? error.message : String(error))
  }

  function clearInitialConnectionTimer(): void {
    if (initialConnectionTimer !== null) {
      window.clearTimeout(initialConnectionTimer)
      initialConnectionTimer = null
    }
  }

  function watchInitialConnection(token: number): void {
    clearInitialConnectionTimer()
    if (activeConnected || activeMode !== 'webrtc-direct')
      return
    initialConnectionTimer = window.setTimeout(() => {
      initialConnectionTimer = null
      if (!isRuntimeTokenActive(token) || activeConnected)
        return
      void recordRuntimeTraceEvent('initialConnectionTimedOut', { timeoutMs: INITIAL_CONNECTION_TIMEOUT_MS })
      void tryFallbackTurnRetry(token, { directPathExhausted: true }).then((retried) => {
        if (!retried)
          failCurrentRuntime(new Error('iceConnectionTimeout'), token, 'initial-connection-timeout')
      }).catch(error => failCurrentRuntime(error, token, 'initial-connection-timeout'))
    }, INITIAL_CONNECTION_TIMEOUT_MS)
  }

  function refreshStatsPolling(): void {
    clearPerformancePolling()
    if (
      (!experienceMetricsEnabled.value && !browserDiagnosticsEnabled.value)
      || runtime.value === null
    ) {
      performanceSnapshot.value = null
      return
    }

    const polledRuntime = runtime.value
    const token = runtimeToken
    const pollGeneration = performancePollGeneration
    const refresh = (): void => {
      void polledRuntime?.snapshotStats().then(
        (snapshot) => {
          if (isRuntimeTokenActive(token) && runtime.value === polledRuntime && performancePollGeneration === pollGeneration)
            performanceSnapshot.value = snapshot
        },
        () => {
          if (isRuntimeTokenActive(token) && runtime.value === polledRuntime && performancePollGeneration === pollGeneration)
            performanceSnapshot.value = null
        },
      )
    }

    refresh()
    performanceTimer.value = window.setInterval(refresh, 2_000)
  }

  async function tryRecoverByTransportState(
    state: RTCPeerConnectionState,
    token: number,
  ): Promise<boolean> {
    const currentRuntime = runtime.value
    const sessionId = activeSessionId
    if (!shouldAttemptRecovery({
      runtimeAvailable: currentRuntime !== null,
      sessionId,
      isTokenActive: isRuntimeTokenActive(token),
      connectionState: state,
    })) {
      return false
    }
    if (currentRuntime === null || sessionId === null || !isRuntimeTokenActive(token)) {
      return false
    }
    return await connectionRecovery.run({
      factKey: `transportConnectionState:${state}`,
      sessionId,
      runtimeGeneration: token,
      isCurrent: () => isRuntimeTokenActive(token) && runtime.value === currentRuntime && activeSessionId === sessionId,
      decide: () => rpc.streaming.decideRecovery({ sessionId, fact: { type: 'transportConnectionState', connectionState: state }, isClosing: false }),
      execute: (reason, operation) => currentRuntime.requestReconnect(reason, operation),
      onFailure: error => failCurrentRuntime(error, token, 'transport-recovery-failed'),
    })
  }

  async function tryFallbackTurnRetry(
    token: number,
    input: { directPathExhausted: boolean },
  ): Promise<boolean> {
    // 纯原生引擎的 TURN 回退由 Rust NativeRtcService 统一处理，前端不重复按浏览器模式重连。
    if (activeEngine === 'native')
      return false
    const launchSpec = activeLaunchSpec
    if (!canRetryFallbackTurn({
      isTokenActive: isRuntimeTokenActive(token),
      launchSpec,
      activeConnected,
      fallbackRetryConsumed,
      directPathExhausted: input.directPathExhausted,
    })) {
      return false
    }
    if (launchSpec === null || !isRuntimeTokenActive(token)) {
      return false
    }

    const generation = launchGeneration
    return await connectionRecovery.run({
      factKey: 'directPathExhausted',
      sessionId: launchSpec.sessionId,
      runtimeGeneration: token,
      isCurrent: () => generation === launchGeneration && activeLaunchSpec === launchSpec,
      decide: async () => ({ shouldReconnect: true, reason: 'ice-failed' }),
      execute: async (_reason, operation) => {
        clearDirectExhaustionProbe()
        fallbackRetryConsumed = true
        void recordRuntimeTraceEvent('fallbackTurnRetry', { targetType: launchSpec.targetType, mode: launchSpec.runtime.mode, directPathExhausted: input.directPathExhausted })
        try {
          const launched = await launchRuntimeAttempt(launchSpec, { useFallbackTurn: true }, generation, operation)
          if (!launched)
            return
          void recordRuntimeTraceEvent('fallbackTurnRetryResult', {
            targetType: launchSpec.targetType,
            mode: launchSpec.runtime.mode,
            result: 'success',
          })
        }
        catch (error) {
          void recordRuntimeTraceEvent('fallbackTurnRetryResult', {
            targetType: launchSpec.targetType,
            mode: launchSpec.runtime.mode,
            result: 'failed',
            error: error instanceof Error
              ? {
                  name: error.name,
                  message: error.message,
                }
              : String(error),
          })
          throw error
        }
      },
      onFailure: error => failCurrentRuntime(error, runtimeToken, 'fallback-turn-failed'),
    })
  }

  function ensureRuntime(
    mode: RuntimeLaunchSpec['runtime']['mode'],
    engine: StreamingEngineMode,
  ): RuntimePort {
    if (runtime.value !== null && activeMode === mode && activeEngine === engine) {
      return runtime.value
    }

    runtime.value = createRuntimePort(mode, engine)
    activeMode = mode
    activeEngine = engine
    activeEngineRef.value = engine
    currentTitleId.value = null
    pendingSystemUiTransaction.value = null
    return runtime.value
  }

  function stopRuntimeState(input?: { preserveLaunchContext?: boolean, reason?: string }): Promise<void> {
    runtimeToken += 1
    clearInitialConnectionTimer()
    clearDirectExhaustionProbe()
    clearPerformancePolling()
    runtimeCleanup?.()
    runtimeCleanup = null
    const currentRuntime = runtime.value ?? pendingStopRuntime
    runtime.value = null
    runtimeStarted.value = false
    microphoneState.value = createIdleMicrophoneState(microphoneState.value.owner)
    performanceSnapshot.value = null
    lastFrameAt.value = null
    renderProjection.value = null
    renderState.value = { engine: null, superResolution: false, pending: false }
    if (!input?.preserveLaunchContext) {
      activeSessionId = null
      activeMode = null
      activeEngine = null
      activeEngineRef.value = null
      currentTitleId.value = null
      pendingSystemUiTransaction.value = null
      activeLaunchSpec = null
      activeConnected = false
      fallbackRetryConsumed = false
    }
    if (stopPromise !== null)
      return stopPromise
    pendingStopRuntime = currentRuntime
    void recordRuntimeTraceEvent('runtimeStopRequested', {
      source: 'runtime-host',
      reason: input?.reason ?? 'unspecified',
      runtimeAvailable: currentRuntime !== null,
    })
    stopPromise = (async () => {
      await currentRuntime?.stop(input?.reason)
      if (pendingStopRuntime === currentRuntime)
        pendingStopRuntime = null
      void recordRuntimeTraceEvent('runtimeStopCompleted', {
        source: 'runtime-host',
        reason: input?.reason ?? 'unspecified',
        runtimeAvailable: currentRuntime !== null,
      })
    })().finally(() => { stopPromise = null })
    return stopPromise
  }

  function closeRuntime(reason?: string): Promise<void> {
    launchGeneration += 1
    connectionRecovery.reset()
    return stopRuntimeState({ reason })
  }

  async function launchRuntimeAttempt(
    input: RuntimeLaunchSpec,
    attempt: { useFallbackTurn: boolean },
    generation = launchGeneration,
    operation?: ConnectionRecoveryOperation,
  ): Promise<boolean> {
    if (runtimeStarted.value || runtime.value !== null || pendingStopRuntime !== null || stopPromise !== null) {
      await stopRuntimeState({ preserveLaunchContext: true })
    }

    if (generation !== launchGeneration || (operation && !operation.isCurrent()))
      return false
    const attemptSpec = buildRuntimeAttemptSpec(input, attempt.useFallbackTurn)
    debugLog(
      `[streaming][runtime-host] launching runtime target=${input.targetType} mode=${input.runtime.mode} turn=${attemptSpec.runtime.turnServer === null ? 'direct' : 'fallback'}`,
    )
    void recordRuntimeTraceEvent('launchRuntimeAttempt', {
      targetType: input.targetType,
      mode: input.runtime.mode,
      turnMode: attemptSpec.runtime.turnServer === null ? 'direct' : 'fallback',
      directFirstEligible: shouldUseDirectFirstFallback(input),
      useFallbackTurn: attempt.useFallbackTurn,
    }, input.sessionId)
    runtimeStarted.value = true
    const launchDelayMs = resolveLaunchDelayMs({
      spec: input,
      useFallbackTurn: attempt.useFallbackTurn,
    })
    await nextTick()
    await sleep(launchDelayMs)
    if (generation !== launchGeneration || (operation && !operation.isCurrent()))
      return false
    // 启动等待期间的调整也进入首次装配，重连继续读取本次最新选择。
    const controls = options.getRenderControls()
    const launchSpec = {
      ...attemptSpec,
      render: projectRenderControls(attemptSpec.render, controls),
      clientExperimentalSuperResolution: controls.superResolution,
      frameGenerationEnabled: controls.frameGenerationEnabled,
      frameGenerationPreset: controls.frameGenerationPreset,
      frameGenerationResolution: controls.frameGenerationResolution,
    }
    void recordRuntimeTraceEvent('runtimeLaunchReadyToInvoke', {
      targetType: input.targetType,
      mode: input.runtime.mode,
      turnMode: launchSpec.runtime.turnServer === null ? 'direct' : 'fallback',
      useFallbackTurn: attempt.useFallbackTurn,
      launchDelayMs,
    }, input.sessionId)

    runtimeToken += 1
    const token = runtimeToken
    activeLaunchSpec = input
    activeSessionId = input.sessionId
    renderProjection.value = input.render
    microphoneState.value = createIdleMicrophoneState(input.runtime.microphone)
    microphoneState.value.startWithSession = input.runtime.microphoneStartWithSession
    activeConnected = false
    const engine = await resolveLaunchEngine()
    if (!isRuntimeTokenActive(token) || generation !== launchGeneration || (operation && !operation.isCurrent()))
      return false
    const nextRuntime = ensureRuntime(input.runtime.mode, engine)
    bindRuntimeEvents(nextRuntime, token)
    void recordRuntimeTraceEvent('runtimeLaunchPortBound', {
      targetType: input.targetType,
      mode: input.runtime.mode,
      engine,
      turnMode: launchSpec.runtime.turnServer === null ? 'direct' : 'fallback',
      useFallbackTurn: attempt.useFallbackTurn,
    }, input.sessionId)
    const launching = nextRuntime.launch(launchSpec, operation)
    void launching.then(() => {
      if (operation?.signal.aborted)
        void nextRuntime.stop('superseded-recovery-launch').catch(() => {})
    }, () => {})
    try {
      await (operation?.wait(launching) ?? launching)
    }
    catch (error) {
      // TURN 交接会停止旧 attempt；旧 Promise 的拒绝只结束自己的启动。
      if (!isRuntimeTokenActive(token) || generation !== launchGeneration)
        return false
      throw error
    }
    if (!isRuntimeTokenActive(token) || generation !== launchGeneration || operation?.signal.aborted) {
      await nextRuntime.stop('superseded-launch')
      return false
    }
    watchInitialConnection(token)
    syncRenderControls()
    nextRuntime.setAudioVolume(audioVolume.value)
    if (input.runtime.microphoneStartWithSession) {
      applyMicrophoneIntent(true, 'policy')
      const intentVersion = microphoneIntentVersion
      // 自动开麦失败不应阻断串流启动，保持会话主链优先可用。
      void nextRuntime.setMicrophoneEnabled(true).then((enabled) => {
        if (isRuntimeTokenActive(token) && intentVersion === microphoneIntentVersion) {
          applyMicrophoneResult(enabled)
        }
      }, () => {
        if (isRuntimeTokenActive(token) && intentVersion === microphoneIntentVersion) {
          applyMicrophoneResult(false)
        }
      })
    }
    return true
  }

  function syncRenderControls(): void {
    if (runtime.value === null || renderProjection.value === null)
      return
    const controls = options.getRenderControls()
    const render = projectRenderControls(renderProjection.value, controls)
    runtime.value.applyDisplayState({
      displayOptions: render.displayOptions,
      render,
      superResolutionExperimental: controls.superResolution,
      frameGenerationEnabled: controls.frameGenerationEnabled,
      frameGenerationPreset: controls.frameGenerationPreset,
      frameGenerationResolution: controls.frameGenerationResolution,
    })
  }

  async function startRuntime(input: RuntimeLaunchSpec): Promise<void> {
    if (
      runtimeStarted.value
      && activeSessionId === input.sessionId
      && activeMode === input.runtime.mode
    ) {
      return
    }

    const generation = ++launchGeneration
    connectionRecovery.reset()
    try {
      fallbackRetryConsumed = false
      await launchRuntimeAttempt(input, { useFallbackTurn: false }, generation)
    }
    catch (error) {
      if (generation !== launchGeneration)
        return
      void recordRuntimeTraceEvent('startRuntimeLaunchFailed', {
        mode: input.runtime.mode,
        targetType: input.targetType,
        activeConnected,
        fallbackRetryConsumed,
        error: error instanceof Error
          ? {
              name: error.name,
              message: error.message,
              stack: error.stack,
            }
          : error,
      }, input.sessionId)
      console.error('[streaming][runtime-host] startRuntime launch failed', {
        sessionId: input.sessionId,
        mode: input.runtime.mode,
        targetType: input.targetType,
        activeConnected,
        fallbackRetryConsumed,
        error: error instanceof Error
          ? {
              name: error.name,
              message: error.message,
              stack: error.stack,
            }
          : error,
      })
      const retriedWithFallbackTurn = await tryFallbackTurnRetry(
        runtimeToken,
        { directPathExhausted: false },
      ).catch(() => false)
      if (retriedWithFallbackTurn) {
        return
      }
      if (generation !== launchGeneration)
        return
      await closeRuntime('launch-failed')
      throw error
    }
  }

  return {
    audioVolume,
    microphoneOpen: computed(() => microphoneState.value.open),
    microphoneState,
    performanceSnapshot,
    retryRendering: () => runtime.value?.retryRendering?.(),
    activeEngine: activeEngineRef,
    currentTitleId,
    pendingSystemUiTransaction,
    renderState,
    lastFrameAt,
    closeRuntime,
    startRuntime,
    setExperienceMetricsEnabled(enabled: boolean) {
      experienceMetricsEnabled.value = enabled
      refreshStatsPolling()
    },
    setBrowserDiagnosticsEnabled(enabled: boolean) {
      browserDiagnosticsEnabled.value = enabled
      refreshStatsPolling()
    },
    syncRenderControls,
    setAudioVolume(value: number) {
      audioVolume.value = value
      runtime.value?.setAudioVolume(value)
    },
    async toggleMicrophone(): Promise<boolean> {
      const currentRuntime = runtime.value
      if (currentRuntime === null) {
        throw new Error('streamRuntimeMissing')
      }
      const token = runtimeToken
      const previousState = { ...microphoneState.value }
      const enabled = !microphoneState.value.desiredEnabled
      applyMicrophoneIntent(enabled, 'user')
      const intentVersion = microphoneIntentVersion
      try {
        const result = await currentRuntime.setMicrophoneEnabled(enabled)
        if (!isRuntimeTokenActive(token) || runtime.value !== currentRuntime || intentVersion !== microphoneIntentVersion)
          return false
        applyMicrophoneResult(result)
        if (result !== enabled)
          microphoneState.value = previousState
        return result
      }
      catch (error) {
        if (!isRuntimeTokenActive(token) || runtime.value !== currentRuntime || intentVersion !== microphoneIntentVersion)
          return false
        microphoneState.value = previousState
        throw error
      }
    },
    pressNexus(durationMs: number) {
      runtime.value?.pressHome(durationMs)
    },
    captureRenderedFrame(): Promise<HTMLCanvasElement | null> {
      const current = runtime.value
      if (current === null) {
        return Promise.resolve(null)
      }
      return current.captureRenderedFrame()
    },
    async saveRenderedScreenshot(input: { titleName: string, xboxTitleId?: string }): Promise<boolean> {
      const current = runtime.value
      if (current === null || typeof current.saveRenderedScreenshot !== 'function') {
        return false
      }
      return await current.saveRenderedScreenshot({
        titleName: input.titleName,
        xboxTitleId: input.xboxTitleId ?? currentTitleId.value ?? undefined,
      })
    },
    async sendText(text: string): Promise<boolean> {
      const current = runtime.value
      if (current === null || typeof current.sendText !== 'function') {
        return false
      }
      const pending = pendingSystemUiTransaction.value
      const sent = await current.sendText(text, pending?.id)
      if (sent && pending) {
        pendingSystemUiTransaction.value = null
      }
      return sent
    },
    async cancelSystemUiTransaction(): Promise<boolean> {
      const current = runtime.value
      const pending = pendingSystemUiTransaction.value
      pendingSystemUiTransaction.value = null
      if (!pending || current === null || typeof current.sendTransaction !== 'function') {
        return false
      }
      return await current.sendTransaction(pending.id, {})
    },
  }

  function applyMicrophoneIntent(
    enabled: boolean,
    source: StreamMicrophoneActivationSource,
  ): void {
    microphoneIntentVersion++
    microphoneState.value = {
      ...microphoneState.value,
      desiredEnabled: enabled,
      activationSource: enabled ? source : 'none',
      phase: resolveMicrophonePhase(enabled, microphoneState.value.capturing, microphoneState.value.paused),
    }
  }

  function applyMicrophoneResult(enabled: boolean): void {
    microphoneState.value = {
      ...microphoneState.value,
      desiredEnabled: enabled,
      open: enabled,
      capturing: enabled,
      paused: !enabled,
      activationSource: enabled ? microphoneState.value.activationSource : 'none',
      phase: resolveMicrophonePhase(enabled, enabled, !enabled),
    }
  }
}

function createIdleMicrophoneState(owner: StreamMicrophoneSnapshot['owner']): StreamMicrophoneSnapshot {
  return {
    owner,
    startWithSession: false,
    desiredEnabled: false,
    open: false,
    capturing: false,
    paused: true,
    phase: 'closed',
    activationSource: 'none',
  }
}

function resolveMicrophonePhase(
  desiredEnabled: boolean,
  capturing: boolean,
  paused: boolean,
): StreamMicrophoneSnapshot['phase'] {
  if (capturing && !paused) {
    return 'live'
  }
  if (capturing && paused) {
    return 'paused'
  }
  if (desiredEnabled) {
    return 'starting'
  }
  return 'closed'
}
