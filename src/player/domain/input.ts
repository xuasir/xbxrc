import type {
  LogicalButtonsStateDto,
  LogicalPadStateDto,
} from '@shared/gamepad/contract'

export interface GamepadFrame {
  gamepadIndex: number
  state: LogicalPadStateDto
  /** 单调时钟中的逻辑态观测时间；自定义 Driver 可省略，由入队边界补齐。 */
  observedAtMs?: number
  /** Main逻辑源的续期预算；后台keep-active允许宿主定时器降频，队列等待仍独立有界。 */
  sourceAgeBudgetMs?: number
  sampledAtMs?: number
  sampleSequence?: number
  resetReason?: 'owner-changed' | 'device-changed' | 'controls-changed'
}

export interface PointerFrame {
  events: Array<PointerEvent>
}

export interface MouseFrame {
  X: number
  Y: number
  WheelX: number
  WheelY: number
  Buttons: number
  Relative: number
}

export interface KeyboardFrame {
  pressed: boolean
  keyCode: number
  key: string
}

export interface ProcessedVideoFrameMetadata {
  serverDataKey: number
  firstFramePacketArrivalTimeMs: number
  frameSubmittedTimeMs: number
  frameDecodedTimeMs: number
  frameRenderedTimeMs: number
  /** 原始 rVFC 时间，仅用于观测；预计呈现时间属于解码完成代理。 */
  observation?: {
    callbackTimeMs: number
    receiveTime?: number
    expectedDisplayTime?: number
    presentationTime?: number
    processingDuration?: number
  }
  feedbackEligible?: boolean
}

export interface InputRuntimeConfig {
  /** 内部执行域选择；宿主支持真实 DataChannel 转移时启用 Worker。 */
  inputExecution?: 'auto' | 'main'
  preventResolutionDrops: boolean
  vibrationEnabled: boolean
  vibrationStrength: VibrationStrengthPreset
}

export type VibrationStrengthPreset = 'realistic' | 'enhanced' | 'full'

export function DEFAULT_LOGICAL_BUTTONS_STATE(): LogicalButtonsStateDto {
  return {
    south: 0,
    east: 0,
    west: 0,
    north: 0,
    l1: 0,
    r1: 0,
    l2: 0,
    r2: 0,
    l3: 0,
    r3: 0,
    view: 0,
    menu: 0,
    home: 0,
    dpadUp: 0,
    dpadDown: 0,
    dpadLeft: 0,
    dpadRight: 0,
  }
}

export function DEFAULT_LOGICAL_PAD_STATE(): LogicalPadStateDto {
  return {
    buttons: DEFAULT_LOGICAL_BUTTONS_STATE(),
    leftStick: {
      x: 0,
      y: 0,
    },
    rightStick: {
      x: 0,
      y: 0,
    },
    leftTrigger: 0,
    rightTrigger: 0,
  }
}

export function DEFAULT_GAMEPAD_FRAME(gamepadIndex = 0): GamepadFrame {
  return {
    gamepadIndex,
    state: DEFAULT_LOGICAL_PAD_STATE(),
  }
}
