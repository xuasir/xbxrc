import type { RuntimeFeatureCapabilities } from '../config/runtime-features'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const mocks = vi.hoisted(() => ({
  get: vi.fn(),
  features: vi.fn(async (): Promise<RuntimeFeatureCapabilities> => ({ nativeMedia: true, nativeGamepad: true })),
  set: vi.fn(),
  startedNative: vi.fn(async () => {}),
  focus: vi.fn(async () => () => {}),
}))
vi.mock('../../services/rpc', () => ({ rpc: { config: { get: mocks.get, set: mocks.set, getRuntimeFeatures: mocks.features } } }))
vi.mock('@tauri-apps/api/window', () => ({ getCurrentWindow: () => ({ onFocusChanged: mocks.focus, isFocused: async () => true }) }))
vi.mock('./native-backend', () => ({ NativeGamepadBackend: class {
  kind = 'native' as const
  start = mocks.startedNative
  stop = async () => {}
  rumble = async () => 'applied' as const
  stopRumble = async () => {}
} }))

beforeEach(() => {
  vi.resetModules()
  vi.clearAllMocks()
  mocks.get.mockResolvedValue({ ui_haptics: true })
  mocks.features.mockResolvedValue({ nativeMedia: true, nativeGamepad: true })
})

describe('gamepad runtime configuration', () => {
  it('starts native backend when runtime features expose nativeGamepad', async () => {
    mocks.features.mockResolvedValueOnce({ nativeMedia: false, nativeGamepad: true })
    const runtime = await import('./runtime')
    await runtime.initializeGamepadInput()
    expect(mocks.startedNative).toHaveBeenCalledOnce()
    expect(runtime.inputController.getSnapshot()).toMatchObject({ backend: 'native' })
  })

  it('reports a native startup error through initialization diagnostics', async () => {
    mocks.startedNative.mockRejectedValueOnce(new Error('native unavailable'))
    const runtime = await import('./runtime')
    await expect(runtime.initializeGamepadInput()).rejects.toThrow('native unavailable')
    expect(runtime.inputController.getSnapshot().error).toContain('native unavailable')
  })

  it('notifies configuration listeners only on initialization and successful persistence', async () => {
    const runtime = await import('./runtime')
    const listener = vi.fn()
    const dispose = runtime.subscribeGamepadConfig(listener)
    expect(listener).toHaveBeenCalledOnce()
    await runtime.initializeGamepadInput()
    expect(listener).toHaveBeenCalledTimes(2)
    runtime.inputController.setStreamReady(true)
    runtime.inputController.setBackground(true)
    expect(listener).toHaveBeenCalledTimes(2)
    mocks.set.mockRejectedValueOnce(new Error('write failed'))
    await expect(runtime.saveGamepadConfig({ gamepad_control_source: 'keyboard' })).rejects.toThrow()
    expect(listener).toHaveBeenCalledTimes(2)
    mocks.set.mockResolvedValue({ gamepad_control_source: 'keyboard' })
    await runtime.saveGamepadConfig({ gamepad_control_source: 'keyboard' })
    expect(listener.mock.lastCall?.[0]).toEqual({ gamepad_control_source: 'keyboard' })
    dispose()
    await runtime.saveGamepadConfig({ gamepad_control_source: 'keyboard' })
    expect(listener).toHaveBeenCalledTimes(3)
  })

  it('starts native defaults with a visible diagnostic when config loading fails', async () => {
    mocks.get.mockRejectedValueOnce(new Error('disk unavailable'))
    const runtime = await import('./runtime')
    await runtime.initializeGamepadInput()
    expect(runtime.inputController.getSnapshot()).toMatchObject({ backend: 'native', preferences: { backgroundPolicy: 'keep-active' }, error: 'configReadFailed: Error: disk unavailable' })
    expect(mocks.startedNative).toHaveBeenCalledOnce()
  })

  it('applies normalized saved values including DualSense and LED toggles', async () => {
    const runtime = await import('./runtime')
    await runtime.initializeGamepadInput()
    mocks.set.mockResolvedValue({
      gamepad_background_policy: 'follow-app',
      ui_haptics: true,
      dualsense_trigger_rumble_emulation: false,
      gamepad_led_feedback: false,
    })
    await runtime.saveGamepadConfig({
      gamepad_background_policy: 'follow-app',
      dualsense_trigger_rumble_emulation: false,
      gamepad_led_feedback: false,
    })
    expect(runtime.inputController.getSnapshot()).toMatchObject({
      backend: 'native',
      preferences: {
        backend: 'native',
        backgroundPolicy: 'follow-app',
        uiHaptics: true,
        dualsenseTriggerRumbleEmulation: false,
        gamepadLedFeedback: false,
      },
    })
    expect(mocks.startedNative).toHaveBeenCalledOnce()
  })

  it('keeps one native backend when runtime capabilities are refreshed', async () => {
    const runtime = await import('./runtime')
    await runtime.initializeGamepadInput()
    await runtime.syncGamepadBackendForRuntimeFeatures()
    expect(mocks.startedNative).toHaveBeenCalledOnce()
    expect(runtime.inputController.getSnapshot()).toMatchObject({ backend: 'native' })
  })

  it('preserves effective settings on a failed save and allows the next save', async () => {
    const runtime = await import('./runtime')
    await runtime.initializeGamepadInput()
    mocks.set.mockRejectedValueOnce(new Error('write failed'))
    await expect(runtime.saveGamepadConfig({ gamepad_background_policy: 'follow-app' })).rejects.toThrow('write failed')
    expect(runtime.inputController.getSnapshot().preferences.backgroundPolicy).toBe('keep-active')
    mocks.set.mockResolvedValue({ gamepad_background_policy: 'follow-app' })
    await runtime.saveGamepadConfig({ gamepad_background_policy: 'follow-app' })
    expect(runtime.inputController.getSnapshot().preferences.backgroundPolicy).toBe('follow-app')
  })
})
