import type { LatencySummary } from '../latency-window'
import type { GamepadRumbleEffectDto, LogicalPadStateDto } from './contract'
import type { GamepadPreferences } from './preferences'

export interface InputSamplingObservation {
  source: 'browserPoll' | 'native-rust'
  sampledAtMs: number
  pollCount: number
  publishedCount: number
  pollingHz?: number
  publishedHz?: number
  windowStartedAtMs?: number
  firstPollSequence?: number
  gap: LatencySummary
  read: LatencySummary
  dispatch: LatencySummary
  fifoDepthMax?: number
  fifoExpiredCount?: number
  resyncCount?: number
  rumbleDispatched?: number
  rumbleFallbackCount?: number
  ownerTransitions?: number
  fseActive?: boolean
}

export type GamepadBackendKind = 'browser' | 'native'
export type RumbleResult = 'applied' | 'unsupported' | 'failed'
export type DeviceFamily = 'xbox-360' | 'xbox-one' | 'xbox-series' | 'xbox-elite' | 'dual-sense' | 'dual-sense-edge' | 'dual-shock4' | 'switch-pro' | 'joy-con' | 'generic'
export type DeviceConnectionKind = 'usb' | 'bluetooth' | 'wireless-dongle' | 'builtin-handheld' | 'unknown'
export type DevicePowerState = 'unknown' | 'wired' | 'on-battery' | 'charging' | 'charged'
export type DeviceDriverKind = 'sony-hid' | 'macos-gc' | 'windows-wgi' | 'windows-xinput' | 'generic-hid'

export interface InputDeviceCapabilities {
  standard: boolean
  rumble: boolean
  triggerRumble: boolean
  adaptiveTriggers: boolean
  battery: boolean
  led: boolean
  touchpad: boolean
  extraButtons: Array<{ index: number, label: string }>
}

export interface InputDeviceClassification {
  isHandheldBuiltin: boolean
  isSteamVirtual: boolean
  isVirtualController: boolean
}

export interface InputDevice {
  /** 连接期身份；重新连接和更换后端会产生新身份。 */
  id: string
  name: string
  standard: boolean
  rumble: boolean
  triggerRumble?: boolean
  adaptiveTriggers?: boolean
  /** 同型号同布局复用扩展按钮配置，连接期身份仍使用 id。 */
  layoutKey?: string
  driver?: DeviceDriverKind
  family?: DeviceFamily
  connection?: DeviceConnectionKind
  powerState?: DevicePowerState
  batteryPercent?: number
  vendorId?: number
  productId?: number
  playerIndex?: number
  classification?: InputDeviceClassification
  capabilities?: InputDeviceCapabilities
}

export interface RawPadState {
  buttons: number[]
  axes: number[]
}

export interface DeviceSample {
  deviceId: string
  state: LogicalPadStateDto
  raw?: RawPadState
}

export interface GamepadSnapshot {
  devices: InputDevice[]
  samples: DeviceSample[]
  sequence: number
  observedAt: number
  error: string | null
  sampling?: InputSamplingObservation
}

export interface GamepadBackend {
  readonly kind: GamepadBackendKind
  start: (onSnapshot: (snapshot: GamepadSnapshot) => void) => Promise<void>
  stop: () => Promise<void>
  rumble: (deviceId: string, effect: GamepadRumbleEffectDto) => Promise<RumbleResult>
  stopRumble: (deviceId: string) => Promise<void>
  rumbleWithSource?: (effect: GamepadRumbleEffectDto, source: 'game' | 'ui' | 'test') => Promise<RumbleResult>
  configure?: (preferences: GamepadPreferences) => Promise<void>
  setBackground?: (isBackground: boolean | undefined) => Promise<void>
  setStreamReady?: (ready: boolean) => Promise<void>
  setUiCapture?: (key: string, active: boolean, exclusive?: boolean) => Promise<void>
  setKeyboardObservation?: (key: string, active: boolean) => Promise<void>
  setRawObservation?: (enabled: boolean) => Promise<void>
  selectDevice?: (id: string) => Promise<boolean>
  setKeyboardState?: (state: LogicalPadStateDto, uiState?: LogicalPadStateDto) => Promise<void>
  setVirtualState?: (state: LogicalPadStateDto) => Promise<void>
  setSystemHome?: (pressed: boolean) => Promise<void>
  rescan?: () => Promise<void>
}

export function emptyGamepadSnapshot(): GamepadSnapshot {
  return { devices: [], samples: [], sequence: 0, observedAt: 0, error: null }
}
