import type { RuntimeFeatureCapabilities } from '../config/runtime-features'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { rpc } from '../../services/rpc'
import { BROWSER_ONLY_FEATURES } from '../config/runtime-features'
import { BrowserGamepadBackend } from './browser-backend'
import { InputController } from './input-controller'
import { NativeGamepadBackend } from './native-backend'
import { GAMEPAD_CONFIG_KEYS, parseGamepadPreferences } from './preferences'

export const inputController = new InputController()
let initialized: Promise<void> | undefined
let saved: Record<string, unknown> = {}
let saveQueue: Promise<void> = Promise.resolve()
let backendSwitchQueue: Promise<void> = Promise.resolve()
let activeBackendKind: 'browser' | 'native' | null = null
let lastKnownBackground: boolean | undefined
let disposeFocus: (() => void) | undefined
let disposeMenu: (() => void) | undefined
const configListeners = new Set<(config: Record<string, unknown>) => void>()

export function gamepadConfig(): Record<string, unknown> {
  return { ...saved }
}

export function subscribeGamepadConfig(listener: (config: Record<string, unknown>) => void): () => void {
  configListeners.add(listener)
  listener(gamepadConfig())
  return () => configListeners.delete(listener)
}

function applySavedConfig(): void {
  inputController.configure(parseGamepadPreferences(saved))
  for (const listener of configListeners) {
    try {
      listener(gamepadConfig())
    }
    catch (error) {
      console.warn('[gamepad] configuration listener failed', error)
    }
  }
}

async function applyBackendForFeatures(features: RuntimeFeatureCapabilities): Promise<void> {
  const desired: 'browser' | 'native' = features.nativeGamepad ? 'native' : 'browser'
  if (activeBackendKind === desired)
    return

  if (activeBackendKind !== null) {
    await inputController.stop()
    activeBackendKind = null
  }

  if (desired === 'native') {
    try {
      await inputController.start(new NativeGamepadBackend())
      activeBackendKind = 'native'
      inputController.setInitializationError(null)
      inputController.setBackground(lastKnownBackground)
      return
    }
    catch (error) {
      console.warn('[gamepad] native backend failed to start, falling back to browser backend', error)
      inputController.setInitializationError(`nativeFallback: ${String(error)}`)
    }
  }

  await inputController.start(new BrowserGamepadBackend())
  activeBackendKind = 'browser'
  inputController.setBackground(lastKnownBackground)
}

export async function syncGamepadBackendForRuntimeFeatures(
  prefetched?: RuntimeFeatureCapabilities,
): Promise<RuntimeFeatureCapabilities> {
  const features = prefetched ?? await rpc.config.getRuntimeFeatures().catch(() => BROWSER_ONLY_FEATURES)
  const task = backendSwitchQueue.then(async () => {
    await applyBackendForFeatures(features)
    applySavedConfig()
  })
  backendSwitchQueue = task.catch(() => {})
  await task
  return features
}

export function saveGamepadConfig(patch: Record<string, unknown>): Promise<void> {
  const values = structuredClone(patch)
  const save = saveQueue.then(async () => {
    const result = await rpc.config.set({ patch: values })
    saved = result as Record<string, unknown>
    applySavedConfig()
  })
  saveQueue = save.catch(() => {})
  return save
}

export function initializeGamepadInput(): Promise<void> {
  initialized ??= (async () => {
    await import.meta.hot?.data.gamepadShutdown
    try {
      saved = await rpc.config.get({ keys: [...GAMEPAD_CONFIG_KEYS] }) as Record<string, unknown>
    }
    catch (error) {
      // 配置读取失败仍可用默认输入；错误保留在高级诊断。
      inputController.setInitializationError(`configReadFailed: ${String(error)}`)
    }
    applySavedConfig()
    disposeMenu = inputController.onMenuRequested((target) => {
      window.dispatchEvent(new CustomEvent('stream-menu-toggle-requested', { detail: { source: 'gamepad', target } }))
    })
    // 应用活动状态消费 Tauri 窗口焦点事件；keep-active 策略在公共层忽略它。
    const appWindow = getCurrentWindow()
    let eventReceived = false
    disposeFocus = await appWindow.onFocusChanged(({ payload }) => {
      eventReceived = true
      lastKnownBackground = !payload
      inputController.setBackground(lastKnownBackground)
    }).catch(() => undefined)
    const focused = await appWindow.isFocused().catch(() => undefined)
    if (!eventReceived) {
      lastKnownBackground = focused === undefined ? undefined : !focused
      inputController.setBackground(lastKnownBackground)
    }

    const features = await rpc.config.getRuntimeFeatures().catch(() => BROWSER_ONLY_FEATURES)
    await applyBackendForFeatures(features)
  })()
  return initialized
}

if (import.meta.hot) {
  import.meta.hot.dispose((data) => {
    data.gamepadShutdown = (async () => {
      await initialized?.catch(() => {})
      disposeFocus?.()
      disposeMenu?.()
      activeBackendKind = null
      await inputController.stop()
    })()
  })
}
