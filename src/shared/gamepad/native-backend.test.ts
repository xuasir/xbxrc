import { beforeEach, describe, expect, it, vi } from 'vitest'
import { NativeGamepadBackend } from './native-backend'
import { hasNativeKeyboard } from './native-keyboard-context'
import { neutralState } from './state'

const harness = vi.hoisted(() => ({
  listeners: new Map<string, (event: { payload: unknown }) => unknown>(),
  removals: new Map<string, ReturnType<typeof vi.fn>>(),
  getSnapshot: vi.fn(),
  stopRumble: vi.fn(async () => {}),
}))
vi.mock('@tauri-apps/api/event', () => ({
  listen: vi.fn(async (name: string, listener: (event: { payload: unknown }) => unknown) => {
    harness.listeners.set(name, listener)
    const remove = vi.fn(() => harness.listeners.delete(name))
    harness.removals.set(name, remove)
    return remove
  }),
}))
vi.mock('../../services/rpc', () => ({ rpc: { gamepad: {
  getSnapshot: harness.getSnapshot,
  stopRumble: harness.stopRumble,
} } }))

beforeEach(() => {
  harness.listeners.clear()
  harness.removals.clear()
  harness.getSnapshot.mockReset().mockResolvedValue({
    devices: [],
    activeDeviceId: null,
    physicalState: neutralState(),
    gameState: neutralState(),
    sequence: 0,
    observedAtMs: 0,
  })
  harness.stopRumble.mockClear()
})

describe('native shortcut event delivery', () => {
  it('projects consumed UI and game states from the same native snapshot', async () => {
    const game = neutralState()
    game.buttons.home = 1
    const ui = neutralState()
    harness.getSnapshot.mockResolvedValueOnce({
      devices: [],
      activeDeviceId: null,
      physicalState: neutralState(),
      nativeKeyboardAvailable: true,
      gameState: game,
      uiState: ui,
      sequence: 1,
      observedAtMs: 10,
    })
    const backend = new NativeGamepadBackend()
    const snapshot = vi.fn()
    await backend.start(snapshot)
    expect(hasNativeKeyboard()).toBe(true)
    expect(snapshot.mock.lastCall?.[0]).toMatchObject({
      authoritativeGameState: game,
      authoritativeUiState: ui,
    })
    await backend.stop()
    expect(hasNativeKeyboard()).toBe(false)
  })

  it('forwards menu and diagnostics events and detaches them when stopping', async () => {
    const backend = new NativeGamepadBackend()
    const shortcut = vi.fn()
    await backend.start(vi.fn(), shortcut)
    const deliver = harness.listeners.get('gamepad:shortcut')!
    deliver({ payload: 'menu' })
    deliver({ payload: 'diagnostics' })
    deliver({ payload: 'unknown' })
    expect(shortcut.mock.calls).toEqual([['menu'], ['diagnostics']])
    await backend.stop()
    deliver({ payload: 'menu' })
    expect(shortcut).toHaveBeenCalledTimes(2)
    expect(harness.removals.get('gamepad:shortcut')).toHaveBeenCalledOnce()
    expect(harness.listeners.size).toBe(0)
  })

  it('cleans all listeners when the initial snapshot fails', async () => {
    harness.getSnapshot.mockRejectedValueOnce(new Error('snapshot failed'))
    const backend = new NativeGamepadBackend()
    await expect(backend.start(vi.fn(), vi.fn())).rejects.toThrow('snapshot failed')
    expect(harness.listeners.size).toBe(0)
    expect(harness.removals.get('gamepad:shortcut')).toHaveBeenCalledOnce()
  })
})
