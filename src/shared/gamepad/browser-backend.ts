import type { DeviceSample, GamepadBackend, GamepadSnapshot, InputDevice, InputSamplingObservation, RawPadState, RumbleResult } from './backend'
import type { GamepadRumbleEffectDto, LogicalPadStateDto } from './contract'
import type { ButtonKey } from './state'
import { LatencyWindow } from '../latency-window'
import { MAX_RAW_AXES, MAX_RAW_BUTTONS } from './raw-input'
import { axisValue, buttonValue, neutralState } from './state'

interface BrowserActuator {
  effects?: readonly string[]
  type?: string
  playEffect?: (type: 'dual-rumble' | 'trigger-rumble', parameters: {
    duration: number
    startDelay: number
    strongMagnitude: number
    weakMagnitude: number
    leftTrigger?: number
    rightTrigger?: number
  }) => Promise<string>
  reset?: () => Promise<string>
}

export interface BrowserPad {
  index: number
  id: string
  connected: boolean
  mapping: string
  buttons: readonly { value: number, pressed: boolean }[]
  axes: readonly number[]
  vibrationActuator?: BrowserActuator | null
}

export interface BrowserInputEnvironment {
  getGamepads: () => ArrayLike<BrowserPad | null>
  requestFrame: (callback: () => void) => number
  cancelFrame: (id: number) => void
  now: () => number
  startTimer?: (callback: () => void, intervalMs: number) => ReturnType<typeof setInterval>
  stopTimer?: (id: ReturnType<typeof setInterval>) => void
  subscribeDeviceChanges?: (callback: () => void) => () => void
}

const SAMPLE_INTERVAL_MS = 4
const SNAPSHOT_HEARTBEAT_MS = 100

const STANDARD_BUTTONS: readonly ButtonKey[] = [
  'south',
  'east',
  'west',
  'north',
  'l1',
  'r1',
  'l2',
  'r2',
  'view',
  'menu',
  'l3',
  'r3',
  'dpadUp',
  'dpadDown',
  'dpadLeft',
  'dpadRight',
  'home',
]

export function browserPadState(pad: BrowserPad): LogicalPadStateDto {
  const state = neutralState()
  if (pad.mapping !== 'standard')
    return state
  STANDARD_BUTTONS.forEach((key, index) => {
    state.buttons[key] = buttonValue(pad.buttons[index]?.value)
  })
  state.leftStick = { x: axisValue(pad.axes[0]), y: axisValue(pad.axes[1]) }
  state.rightStick = { x: axisValue(pad.axes[2]), y: axisValue(pad.axes[3]) }
  state.leftTrigger = state.buttons.l2
  state.rightTrigger = state.buttons.r2
  return state
}

function supportsRumble(pad: BrowserPad): boolean {
  const actuator = pad.vibrationActuator
  return typeof actuator?.playEffect === 'function'
    && (actuator.effects?.includes('dual-rumble') === true || actuator.type === 'dual-rumble' || actuator.effects?.includes('trigger-rumble') === true)
}

function browserRawState(pad: BrowserPad): RawPadState {
  return {
    buttons: Array.from({ length: Math.min(pad.buttons.length, MAX_RAW_BUTTONS) }, (_, index) => buttonValue(pad.buttons[index]?.value)),
    axes: Array.from({ length: Math.min(pad.axes.length, MAX_RAW_AXES) }, (_, index) => axisValue(pad.axes[index])),
  }
}

function browserLayoutKey(pad: BrowserPad): string {
  return JSON.stringify(['browser', pad.id.slice(0, 256), pad.mapping.slice(0, 32), Math.min(pad.buttons.length, MAX_RAW_BUTTONS), Math.min(pad.axes.length, MAX_RAW_AXES)])
}

function padMatches(pad: BrowserPad, raw?: RawPadState): boolean {
  return !!raw && raw.buttons.length === Math.min(pad.buttons.length, MAX_RAW_BUTTONS)
    && raw.axes.length === Math.min(pad.axes.length, MAX_RAW_AXES)
    && raw.buttons.every((value, index) => value === buttonValue(pad.buttons[index]?.value))
    && raw.axes.every((value, index) => value === axisValue(pad.axes[index]))
}

interface BrowserDevice {
  id: string
  name: string
  pad: BrowserPad
  mapping: string
  device: InputDevice
  sample: DeviceSample
}

export class BrowserGamepadBackend implements GamepadBackend {
  readonly kind = 'browser' as const
  private listener: ((snapshot: GamepadSnapshot) => void) | undefined
  private frame: number | undefined
  private timer?: ReturnType<typeof setInterval>
  private timerIntervalMs?: number
  private disposeDeviceChanges?: () => void
  private lastPublished?: GamepadSnapshot
  private sequence = 0
  private deviceGeneration = 0
  private generation = 0
  private readonly devices = new Map<number, BrowserDevice>()
  private readonly seen = new Set<number>()
  private readonly sampleGap = new LatencyWindow()
  private readonly readCost = new LatencyWindow()
  private readonly dispatchCost = new LatencyWindow()
  private lastSampleAt?: number
  private publishedCount = 0
  private statsStartedAt = 0
  private statsPollCount = 0
  private statsPublishedCount = 0
  private sampling?: InputSamplingObservation

  constructor(private readonly environment: BrowserInputEnvironment = {
    getGamepads: () => navigator.getGamepads(),
    requestFrame: callback => requestAnimationFrame(callback),
    cancelFrame: id => cancelAnimationFrame(id),
    now: () => performance.now(),
    startTimer: (callback, intervalMs) => setInterval(callback, intervalMs),
    stopTimer: id => clearInterval(id),
    subscribeDeviceChanges: (callback) => {
      window.addEventListener('gamepadconnected', callback)
      window.addEventListener('gamepaddisconnected', callback)
      return () => {
        window.removeEventListener('gamepadconnected', callback)
        window.removeEventListener('gamepaddisconnected', callback)
      }
    },
  }) {}

  async start(onSnapshot: (snapshot: GamepadSnapshot) => void): Promise<void> {
    if (this.listener)
      return
    this.listener = onSnapshot
    this.sequence = 0
    this.lastPublished = undefined
    this.lastSampleAt = undefined
    this.publishedCount = this.statsPollCount = this.statsPublishedCount = 0
    this.statsStartedAt = this.environment.now()
    this.sampling = undefined
    this.sampleGap.reset()
    this.readCost.reset()
    this.dispatchCost.reset()
    const generation = ++this.generation
    this.disposeDeviceChanges = this.environment.subscribeDeviceChanges?.(() => {
      if (generation === this.generation && this.listener)
        this.sample(true)
    })
    const tick = () => {
      if (generation !== this.generation || !this.listener)
        return
      this.frame = undefined
      try {
        this.sample()
      }
      finally {
        if (generation === this.generation)
          this.frame = this.environment.requestFrame(tick)
      }
    }
    tick()
  }

  async stop(): Promise<void> {
    ++this.generation
    this.listener = undefined
    this.disposeDeviceChanges?.()
    this.disposeDeviceChanges = undefined
    if (this.frame !== undefined)
      this.environment.cancelFrame(this.frame)
    this.frame = undefined
    if (this.timer !== undefined)
      this.environment.stopTimer?.(this.timer)
    this.timer = undefined
    this.timerIntervalMs = undefined
    const stopping = [...this.devices.values()].map(device => this.stopRumble(device.id))
    this.devices.clear()
    await Promise.all(stopping)
  }

  private sample(force = false): void {
    const observedAt = this.environment.now()
    // 空设备保留100ms探测和心跳；热插拔事件即时读取，实体设备恢复4ms补采。
    if (!force && this.timerIntervalMs === SNAPSHOT_HEARTBEAT_MS && this.lastSampleAt !== undefined && observedAt - this.lastSampleAt < SNAPSHOT_HEARTBEAT_MS)
      return
    if (this.lastSampleAt !== undefined)
      this.sampleGap.record(observedAt - this.lastSampleAt)
    this.lastSampleAt = observedAt
    this.sequence++
    let changed = !this.lastPublished
    let error: string | null = null
    this.seen.clear()
    try {
      const pads = this.environment.getGamepads()
      for (let index = 0; index < pads.length; index++) {
        const pad = pads[index]
        if (!pad?.connected)
          continue
        this.seen.add(pad.index)
        let previous = this.devices.get(pad.index)
        if (previous?.name !== pad.id) {
          if (previous)
            void this.stopRumble(previous.id)
          previous = undefined
        }
        const standard = pad.mapping === 'standard'
        const rumble = supportsRumble(pad)
        const triggerRumble = pad.vibrationActuator?.effects?.includes('trigger-rumble') === true
        const layoutKey = previous?.mapping === pad.mapping
          && previous.sample.raw?.buttons.length === Math.min(pad.buttons.length, MAX_RAW_BUTTONS)
          && previous.sample.raw?.axes.length === Math.min(pad.axes.length, MAX_RAW_AXES)
          ? previous.device.layoutKey
          : browserLayoutKey(pad)
        if (!previous) {
          const id = `browser:${pad.index}:${++this.deviceGeneration}`
          this.devices.set(pad.index, { id, name: pad.id, pad, mapping: pad.mapping, device: { id, name: pad.id, standard, rumble, triggerRumble, layoutKey }, sample: { deviceId: id, state: browserPadState(pad), raw: browserRawState(pad) } })
          changed = true
          continue
        }
        previous.pad = pad
        previous.mapping = pad.mapping
        if (previous.device.standard !== standard || previous.device.rumble !== rumble || previous.device.triggerRumble !== triggerRumble || previous.device.layoutKey !== layoutKey) {
          previous.device = { ...previous.device, standard, rumble, triggerRumble, layoutKey }
          previous.sample = { deviceId: previous.id, state: browserPadState(pad), raw: browserRawState(pad) }
          changed = true
        }
        else if (!padMatches(pad, previous.sample.raw)) {
          // 状态保持不可变，消费者可以安全复用上一帧作为边沿基线。
          previous.sample = { deviceId: previous.id, state: browserPadState(pad), raw: browserRawState(pad) }
          changed = true
        }
      }
      for (const [index, device] of this.devices) {
        if (!this.seen.has(index)) {
          void this.stopRumble(device.id)
          this.devices.delete(index)
          changed = true
        }
      }
    }
    catch (failure) {
      error = failure instanceof Error ? failure.message : String(failure)
      for (const device of this.devices.values())
        void this.stopRumble(device.id)
      changed ||= this.devices.size > 0
      this.devices.clear()
    }
    this.readCost.record(this.environment.now() - observedAt)
    this.syncTimer()
    if (!changed && error === this.lastPublished?.error && observedAt - this.lastPublished.observedAt < SNAPSHOT_HEARTBEAT_MS)
      return
    this.publishedCount++
    const elapsed = observedAt - this.statsStartedAt
    if (!this.sampling || elapsed >= 1000) {
      const gap = this.sampleGap.snapshot()
      this.sampling = { source: 'browserPoll', sampledAtMs: observedAt, pollCount: this.sequence, publishedCount: this.publishedCount, pollingHz: elapsed >= 1000 ? (this.sequence - this.statsPollCount) * 1000 / elapsed : undefined, publishedHz: elapsed >= 1000 ? (this.publishedCount - this.statsPublishedCount) * 1000 / elapsed : undefined, windowStartedAtMs: observedAt - (gap.meanMs ?? 0) * gap.retained, firstPollSequence: this.sequence - gap.retained, gap, read: this.readCost.snapshot(), dispatch: this.dispatchCost.snapshot() }
      this.statsStartedAt = observedAt
      this.statsPollCount = this.sequence
      this.statsPublishedCount = this.publishedCount
    }
    const devices: InputDevice[] = []
    const samples: DeviceSample[] = []
    for (const device of this.devices.values()) {
      devices.push(device.device)
      samples.push(device.sample)
    }
    const snapshot: GamepadSnapshot = { devices, samples, sequence: this.sequence, observedAt, error, sampling: this.sampling }
    this.lastPublished = snapshot
    const dispatchStartedAt = this.environment.now()
    this.listener?.(snapshot)
    this.dispatchCost.record(this.environment.now() - dispatchStartedAt)
  }

  private syncTimer(): void {
    if (!this.listener || !this.environment.startTimer)
      return
    const intervalMs = this.devices.size ? SAMPLE_INTERVAL_MS : SNAPSHOT_HEARTBEAT_MS
    if (this.timer !== undefined && this.timerIntervalMs === intervalMs)
      return
    if (this.timer !== undefined)
      this.environment.stopTimer?.(this.timer)
    const generation = this.generation
    this.timerIntervalMs = intervalMs
    this.timer = this.environment.startTimer(() => {
      if (generation === this.generation && this.listener)
        this.sample()
    }, intervalMs)
  }

  async rumble(deviceId: string, effect: GamepadRumbleEffectDto): Promise<RumbleResult> {
    const device = [...this.devices.values()].find(device => device.id === deviceId)
    if (!device || !supportsRumble(device.pad))
      return 'unsupported'
    if (!device.device.triggerRumble && (effect.leftTrigger > 0 || effect.rightTrigger > 0) && effect.strongMagnitude === 0 && effect.weakMagnitude === 0)
      return 'unsupported'
    const generation = this.generation
    try {
      const result = await device.pad.vibrationActuator!.playEffect!(device.device.triggerRumble ? 'trigger-rumble' : 'dual-rumble', {
        startDelay: Number.isFinite(effect.startDelayMs) ? Math.max(0, effect.startDelayMs) : 0,
        duration: Number.isFinite(effect.durationMs) ? Math.max(0, effect.durationMs) : 0,
        strongMagnitude: buttonValue(effect.strongMagnitude),
        weakMagnitude: buttonValue(effect.weakMagnitude),
        ...(device.device.triggerRumble ? { leftTrigger: buttonValue(effect.leftTrigger), rightTrigger: buttonValue(effect.rightTrigger) } : {}),
      })
      return generation === this.generation && this.devices.get(device.pad.index)?.id === deviceId
        && result === 'complete'
        ? 'applied'
        : 'failed'
    }
    catch {
      return 'failed'
    }
  }

  async stopRumble(deviceId: string): Promise<void> {
    const actuator = [...this.devices.values()].find(device => device.id === deviceId)?.pad.vibrationActuator
    try {
      if (actuator?.reset)
        await actuator.reset()
      else if (actuator?.playEffect)
        await actuator.playEffect(actuator.effects?.includes('trigger-rumble') ? 'trigger-rumble' : 'dual-rumble', { startDelay: 0, duration: 0, strongMagnitude: 0, weakMagnitude: 0, leftTrigger: 0, rightTrigger: 0 })
    }
    catch {
      // 设备断开时停止震动可失败，输入生命周期仍继续关闭。
    }
  }
}
