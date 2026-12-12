import type { UnlistenFn } from '@tauri-apps/api/event'
import type {
  DeviceSample,
  GamepadBackend,
  GamepadSnapshot,
  InputDevice,
  InputSamplingObservation,
  RawPadState,
  RumbleResult,
} from './backend'
import type { GamepadRumbleEffectDto, LogicalPadStateDto } from './contract'
import type { GamepadPreferences } from './preferences'
import { listen } from '@tauri-apps/api/event'
import { rpc } from '../../services/rpc'
import { setNativeKeyboardAvailable } from './native-keyboard-context'

interface NativeSamplingObservationDto {
  source: string
  sampledAtMs: number
  pollCount: number
  publishedCount: number
  pollingHz: number
  publishedHz: number
  gapP95Ms: number
  gapMaxMs: number
  readP95Ms: number
  fifoDepthMax: number
  fifoExpiredCount: number
  resyncCount: number
  rumbleDispatched: number
  rumbleFallbackCount: number
  ownerTransitions: number
  fseActive: boolean
}

export interface NativeInputSnapshotDto {
  nativeKeyboardAvailable?: boolean
  devices: InputDevice[]
  activeDeviceId: string | null
  owner: 'ui' | 'stream' | 'blocked'
  streamReady: boolean
  uiCapturing: boolean
  exclusiveCapture: boolean
  keyboardObserving: boolean
  keyboardState: LogicalPadStateDto
  isBackground?: boolean
  physicalState: LogicalPadStateDto
  physicalRaw?: RawPadState
  deviceSamples?: DeviceSample[]
  uiState: LogicalPadStateDto
  gameState: LogicalPadStateDto
  sequence: number
  observedAtMs: number
  error?: string | null
  sampling?: NativeSamplingObservationDto
}

function projectSampling(obs?: NativeSamplingObservationDto): InputSamplingObservation | undefined {
  if (!obs)
    return undefined
  return {
    source: 'native-rust',
    sampledAtMs: obs.sampledAtMs,
    pollCount: obs.pollCount,
    publishedCount: obs.publishedCount,
    pollingHz: obs.pollingHz,
    publishedHz: obs.publishedHz,
    gap: { count: obs.pollCount, retained: obs.pollCount, capacity: 512, p95Ms: obs.gapP95Ms, maxMs: obs.gapMaxMs },
    read: { count: obs.pollCount, retained: obs.pollCount, capacity: 512, p95Ms: obs.readP95Ms, maxMs: obs.readP95Ms },
    dispatch: { count: obs.publishedCount, retained: obs.publishedCount, capacity: 512, p95Ms: 0, maxMs: 0 },
    fifoDepthMax: obs.fifoDepthMax,
    fifoExpiredCount: obs.fifoExpiredCount,
    resyncCount: obs.resyncCount,
    rumbleDispatched: obs.rumbleDispatched,
    rumbleFallbackCount: obs.rumbleFallbackCount,
    ownerTransitions: obs.ownerTransitions,
    fseActive: obs.fseActive,
  }
}

function projectSnapshot(native: NativeInputSnapshotDto): GamepadSnapshot {
  let samples: DeviceSample[]
  if (native.deviceSamples && native.deviceSamples.length > 0) {
    samples = native.deviceSamples
  }
  else if (native.activeDeviceId) {
    samples = [{
      deviceId: native.activeDeviceId,
      state: native.physicalState,
      raw: native.physicalRaw,
    }]
  }
  else {
    samples = []
  }

  return {
    devices: native.devices ?? [],
    samples,
    sequence: native.sequence ?? 0,
    observedAt: native.observedAtMs ?? 0,
    error: native.error ?? null,
    sampling: projectSampling(native.sampling),
    authoritativeGameState: native.gameState,
    authoritativeUiState: native.uiState,
  }
}

function toRustPreferences(prefs: GamepadPreferences) {
  return {
    backgroundPolicy: prefs.backgroundPolicy,
    controlSource: prefs.controlSource,
    gameControls: prefs.gameControls,
    vibration: prefs.vibration,
    vibrationStrength: prefs.vibrationStrength,
    vibrationChannels: prefs.vibrationChannels,
    streamShortcuts: prefs.streamShortcuts,
    uiHaptics: prefs.uiHaptics,
    dualsenseTriggerRumbleEmulation: prefs.dualsenseTriggerRumbleEmulation,
    gamepadLedFeedback: prefs.gamepadLedFeedback,
  }
}

/** 原生 Rust 手柄驱动与权威业务引擎的前端瘦适配层。 */
export class NativeGamepadBackend implements GamepadBackend {
  readonly kind = 'native' as const
  readonly authoritativeFromBackend = true as const
  private unlistenSnapshot: UnlistenFn | undefined
  private unlistenResync: UnlistenFn | undefined
  private unlistenShortcut: UnlistenFn | undefined
  private active = false

  async start(onSnapshot: (snapshot: GamepadSnapshot) => void, onShortcut?: (target: 'menu' | 'diagnostics') => void): Promise<void> {
    if (this.active)
      return
    this.active = true
    try {
      this.unlistenSnapshot = await listen<NativeInputSnapshotDto>('gamepad:snapshot', (event) => {
        if (this.active && event.payload) {
          setNativeKeyboardAvailable(event.payload.nativeKeyboardAvailable === true)
          onSnapshot(projectSnapshot(event.payload))
        }
      })
      this.unlistenShortcut = await listen<'menu' | 'diagnostics'>('gamepad:shortcut', (event) => {
        if (this.active && (event.payload === 'menu' || event.payload === 'diagnostics'))
          onShortcut?.(event.payload)
      })
      this.unlistenResync = await listen('gamepad:needs-resync', async () => {
        if (!this.active)
          return
        try {
          const fresh = await rpc.gamepad.getSnapshot()
          if (this.active) {
            setNativeKeyboardAvailable(fresh.nativeKeyboardAvailable === true)
            onSnapshot(projectSnapshot(fresh))
          }
        }
        catch (error) {
          console.warn('[gamepad][native] resync fetch failed', error)
        }
      })
      const initial = await rpc.gamepad.getSnapshot()
      if (this.active) {
        setNativeKeyboardAvailable(initial.nativeKeyboardAvailable === true)
        onSnapshot(projectSnapshot(initial))
      }
    }
    catch (error) {
      await this.stop()
      throw error
    }
  }

  async stop(): Promise<void> {
    this.active = false
    setNativeKeyboardAvailable(false)
    this.unlistenSnapshot?.()
    this.unlistenResync?.()
    this.unlistenShortcut?.()
    this.unlistenSnapshot = undefined
    this.unlistenResync = undefined
    this.unlistenShortcut = undefined
    await rpc.gamepad.stopRumble().catch(() => {})
  }

  async rumble(_deviceId: string, effect: GamepadRumbleEffectDto): Promise<RumbleResult> {
    return this.rumbleWithSource(effect, 'game')
  }

  async rumbleWithSource(effect: GamepadRumbleEffectDto, source: 'game' | 'ui' | 'test'): Promise<RumbleResult> {
    try {
      return await rpc.gamepad.rumble({ effect, source })
    }
    catch {
      return 'failed'
    }
  }

  async stopRumble(_deviceId: string): Promise<void> {
    await rpc.gamepad.stopRumble().catch(() => {})
  }

  async configure(preferences: GamepadPreferences): Promise<void> {
    await rpc.gamepad.configure(toRustPreferences(preferences)).catch(() => {})
  }

  async setBackground(isBackground: boolean | undefined): Promise<void> {
    await rpc.gamepad.setBackground({ isBackground: isBackground ?? null }).catch(() => {})
  }

  async setStreamReady(ready: boolean): Promise<void> {
    await rpc.gamepad.setStreamReady({ ready }).catch(() => {})
  }

  async setUiCapture(key: string, active: boolean, exclusive = false): Promise<void> {
    await rpc.gamepad.setUiCapture({ key, active, exclusive }).catch(() => {})
  }

  async setKeyboardObservation(key: string, active: boolean): Promise<void> {
    await rpc.gamepad.setKeyboardObservation({ key, active }).catch(() => {})
  }

  async setRawObservation(enabled: boolean): Promise<void> {
    await rpc.gamepad.setRawObservation({ enabled }).catch(() => {})
  }

  async selectDevice(id: string): Promise<boolean> {
    try {
      const res = await rpc.gamepad.selectDevice({ id })
      return res.selected
    }
    catch {
      return false
    }
  }

  async setKeyboardState(state: LogicalPadStateDto, uiState?: LogicalPadStateDto): Promise<void> {
    await rpc.gamepad.setKeyboardState({ state, uiState: uiState ?? null }).catch(() => {})
  }

  async setVirtualState(state: LogicalPadStateDto): Promise<void> {
    await rpc.gamepad.setVirtualState({ state }).catch(() => {})
  }

  async setSystemHome(pressed: boolean): Promise<void> {
    await rpc.gamepad.setSystemHome({ pressed }).catch(() => {})
  }

  async rescan(): Promise<void> {
    await rpc.gamepad.rescan().catch(() => {})
  }
}
