import { createApp } from 'vue'
import App from './App.vue'
import { syncPreferredGameLanguage } from './app/game-language'
import { applyTheme } from './app/theme'
import { installUiMotionInput } from './app/ui-motion'
import { i18n, setUiLocale } from './i18n'

import { ensureShellGamepadListening } from './navigation/core'
import { router } from './router'
import { rpc } from './services/rpc'
import { recordStreamTrace } from './services/runtime-trace'
import { devWarn } from './shared/dev-log'
import { installKeyboardFallbackBridge } from './shared/gamepad/keyboard-fallback-bridge'
import { initializeGamepadInput, inputController } from './shared/gamepad/runtime'
import { withOperationTimeout } from './streaming/execution/async-operation'
import './styles/base.css'
import './styles/tokens.css'
import './styles/theme.scss'

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

async function bootstrap(): Promise<void> {
  installUiMotionInput()
  ensureShellGamepadListening()
  installKeyboardFallbackBridge()
  void initializeGamepadInput().catch(error => devWarn('[gamepad] initialization failed:', error))
  let lastSignature = ''
  let lastInputStatus: ReturnType<typeof inputController.getSnapshot> | undefined
  let lastSampling: ReturnType<typeof inputController.getSnapshot>['sampling']
  inputController.subscribe((snapshot) => {
    if (snapshot.sampling && snapshot.sampling !== lastSampling) {
      lastSampling = snapshot.sampling
      void recordStreamTrace('input', { event: 'gamepadSamplingObserved', payload: snapshot.sampling })
    }
    if (lastInputStatus?.backend === snapshot.backend && lastInputStatus.owner === snapshot.owner
      && lastInputStatus.activeDeviceId === snapshot.activeDeviceId && lastInputStatus.isBackground === snapshot.isBackground
      && lastInputStatus.preferences.backgroundPolicy === snapshot.preferences.backgroundPolicy) {
      return
    }
    lastInputStatus = snapshot
    const payload = { backend: snapshot.backend, owner: snapshot.owner, activeDeviceId: snapshot.activeDeviceId, backgroundPolicy: snapshot.preferences.backgroundPolicy, isBackground: snapshot.isBackground }
    const signature = JSON.stringify(payload)
    if (signature === lastSignature)
      return
    lastSignature = signature
    void recordStreamTrace('input', { event: 'gamepadInputChanged', payload })
  })
  const configSync = rpc.config.get({ keys: ['locale', 'theme', 'preferred_game_language'] }).then((config) => {
    if (isRecord(config)) {
      if (typeof config.locale === 'string') {
        setUiLocale(config.locale)
      }
      syncPreferredGameLanguage(config.preferred_game_language)
      if (typeof config.theme === 'string') {
        applyTheme(config.theme as any)
      }
      else {
        applyTheme('dark')
      }
    }
  }).catch((error) => {
    devWarn('[renderer] failed to sync config:', error)
  })

  // 给本地配置读取 250ms 窗口以消除首屏语言/主题闪烁；超时后立即挂载避免启动阻塞。
  await withOperationTimeout(configSync, 250, 'startupConfigSyncTimeout').catch(() => {})
  createApp(App).use(router).use(i18n).mount('#app')
}

void bootstrap()
