<script setup lang="ts">
import type { DiagnosticCapture } from '@shared/rpc/runtimeTrace'

import type { RenderControlsValue } from '../shared/config/render-controls'
import type { StreamDiagnosticGroup } from '../streaming/stream-panel-view-models'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'
import { navigationEngine } from '@/navigation/core/engine'
import { Focusable, FocusScope } from '@/navigation/core/vue'
import xboxLogoIcon from '../assets/nav/xbox-logo.svg'
import streamDiagnosticsIcon from '../assets/stream/stream-diagnostics.svg'
import BrandedLoading from '../components/common/BrandedLoading.vue'
import SpatialNavIconButton from '../components/navigation/SpatialNavIconButton.vue'
import SettingDisplayOptionsSheet from '../components/settings/SettingDisplayOptionsSheet.vue'
import StreamActionSheet from '../components/stream/StreamActionSheet.vue'
import StreamAlertSheet from '../components/stream/StreamAlertSheet.vue'
import StreamAudioSheet from '../components/stream/StreamAudioSheet.vue'
import StreamExperiencePanel from '../components/stream/StreamExperiencePanel.vue'
import StreamMicrophoneStatus from '../components/stream/StreamMicrophoneStatus.vue'
import StreamNativeDiagnosticsPanel from '../components/stream/StreamNativeDiagnosticsPanel.vue'
import StreamStatusNotice from '../components/stream/StreamStatusNotice.vue'
import StreamTextSheet from '../components/stream/StreamTextSheet.vue'
import StreamXboxButton from '../components/stream/StreamXboxButton.vue'
import { inputUiTrace } from '../navigation/core/input-trace'
import { SPATIAL_NAV_NODE_IDS, SPATIAL_NAV_SCOPE_IDS } from '../navigation/spatial-nav.constants'
import { events } from '../services/events'
import { rpc } from '../services/rpc'
import { copyRenderControls } from '../shared/config/render-controls'
import { setNativeMkbEnabled } from '../shared/gamepad/keyboard-fallback-bridge'
import { resolveEnhancementBinding } from '../streaming/enhancements'
import { renderStateLabel } from '../streaming/runtime/render-state'
import { buildFailureClipboard, captureStreamFailure, failureDiagnosticRows, streamFailureBody, streamFailureTitle } from '../streaming/stream-errors'
import { useStreamPageOperations } from '../streaming/stream-page-operations'
import { initialDiagnosticGroup } from '../streaming/stream-panel-view-models'
import { exportStreamRuntimeTrace } from '../streaming/trace-export'
import { useStreamExecution } from '../streaming/useStreamExecution'
import { useXStreamPageUi } from '../streaming/xstream-page-ui'
import { streamInputRouteController } from './stream/stream-input-route-controller'

const { t, te } = useI18n()
const router = useRouter()
const route = useRoute()

const controller = useStreamExecution({
  route,
  router,
  t,
  te,
})
const {
  route: streamRoute,
  ability,
  execution,
  actions,
} = controller
const {
  eyebrow,
  displayName,
} = streamRoute
const {
  isConnected,
  isLoading,
  statusText,
  failure,
  cleanupState,
  warningPhase,
  errorKind,
  startupBoundedRetry,
  hasError,
  warningVisible,
  renderControls,
  renderControlsSource,
  renderState,
  experienceMetricsVisible,
  nativeDiagnosticsVisible,
  experienceMetricsViewModel,
  nativeDiagnosticsViewModel,
  enhancementBindings,
  sessionHealth,
  audioVolume,
  microphone,
  microphoneOpen,
} = execution
const dismissWarning = actions.dismissWarning
const operations = useStreamPageOperations(t)
const exportInFlight = ref(false)
const screenshotBusy = ref(false)
const screenshotMessage = ref('')
const screenshotError = ref(false)
const quickActionsActive = ref(false)
const mkbEnabled = ref(false)
const mkbSupported = computed(() => execution.capabilities.value?.effectiveTitleSupportsMkb === true)
let disposeNativeMenu: (() => void) | undefined
let screenshotNoticeTimer: ReturnType<typeof setTimeout> | undefined
const sendingText = computed(() => operations.pending.text === true)
const exportingSrComparison = computed(() => operations.pending.export === true || exportInFlight.value)
const lastMenuAction = ref<string | null>(null)
const appVersion = ref('')
let pageDisposed = false
const waitingSnapshot = ref<ReturnType<typeof captureStreamFailure> | null>(null)
const menuError = computed(() => ['microphone', 'powerOff', 'fullscreen', 'superResolution', 'export', 'traceExport'].map(key => operations.errors[key as keyof typeof operations.errors]).find(Boolean) ?? '')
const menuBusy = computed(() => exportInFlight.value || Object.values(operations.pending).some(Boolean))
const localFailure = ref<ReturnType<typeof captureStreamFailure> | null>(null)
const pageFailure = computed(() => failure.value ?? localFailure.value)
const pageHasError = computed(() => pageFailure.value !== null)
const waitingForFirstFrame = computed(() => isConnected.value && !execution.hasPresentedFrame.value && !pageHasError.value)
const waitingForConnection = computed(() => (isLoading.value || waitingForFirstFrame.value) && !pageHasError.value && !execution.closing.value)
const waitingSeconds = ref(0)
let waitingTimer: ReturnType<typeof setInterval> | undefined
let waitingStartedAt = 0
watch(() => execution.sessionUiPhase.value, (phase) => {
  if (phase === 'subscribing') {
    waitingStartedAt = performance.now()
    waitingSeconds.value = 0
  }
}, { flush: 'sync' })
watch(waitingForConnection, (waiting) => {
  clearInterval(waitingTimer)
  waitingTimer = undefined
  if (waiting) {
    waitingStartedAt ||= performance.now()
    waitingTimer = setInterval(() => {
      waitingSeconds.value = Math.floor((performance.now() - waitingStartedAt) / 1_000)
    }, 1_000)
  }
}, { immediate: true })
const exportSrComparisonError = ref('')
const busyStatusText = computed(() => operations.pending.exit ? t('streamPage.failure.returning') : operations.pending.powerOff ? t('streamPage.failure.poweringOff') : execution.closing.value ? t('streamPage.failure.ending') : waitingForFirstFrame.value ? t('streamPage.waiting.firstFrame') : statusText.value || t('streamPage.status.preparing'))

interface StreamMenuActionViewModel {
  id: string
  label: string
  value?: string
  dividerBefore?: boolean
  danger?: boolean
  disabled?: boolean
  busy?: boolean
}

const pageUi = useXStreamPageUi({
  getIsConnected: () => isConnected.value,
  getIsLoading: () => isLoading.value || waitingForFirstFrame.value,
  getHasError: () => pageHasError.value,
  getErrorKind: () => errorKind.value,
  getWarningVisible: () => warningVisible.value,
  getMkbEnabled: () => mkbEnabled.value,
})
const {
  state: pageState,
  actions: pageActions,
} = pageUi
const {
  hasInteractiveSheet,
  overlayState,
  showFailedSheet,
  showWarningSheet,
  shouldShowChrome,
  isMenuSheetOpen,
  isDiagnosticsMenuSheetOpen,
  isDiagnosticDetailsOpen,
  isDisplaySheetOpen,
  isAudioSheetOpen,
  isTextSheetOpen,
  isExportErrorSheetOpen,
  isPowerOffConfirmOpen,
} = pageState
const {
  revealChrome,
  openSheet,
  closeSheet,
} = pageActions
// 手柄导航或按键输出期间保持快捷区可见，完成后重新开始隐藏计时。
const shouldShowQuickActions = computed(() => shouldShowChrome.value || quickActionsActive.value)
const showBusyOverlay = computed(() => overlayState.value === 'loading' || (!pageHasError.value && (execution.closing.value || operations.pending.exit || operations.pending.powerOff)))

watch(() => ({
  sessionId: execution.sessionId.value,
  ready: execution.hasPresentedFrame.value && !execution.closing.value,
  hudVisible: shouldShowQuickActions.value || experienceMetricsVisible.value || warningVisible.value || screenshotMessage.value.length > 0,
  modalVisible: hasInteractiveSheet.value || showBusyOverlay.value || pageHasError.value || showWarningSheet.value,
  mkbEnabled: mkbEnabled.value && mkbSupported.value,
}), (facts) => {
  setNativeMkbEnabled(facts.mkbEnabled)
  if (facts.sessionId)
    void rpc.nativeRtc.updateDesktopUi(facts).catch(() => {})
}, { flush: 'post', immediate: true })

const diagnosticGroup = ref<StreamDiagnosticGroup | null>(null)

function closeDiagnosticDetails(): void {
  const wasOpen = isDiagnosticDetailsOpen.value
  if (nativeDiagnosticsVisible.value)
    actions.toggleNativeDiagnostics()
  closeSheet('diagnosticDetails')
  if (wasOpen && !pageHasError.value && !showWarningSheet.value)
    void moveStreamSpatialNavFocusToPostOverlaySink()
}

// 同一临时 UI owner 负责菜单到详情的切换，保持输入捕获连续。
watch(nativeDiagnosticsVisible, (visible) => {
  if (visible) {
    diagnosticGroup.value ??= initialDiagnosticGroup(execution.diagnostics.value)
    openSheet('diagnosticDetails')
  }
  else {
    closeSheet('diagnosticDetails')
  }
}, { flush: 'sync' })

watch(execution.sessionId, () => {
  diagnosticGroup.value = null
})

function applyStreamUiWindowClass(active: boolean): void {
  // 串流页运行在上层透明 UI 窗口，需要显式切换全局页面底色。
  const method = active ? 'add' : 'remove'
  document.body.classList[method]('stream-ui-window')
  document.getElementById('app')?.classList[method]('stream-ui-window')
}

onMounted(() => {
  applyStreamUiWindowClass(true)
  void rpc.app.getVersion().then((version) => {
    if (!pageDisposed)
      appVersion.value = version
  }).catch(() => {})
  disposeNativeMenu = events.on('nativeRtc.event', (event) => {
    if (event.kind === 'menuWakeRequested' && event.sessionId === execution.sessionId.value)
      handleStreamMenuToggleRequested(new CustomEvent('stream-menu-toggle-requested', { detail: { target: event.target } }))
  })
  window.addEventListener('stream-menu-toggle-requested', handleStreamMenuToggleRequested)
})

onBeforeUnmount(() => {
  clearInterval(waitingTimer)
  clearTimeout(screenshotNoticeTimer)
  pageDisposed = true
  disposeNativeMenu?.()
  setNativeMkbEnabled(false)
  operations.invalidate(undefined, 'unmount')
  applyStreamUiWindowClass(false)
  void streamInputRouteController.resetOnLeaveStream()
  window.removeEventListener('stream-menu-toggle-requested', handleStreamMenuToggleRequested)
})

// 串流页是 plain layout，需要自己提供独立焦点域和默认焦点。
const defaultFocusId = computed(() =>
  SPATIAL_NAV_NODE_IDS.streamPage.menu,
)

const queueDetails = computed(() => sessionHealth.value?.queue)

const queueMetrics = computed(() => {
  const details = queueDetails.value
  if (details == null) {
    return []
  }

  return [
    {
      id: 'total',
      label: t('streamPage.queue.total'),
      seconds: details.estimatedTotalWaitTimeInSeconds,
    },
    {
      id: 'allocation',
      label: t('streamPage.queue.allocation'),
      seconds: details.estimatedAllocationTimeInSeconds,
    },
    {
      id: 'provisioning',
      label: t('streamPage.queue.provisioning'),
      seconds: details.estimatedProvisioningTimeInSeconds,
    },
  ].filter(item => typeof item.seconds === 'number')
})

const hostRegistrationRetryingNotice = computed(() => {
  const boundedRetry = startupBoundedRetry.value
  if (
    boundedRetry == null
    || boundedRetry.reason !== 'waitingForServerRegistration'
    || boundedRetry.status !== 'retrying'
  ) {
    return ''
  }
  return t('streamPage.status.waitingForHostRegistrationRetry')
})

const experienceBinding = computed(() =>
  resolveEnhancementBinding(enhancementBindings.value, 'experience'),
)

const nativeDiagnosticsBinding = computed(() =>
  resolveEnhancementBinding(enhancementBindings.value, 'nativeDiagnostics'),
)

watch([isDiagnosticDetailsOpen, isConnected, pageHasError, showWarningSheet, nativeDiagnosticsBinding], ([open, connected, failed, warning, binding]) => {
  if (nativeDiagnosticsVisible.value && (!open || failed || warning || (!connected && binding.phase !== 'mounted')))
    closeDiagnosticDetails()
})

const microphoneBinding = computed(() =>
  resolveEnhancementBinding(enhancementBindings.value, 'microphone'),
)

const exportSrComparisonErrorActions = computed(() => [
  {
    id: 'stream.export.retry',
    label: t('streamPage.failure.tryAgain'),
    primary: true,
    busy: exportingSrComparison.value,
  },
  {
    id: 'stream.export.dismiss',
    label: t('streamPage.failure.close'),
  },
])

const canUseDiagnosticsMenu = computed(
  () =>
    ability.canToggleExperienceMetrics.value
    || ability.canToggleNativeDiagnostics.value
    || ability.canExportSuperResolutionComparison.value,
)

const streamMenuActions = computed<StreamMenuActionViewModel[]>(() => {
  if (!isConnected.value) {
    return [
      ...(lastMenuAction.value && menuError.value ? [{ id: 'retryOperation', label: t('streamPage.failure.tryAgain') }] : []),
      {
        id: 'exit',
        label: t(streamRoute.targetType.value === 'home' ? 'streamPage.actions.disconnect' : 'streamPage.actions.endCloud'),
        danger: true,
      },
    ]
  }

  const items: StreamMenuActionViewModel[] = []

  items.push({ id: 'quickActions', label: t('streamPage.quickActions.navigate') })
  if (mkbSupported.value) {
    items.push({ id: 'mouseKeyboard', label: t('streamPage.actions.mouseKeyboard'), value: t(mkbEnabled.value ? 'streamPage.actions.mouseKeyboardOn' : 'streamPage.actions.mouseKeyboardOff') })
  }

  if (ability.canPressNexus.value) {
    items.push({
      id: 'pressNexus',
      label: t('streamPage.actions.pressNexus'),
    })
  }

  if (ability.canLongPressNexus.value) {
    items.push({
      id: 'longPressNexus',
      label: t('streamPage.actions.longPressNexus'),
    })
  }

  if (ability.canOpenDisplaySettings.value) {
    items.push({
      id: 'display',
      label: t('streamPage.actions.display'),
      value: renderStateLabel(renderState.value, t),
    })
  }

  if (ability.canOpenAudioSettings.value) {
    items.push({
      id: 'audio',
      label: t('streamPage.actions.audio'),
      value: `${Math.round(audioVolume.value * 100)}%`,
    })
  }

  if (ability.canToggleMicrophone.value) {
    const micEnabled = microphone.value.desiredEnabled || microphoneOpen.value
    items.push({
      id: 'microphone',
      label: micEnabled
        ? t('streamPage.actions.closeMic')
        : t('streamPage.actions.openMic'),
      value: t(micEnabled ? 'setting.values.on' : 'setting.values.off'),
    })
  }

  if (ability.canSendText.value) {
    items.push({
      id: 'sendText',
      label: t('streamPage.actions.sendText'),
    })
  }

  items.push({
    id: 'fullscreen',
    label: t('streamPage.actions.fullscreen'),
  })

  const hasNonDangerBefore = items.length > 0
  if (ability.canPowerOffConsole.value) {
    items.push({
      id: 'powerOffExit',
      label: t('streamPage.actions.powerOffExit'),
      dividerBefore: hasNonDangerBefore,
      danger: true,
    })
  }

  items.push({
    id: 'exit',
    label: t(streamRoute.targetType.value === 'home' ? 'streamPage.actions.disconnect' : 'streamPage.actions.endCloud'),
    dividerBefore: hasNonDangerBefore && !ability.canPowerOffConsole.value,
    danger: true,
  })

  return items
})

const diagnosticCapture = ref<DiagnosticCapture | null>(null)
const diagnosticsMenuActions = computed<StreamMenuActionViewModel[]>(() => {
  const items: StreamMenuActionViewModel[] = []
  if (ability.canToggleExperienceMetrics.value) {
    items.push({
      id: 'toggleExperience',
      label: execution.experienceMetricsVisible.value
        ? t('streamPage.diagnosticsMenu.hideExperience')
        : t('streamPage.diagnosticsMenu.showExperience'),
      value: t(execution.experienceMetricsVisible.value ? 'setting.values.on' : 'setting.values.off'),
    })
  }
  if (ability.canToggleNativeDiagnostics.value) {
    items.push({
      id: 'toggleNativeDiagnostics',
      label: execution.nativeDiagnosticsVisible.value
        ? t('streamPage.diagnosticsMenu.hideNativeDiagnostics')
        : t('streamPage.diagnosticsMenu.showNativeDiagnostics'),
      value: t(execution.nativeDiagnosticsVisible.value ? 'setting.values.on' : 'setting.values.off'),
    })
  }
  if (ability.canExportSuperResolutionComparison.value) {
    items.push({
      id: 'exportSuperResolutionComparison',
      label: exportingSrComparison.value
        ? t('streamPage.actions.exportingSuperResolutionComparison')
        : t('streamPage.actions.exportSuperResolutionComparison'),
      busy: exportingSrComparison.value,
      disabled: renderState.value.engine !== 'passthrough' || renderState.value.pending,
    })
  }
  const capturing = diagnosticCapture.value?.state === 'active'
  items.push({
    id: 'captureRuntimeTrace',
    label: t(capturing ? 'diagnostics.stopExport' : 'diagnostics.start'),
    value: capturing ? t('setting.values.on') : undefined,
    dividerBefore: items.length > 0,
    busy: operations.pending.traceExport === true,
  })
  items.push({ id: 'exportRuntimeTrace', label: t(operations.pending.traceExport ? 'streamPage.diagnosticsMenu.exportingRuntimeTrace' : 'streamPage.diagnosticsMenu.exportRuntimeTrace'), busy: operations.pending.traceExport === true })
  return items
})

const failureDetails = computed(() => pageFailure.value ? failureDiagnosticRows(pageFailure.value, cleanupState.value, t, appVersion.value) : [])
const failureClipboard = computed(() => pageFailure.value ? buildFailureClipboard(pageFailure.value, cleanupState.value, t, appVersion.value) : '')
const failureFeedback = computed(() => operations.errors.retry || operations.errors.login || operations.errors.exit || operations.errors.powerOff || operations.errors.traceExport || (cleanupState.value === 'running' || cleanupState.value === 'pending' ? t(`streamPage.failure.cleanup.${cleanupState.value}`) : ''))
const failedSheetActions = computed(() => {
  const list: Array<{ id: string, label: string, primary?: boolean, disabled?: boolean, busy?: boolean }> = []
  if (pageFailure.value?.error.kind === 'powerOffFailed') {
    list.push({ id: 'stream.failure.powerOff', label: t('streamPage.failure.retryPowerOff'), primary: true, busy: operations.pending.powerOff === true })
  }
  else if (pageFailure.value?.error.kind === 'auth') {
    list.push({ id: 'stream.failure.login', label: t(operations.pending.login ? 'streamPage.failure.loggingIn' : 'streamPage.failure.login'), primary: true, busy: operations.pending.login === true })
  }
  else if (pageFailure.value?.error.retryable) {
    list.push({ id: 'stream.failure.retry', label: t(operations.pending.retry ? 'streamPage.failure.reconnecting' : cleanupState.value === 'pending' ? 'streamPage.failure.retryCleanup' : 'streamPage.failure.reconnect'), primary: true, busy: operations.pending.retry === true || cleanupState.value === 'running' })
  }
  list.push({ id: 'stream.failure.exit', label: t(operations.pending.exit ? 'streamPage.failure.returning' : streamRoute.exitRoute.value !== (streamRoute.targetType.value === 'home' ? '/xhome' : '/xcloud') ? 'streamPage.failure.backSource' : streamRoute.targetType.value === 'home' ? 'streamPage.failure.backHome' : 'streamPage.failure.backCloud'), primary: list.length === 0, busy: operations.pending.exit === true })
  list.push({ id: 'stream.failure.exportTrace', label: t(operations.pending.traceExport ? 'streamPage.diagnosticsMenu.exportingRuntimeTrace' : 'streamPage.diagnosticsMenu.exportRuntimeTrace'), busy: operations.pending.traceExport === true || cleanupState.value === 'running' })
  return list
})
const statusNotice = computed(() => {
  if (pageHasError.value || !isConnected.value || showWarningSheet.value)
    return ''
  if (warningVisible.value)
    return t(warningPhase.value === 'firstFrame' ? 'streamPage.failure.waitingTitle' : 'streamPage.failure.stallTitle')
  if (execution.lifecyclePhase.value === 'recovering' || execution.diagnostics.value.isRecovering)
    return t('streamPage.failure.recovering')
  if (execution.diagnostics.value.isDisplaySupplyLimited)
    return t('streamPage.experience.notices.displaySupplyLimited')
  return ''
})
watch(warningVisible, (visible) => {
  waitingSnapshot.value = visible ? captureStreamFailure({ error: { kind: 'unknown', code: warningPhase.value === 'firstFrame' ? 'firstFrameWait' : 'playbackStall', retryable: false, message: '' }, phase: warningPhase.value, targetType: streamRoute.targetType.value, stats: execution.performanceSnapshot.value }) : null
}, { immediate: true })
function invalidateLocalOperations(preservePowerOff = false): void {
  for (const key of ['text', 'display', 'microphone', 'export', 'powerOff', 'fullscreen', 'superResolution'] as const) {
    if (key !== 'powerOff' || !preservePowerOff)
      operations.invalidate(key)
  }
}
watch(pageHasError, (failed) => {
  if (failed) {
    invalidateLocalOperations()
    exportSrComparisonError.value = ''
    lastMenuAction.value = null
  }
}, { flush: 'sync' })
watch(execution.sessionId, (id) => {
  invalidateLocalOperations(id === '' && !hasError.value)
  if (id)
    localFailure.value = null
})
// 退出 / 关机退出等断开连接后收起菜单弹窗，交给全屏 busy 与失败反馈接管。
watch(isConnected, (connected) => {
  if (!connected) {
    closeSheet('menu')
    closeSheet('diagnosticsMenu')
    closeSheet('powerOffConfirm')
  }
}, { flush: 'sync' })
watch(() => [operations.errors.exit, operations.errors.powerOff], ([exitError, powerOffError]) => {
  if (!isConnected.value && (exitError || powerOffError)) {
    const powerOffFailed = powerOffError && operations.errorCodes.powerOff !== 'navigationFailed'
    localFailure.value = captureStreamFailure({ error: { kind: powerOffFailed ? 'powerOffFailed' : 'navigationFailed', code: powerOffFailed ? 'powerOffRejected' : 'streamNavigationFailed', retryable: false, message: exitError || powerOffError || '' }, phase: warningPhase.value, targetType: streamRoute.targetType.value })
  }
})

watch(failure, (next, previous) => {
  if (!next && previous)
    localFailure.value = null
})

const warningSheetActions = computed(() => [
  {
    id: 'stream.alert.warning.wait',
    label: t('streamPage.warning.keepWaiting'),
    primary: true,
    busy: operations.pending.exit === true,
  },
  {
    id: 'stream.alert.warning.exit',
    label: t(operations.pending.exit ? 'streamPage.failure.returning' : 'streamPage.failure.endStream'),
    busy: operations.pending.exit === true,
  },
])

function formatQueueSeconds(seconds: number): string {
  if (seconds < 60) {
    return `${seconds}s`
  }

  const minutes = Math.floor(seconds / 60)
  const remainingSeconds = seconds % 60
  if (remainingSeconds === 0) {
    return `${minutes}m`
  }

  return `${minutes}m ${remainingSeconds}s`
}

async function toggleFullscreen(): Promise<void> {
  await actions.toggleFullscreen()
}

async function powerOffAndDisconnect(): Promise<void> {
  await actions.powerOffAndDisconnect()
}
function closePowerOffConfirmation(): void {
  if (operations.pending.powerOff)
    return
  closeSheet('powerOffConfirm')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}
async function confirmPowerOff(): Promise<void> {
  if (!isConnected.value || pageHasError.value || menuBusy.value)
    return
  lastMenuAction.value = 'powerOffExit'
  await operations.run('powerOff', powerOffAndDisconnect, undefined, { completeOnUnmount: true })
}
async function cancelConnection(): Promise<void> {
  await operations.run('exit', () => disconnectStream({ navigateBack: true, reason: 'cancelConnection' }), undefined, { completeOnUnmount: true })
}

function openActionSheet(): void {
  openSheet('menu')
}

async function moveStreamSpatialNavFocusToPostOverlaySink(): Promise<void> {
  const identity = route.fullPath
  await nextTick()
  if (pageDisposed || route.fullPath !== identity || hasInteractiveSheet.value || !navigationEngine.isTopmostScope(SPATIAL_NAV_SCOPE_IDS.streamPage))
    return
  const sink = document.getElementById(SPATIAL_NAV_NODE_IDS.streamPage.focusSink)
  if (sink instanceof HTMLElement) {
    navigationEngine.focusElement(sink, false, false)
  }
}

function closeActionSheet(): void {
  closeSheet('menu')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

async function engageQuickActions(focusXbox = false): Promise<void> {
  if (!isConnected.value || pageHasError.value || execution.closing.value)
    return
  // 先接住 UI 输入，再关闭菜单，保持按键归属连续。
  quickActionsActive.value = true
  revealChrome()
  void streamInputRouteController.captureUiInput('quickActions')
  closeSheet('menu')
  if (focusXbox) {
    await nextTick()
    if (quickActionsActive.value && !pageDisposed) {
      const button = document.getElementById(SPATIAL_NAV_NODE_IDS.streamPage.xbox)
      if (button)
        navigationEngine.focusElement(button, false)
    }
  }
}

function releaseQuickActions(event?: Event): void {
  if (!quickActionsActive.value || hasInteractiveSheet.value)
    return
  event?.preventDefault()
  completeQuickAction()
}

function completeQuickAction(): void {
  quickActionsActive.value = false
  revealChrome()
  void streamInputRouteController.releaseUiInput('quickActions-close')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

function quickActionsKeydown(event: KeyboardEvent): void {
  if (event.key === 'Escape' && !event.defaultPrevented)
    releaseQuickActions(event)
}

watch([isConnected, hasInteractiveSheet, execution.closing], ([connected, sheet, closing]) => {
  if (quickActionsActive.value && (!connected || sheet || closing)) {
    quickActionsActive.value = false
    void streamInputRouteController.releaseUiInput('quickActions-close')
  }
})

function pressXbox(long = false): void {
  if (!ability.canPressNexus.value || execution.closing.value)
    return
  if (long)
    actions.longPressNexus()
  else
    actions.pressNexus()
  completeQuickAction()
}

async function saveScreenshot(): Promise<void> {
  if (screenshotBusy.value || !isConnected.value || !execution.hasPresentedFrame.value || execution.closing.value)
    return
  const session = execution.sessionId.value
  const current = () => !pageDisposed && session === execution.sessionId.value
  screenshotBusy.value = true
  completeQuickAction()
  screenshotMessage.value = ''
  clearTimeout(screenshotNoticeTimer)
  try {
    const routeTitleId = typeof route.query.xboxTitleId === 'string' ? route.query.xboxTitleId : undefined
    const effectiveTitleId = execution.currentTitleId.value ?? routeTitleId
    const savedDirect = await actions.saveNativeStreamScreenshot({
      titleName: displayName.value,
      xboxTitleId: effectiveTitleId,
    })
    if (!savedDirect) {
      const frame = await captureFrameForSrExport()
      const blob = await new Promise<Blob>((resolve, reject) => frame.toBlob(value => value ? resolve(value) : reject(new Error(t('streamPage.quickActions.captureFailed'))), 'image/png'))
      const pngBase64 = await new Promise<string>((resolve, reject) => {
        const reader = new FileReader()
        reader.onload = () => resolve(String(reader.result).split(',', 2)[1] ?? '')
        reader.onerror = () => reject(new Error(t('streamPage.quickActions.captureFailed')))
        reader.readAsDataURL(blob)
      })
      if (!current())
        return
      await rpc.data.saveStreamScreenshot({ pngBase64, titleName: displayName.value, xboxTitleId: effectiveTitleId })
    }
    if (current()) {
      screenshotError.value = false
      screenshotMessage.value = t('streamPage.quickActions.saved')
    }
  }
  catch (error) {
    if (current()) {
      screenshotError.value = true
      screenshotMessage.value = error instanceof Error && !error.message.startsWith('stream') ? error.message : t('streamPage.quickActions.captureFailed')
    }
  }
  finally {
    if (current()) {
      screenshotBusy.value = false
      screenshotNoticeTimer = setTimeout(() => {
        screenshotMessage.value = ''
      }, 4000)
    }
  }
}

watch(execution.sessionId, () => {
  screenshotBusy.value = false
  screenshotMessage.value = ''
  clearTimeout(screenshotNoticeTimer)
})

function openDiagnosticsMenu(): void {
  void rpc.runtimeTrace.getStatus().then((status) => {
    if (!pageDisposed)
      diagnosticCapture.value = status.diagnostics.capture
  }).catch(() => {})
  openSheet('diagnosticsMenu')
}

function closeDiagnosticsMenu(): void {
  operations.invalidate('export')
  operations.invalidate('traceExport')
  closeSheet('diagnosticsMenu')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

function handleStreamMenuToggleRequested(event: Event): void {
  if ((event as CustomEvent).detail?.target === 'diagnostics') {
    if (canUseDiagnosticsMenu.value && !isDiagnosticsMenuSheetOpen.value)
      openDiagnosticsMenu()
    return
  }
  // 组合键语义固定为“打开菜单”，关闭由 Back/B 键走各弹窗自身 close 流程处理。
  if (isMenuSheetOpen.value) {
    return
  }
  openActionSheet()
}

function openDisplaySheet(): void {
  openSheet('display')
}

function closeDisplaySheet(): void {
  if (operations.pending.display)
    return
  operations.invalidate('display')
  closeSheet('display')
  void moveStreamSpatialNavFocusToPostOverlaySink()
  actions.cancelRenderPreview()
}

function openAudioSheet(): void {
  openSheet('audio')
}

function closeAudioSheet(): void {
  closeSheet('audio')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

function openTextSheet(): void {
  openSheet('text')
  actions.setTextInputActive(true)
}

function closeTextSheet(cancelPendingTransaction = true): void {
  operations.invalidate('text')
  closeSheet('text')
  actions.setTextInputActive(false)
  if (cancelPendingTransaction && execution.pendingSystemUiTransaction.value !== null) {
    void actions.cancelSystemUiTransaction().catch(() => {})
  }
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

watch(execution.pendingSystemUiTransaction, (tx) => {
  if (!tx || pageDisposed || execution.closing.value)
    return
  const lower = tx.target.toLowerCase()
  if (lower.includes('virtualkeyboard') || lower.includes('sendtext') || lower.includes('text')) {
    if (!isTextSheetOpen.value)
      openTextSheet()
  }
})

async function disconnectStream(options?: { navigateBack?: boolean, reason?: string }): Promise<void> {
  await actions.disconnectStream(options)
}

async function handleFailedSheetAction(id = 'stream.failure.exit'): Promise<void> {
  revealChrome()
  if (id === 'stream.failure.exportTrace') {
    await operations.run('traceExport', current => exportStreamRuntimeTrace(() => !pageDisposed && current()))
    return
  }
  if (id === 'stream.failure.powerOff') {
    await operations.run('powerOff', actions.powerOffAndDisconnect, undefined, { completeOnUnmount: true })
    return
  }
  if (id === 'stream.failure.retry') {
    await operations.run('retry', actions.handleRetry)
    return
  }
  if (id === 'stream.failure.login') {
    await operations.run('login', actions.relogin, undefined, { completeOnUnmount: true })
    return
  }
  await operations.run('exit', () => disconnectStream({ navigateBack: true, reason: 'failedSheetExit' }), undefined, { completeOnUnmount: true })
}

async function handleWarningSheetAction(id: string): Promise<void> {
  if (id === 'stream.alert.warning.wait') {
    dismissWarning()
    closeSheet('warning')
    void moveStreamSpatialNavFocusToPostOverlaySink()
    return
  }
  await operations.run('exit', () => disconnectStream({ navigateBack: true, reason: 'warningSheetExit' }), undefined, { completeOnUnmount: true })
}

async function handleSendText(text: string): Promise<void> {
  await operations.run('text', () => actions.sendText(text), () => closeTextSheet(false))
}

function handleDisplayPreview(value: RenderControlsValue): void {
  revealChrome()
  actions.previewRenderControls(value)
}

async function handleDisplaySubmit(value: RenderControlsValue, saveAsDefault: boolean): Promise<void> {
  await operations.run('display', () => actions.saveRenderControls(value, saveAsDefault), closeDisplaySheet)
}

async function handleRestoreRenderDefaults(): Promise<void> {
  await operations.run('display', async () => actions.restoreRenderDefaults(), closeDisplaySheet)
}

async function captureFrameForSrExport(): Promise<HTMLCanvasElement> {
  const fromRuntime = await actions.captureStreamRenderedFrame()
  if (fromRuntime !== null && fromRuntime.width > 1 && fromRuntime.height > 1) {
    return fromRuntime
  }
  if (renderState.value.engine !== 'compatibility' || renderState.value.pending)
    throw new Error('streamComparisonRenderModeUnavailable')
  const source = await waitForStreamCaptureSource()
  return captureSourceFrame(source)
}

function resolveStreamCaptureSource(): HTMLCanvasElement | HTMLVideoElement | null {
  const container = document.getElementById('stream-page-video')
  if (container === null) {
    return null
  }
  const canvases = Array.from(container.querySelectorAll('canvas'))
    .filter((node): node is HTMLCanvasElement => node instanceof HTMLCanvasElement)
    .filter(node => node.width > 1 && node.height > 1)
  if (canvases.length > 0) {
    return canvases[canvases.length - 1] ?? null
  }
  const video = container.querySelector('video')
  if (video instanceof HTMLVideoElement && video.videoWidth > 1 && video.videoHeight > 1) {
    return video
  }
  return null
}

async function waitForStreamCaptureSource(timeoutMs = 2_500): Promise<HTMLCanvasElement | HTMLVideoElement> {
  const deadline = performance.now() + timeoutMs
  while (performance.now() < deadline) {
    const source = resolveStreamCaptureSource()
    if (source !== null) {
      return source
    }
    await waitForAnimationFrames(1)
  }
  throw new Error('streamCaptureSourceUnavailable')
}

function captureSourceFrame(source: HTMLCanvasElement | HTMLVideoElement): HTMLCanvasElement {
  const width = source instanceof HTMLCanvasElement ? source.width : source.videoWidth
  const height = source instanceof HTMLCanvasElement ? source.height : source.videoHeight
  const frame = document.createElement('canvas')
  frame.width = Math.max(1, width)
  frame.height = Math.max(1, height)
  const context = frame.getContext('2d')
  if (context === null) {
    throw new Error('streamFrameCaptureContextUnavailable')
  }
  context.drawImage(source, 0, 0, frame.width, frame.height)
  return frame
}

function waitForAnimationFrames(count: number): Promise<void> {
  return new Promise((resolve) => {
    let remaining = Math.max(1, count)
    const step = () => {
      remaining -= 1
      if (remaining <= 0) {
        resolve()
        return
      }
      window.requestAnimationFrame(step)
    }
    window.requestAnimationFrame(step)
  })
}

function composeSrComparisonCanvas(input: {
  before: HTMLCanvasElement
  after: HTMLCanvasElement
  beforeLabel: string
  afterLabel: string
}): HTMLCanvasElement {
  const headerHeight = 56
  const gutter = 12
  const beforeWidth = Math.max(1, input.before.width)
  const beforeHeight = Math.max(1, input.before.height)
  const afterWidth = Math.max(1, input.after.width)
  const afterHeight = Math.max(1, input.after.height)
  const contentHeight = Math.max(beforeHeight, afterHeight)
  const canvas = document.createElement('canvas')
  canvas.width = beforeWidth + afterWidth + gutter * 3
  canvas.height = contentHeight + headerHeight + gutter * 2
  const context = canvas.getContext('2d')
  if (context === null) {
    throw new Error('streamComparisonComposeContextUnavailable')
  }
  context.fillStyle = '#0b1220'
  context.fillRect(0, 0, canvas.width, canvas.height)
  context.fillStyle = '#f8fafc'
  context.font = '600 20px system-ui'
  context.textBaseline = 'middle'
  context.fillText(input.beforeLabel, gutter, headerHeight / 2)
  context.fillText(input.afterLabel, gutter * 2 + beforeWidth, headerHeight / 2)
  context.drawImage(input.before, gutter, headerHeight + gutter, beforeWidth, beforeHeight)
  context.drawImage(
    input.after,
    gutter * 2 + beforeWidth,
    headerHeight + gutter,
    afterWidth,
    afterHeight,
  )
  return canvas
}

async function saveCanvasAsPng(canvas: HTMLCanvasElement, filename: string): Promise<void> {
  const dataUrl = canvas.toDataURL('image/png')
  const payload = dataUrl.replace(/^data:image\/png;base64,/, '')
  const result = await rpc.app.saveBinaryFile({
    suggestedName: filename,
    dataBase64: payload,
  })
  if (!result.saved && !result.canceled) {
    throw new Error('streamComparisonSaveFailed')
  }
}

function resolveSrComparisonExportErrorMessage(error: unknown): string {
  const code = error instanceof Error ? error.message : String(error)
  if (code === 'streamCaptureSourceUnavailable') {
    return t('streamPage.errors.streamCaptureSourceUnavailable')
  }
  if (code === 'streamComparisonSaveFailed') {
    return t('streamPage.errors.streamComparisonSaveFailed')
  }
  if (code === 'streamComparisonRenderModeUnavailable')
    return t('streamPage.errors.streamComparisonRenderModeUnavailable')
  if (code === 'streamFrameCaptureContextUnavailable' || code === 'streamComparisonComposeContextUnavailable') {
    return t('streamPage.errors.streamFrameCaptureFailed')
  }
  return t('streamPage.errors.streamComparisonExportFailed')
}

async function waitForComparisonRendering(value: RenderControlsValue, current: () => boolean): Promise<void> {
  const startedAt = performance.now()
  while (performance.now() - startedAt < 6_000) {
    if (!current())
      throw new Error('streamExportSuperseded')
    const state = renderState.value
    if (state.engine === 'passthrough' && state.superResolution === value.superResolution && state.sharpening === (value.displayOptions.sharpness > 0 ? value.displayOptions.sharpness <= 2 ? 'soft' : 'clear' : undefined) && !state.pending)
      return
    if (state.fallbackReason && !state.pending)
      break
    await new Promise(resolve => window.setTimeout(resolve, 50))
  }
  throw new Error('streamComparisonRenderModeUnavailable')
}

async function performSuperResolutionExport(operationCurrent: () => boolean): Promise<void> {
  if (exportInFlight.value)
    throw new Error('streamExportInProgress')
  exportInFlight.value = true
  const sessionAtStart = execution.sessionId.value
  const sessionCurrent = () => !pageDisposed && !pageHasError.value && execution.sessionId.value === sessionAtStart && isConnected.value
  const current = () => sessionCurrent() && operationCurrent()
  const assertCurrent = () => {
    if (!current())
      throw new Error('streamExportSuperseded')
  }
  const original = copyRenderControls(renderControls.value)
  const alternate: RenderControlsValue = { ...copyRenderControls(original), superResolution: !original.superResolution }
  let restore: (() => void) | undefined
  try {
    await waitForComparisonRendering(original, current)
    const beforeLabel = renderStateLabel(renderState.value, t)
    const beforeFrame = await captureFrameForSrExport()
    assertCurrent()
    restore = actions.beginTemporaryRenderControls(alternate)
    await nextTick()
    assertCurrent()
    await waitForComparisonRendering(alternate, current)
    const afterLabel = renderStateLabel(renderState.value, t)
    const afterFrame = await captureFrameForSrExport()
    assertCurrent()
    const comparison = composeSrComparisonCanvas({
      before: beforeFrame,
      after: afterFrame,
      beforeLabel: `A: ${beforeLabel}`,
      afterLabel: `B: ${afterLabel}`,
    })
    const stamp = new Date().toISOString().replace(/[:.]/g, '-')
    await saveCanvasAsPng(comparison, `stream-sr-ab-${stamp}.png`)
  }
  catch (error) {
    if (current()) {
      exportSrComparisonError.value = resolveSrComparisonExportErrorMessage(error)
    }
    void rpc.runtimeTrace.recordEvent({
      event: 'exportSuperResolutionComparisonFailed',
      sessionId: execution.sessionId.value !== '' ? execution.sessionId.value : null,
      payload: {
        source: 'stream-page',
        code: error instanceof Error ? error.message : String(error),
      },
    }).catch(() => {})
    throw error
  }
  finally {
    try {
      restore?.()
      if (sessionCurrent()) {
        await waitForAnimationFrames(2)
      }
    }
    finally {
      exportInFlight.value = false
    }
  }
}

function handleAudioChange(value: number): void {
  revealChrome()
  actions.setAudioVolume(value)
}

function dismissExportSrComparisonError(): void {
  operations.invalidate('export')
  exportSrComparisonError.value = ''
  closeSheet('exportError')
  void moveStreamSpatialNavFocusToPostOverlaySink()
}

async function runSuperResolutionExport(): Promise<boolean> {
  const succeeded = await operations.run('export', performSuperResolutionExport)
  if (!succeeded && exportSrComparisonError.value && !pageHasError.value)
    openSheet('exportError')
  return succeeded
}
async function handleExportErrorAction(id: string): Promise<void> {
  if (id === 'stream.export.retry') {
    if (await runSuperResolutionExport())
      dismissExportSrComparisonError()
    return
  }
  dismissExportSrComparisonError()
}

async function handleStreamMenuAction(id: string): Promise<void> {
  if (id === 'mouseKeyboard') {
    mkbEnabled.value = !mkbEnabled.value
    closeSheet('menu')
    return
  }
  if (id === 'quickActions') {
    await engageQuickActions(true)
    return
  }
  if (id === 'powerOffExit') {
    openSheet('powerOffConfirm')
    return
  }
  if (id === 'retryOperation' && lastMenuAction.value) {
    await handleStreamMenuAction(lastMenuAction.value)
    return
  }
  const panels: Record<string, () => void> = { display: openDisplaySheet, audio: openAudioSheet, sendText: openTextSheet }
  if (panels[id]) {
    panels[id]()
    inputUiTrace.result('operationCompleted')
    return
  }
  if (id === 'pressNexus' || id === 'longPressNexus') {
    if (id === 'pressNexus')
      actions.pressNexus()
    else
      actions.longPressNexus()
    closeActionSheet()
    inputUiTrace.result('operationCompleted')
    return
  }
  const operationsByAction = {
    microphone: { operation: 'microphone', perform: actions.toggleMicrophone },
    fullscreen: { operation: 'fullscreen', perform: toggleFullscreen },
    exit: { operation: 'exit', perform: () => disconnectStream({ navigateBack: true, reason: 'menuActionExit' }) },
  } as const
  const selected = operationsByAction[id as keyof typeof operationsByAction]
  if (selected) {
    lastMenuAction.value = id
    const succeeded = await operations.run(
      selected.operation,
      selected.perform,
      undefined,
      selected.operation === 'exit' ? { completeOnUnmount: true } : undefined,
    )
    if (succeeded && !pageDisposed) {
      lastMenuAction.value = null
      closeActionSheet()
    }
  }
}

async function handleDiagnosticsMenuAction(id: string): Promise<void> {
  if (id === 'captureRuntimeTrace') {
    await operations.run('traceExport', async (current) => {
      const status = await rpc.runtimeTrace.getStatus()
      if (pageDisposed || !current())
        return
      if (status.diagnostics.capture?.state === 'active') {
        const captureId = status.diagnostics.capture.id
        diagnosticCapture.value = await rpc.runtimeTrace.stopCapture({ captureId })
        return exportStreamRuntimeTrace(() => !pageDisposed && current(), { captureId })
      }
      diagnosticCapture.value = await rpc.runtimeTrace.startCapture()
    })
    return
  }
  if (id === 'exportRuntimeTrace') {
    await operations.run('traceExport', current => exportStreamRuntimeTrace(() => !pageDisposed && current()))
    return
  }
  if (id === 'toggleExperience') {
    actions.toggleExperienceMetrics()
    inputUiTrace.result('operationCompleted')
    closeDiagnosticsMenu()
    return
  }
  if (id === 'toggleNativeDiagnostics') {
    actions.toggleNativeDiagnostics()
    inputUiTrace.result('operationCompleted')
    return
  }
  if (id === 'exportSuperResolutionComparison') {
    if (await runSuperResolutionExport())
      closeDiagnosticsMenu()
  }
}
</script>

<template>
  <!-- 父域保持可用，最上层弹层 Scope 负责焦点隔离及恢复。 -->
  <FocusScope
    :id="SPATIAL_NAV_SCOPE_IDS.streamPage"
    :restore-focus="true"
    :default-focus-id="defaultFocusId"
    @nav-back="releaseQuickActions"
    @keydown="quickActionsKeydown"
  >
    <section
      class="stream-page"
      :aria-label="t('streamPage.ariaLabel', { name: displayName })"
    >
      <div
        :id="SPATIAL_NAV_NODE_IDS.streamPage.focusSink"
        class="stream-page__focus-sink"
        data-nav-focus-sink="true"
        tabindex="-1"
        aria-hidden="true"
      />
      <div id="stream-page-video" class="stream-page__video" />
      <div
        class="stream-page__quick-actions"
        :class="{ 'stream-page__quick-actions--hidden': !shouldShowQuickActions }"
        role="group"
        :aria-label="t('streamPage.quickActions.navigate')"
        :aria-hidden="!shouldShowQuickActions"
      >
        <SpatialNavIconButton :id="SPATIAL_NAV_NODE_IDS.streamPage.screenshot" class="stream-page__chrome" :label="t(screenshotBusy ? 'streamPage.quickActions.saving' : 'streamPage.quickActions.screenshot')" :title="t('streamPage.quickActions.screenshot')" :round="true" :disabled="!shouldShowQuickActions || !isConnected || !execution.hasPresentedFrame.value || execution.closing.value" :busy="screenshotBusy" @click="saveScreenshot">
          <svg class="stream-page__capture-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 6h4l2-2h4l2 2h4v14H4Z" /><circle cx="12" cy="13" r="4" /></svg>
        </SpatialNavIconButton>
        <StreamXboxButton :id="SPATIAL_NAV_NODE_IDS.streamPage.xbox" :label="t('streamPage.quickActions.xbox')" :disabled="!shouldShowQuickActions || !ability.canPressNexus.value || execution.closing.value" @engage="engageQuickActions()" @short-press="pressXbox()" @long-press="pressXbox(true)" />
      </div>
      <p v-if="screenshotMessage" class="stream-page__capture-notice" :class="{ 'is-error': screenshotError }" :role="screenshotError ? 'alert' : 'status'">
        {{ screenshotMessage }}
      </p>
      <StreamExperiencePanel
        :visible="experienceMetricsVisible && (isConnected || experienceBinding.phase === 'mounted')"
        :mount="experienceBinding"
        :model="experienceMetricsViewModel"
        :render-state="renderState"
        :suppress-notice="Boolean(statusNotice)"
      />
      <StreamNativeDiagnosticsPanel
        :visible="nativeDiagnosticsVisible && isDiagnosticDetailsOpen"
        :mount="nativeDiagnosticsBinding"
        :model="nativeDiagnosticsViewModel"
        :group="diagnosticGroup ?? 'network'"
        @group-change="diagnosticGroup = $event"
        @close="closeDiagnosticDetails"
      />
      <StreamStatusNotice :text="statusNotice" :actionable="warningVisible" :action-label="t('streamPage.failure.inspect')" @inspect="openSheet('warning')" />
      <StreamMicrophoneStatus
        :mount="microphoneBinding"
        :microphone="microphone"
      />

      <!-- 快捷功能按钮 (The Shortcut) -->
      <div
        class="stream-page__chrome-container"
        :class="{ 'stream-page__chrome-container--hidden': !shouldShowChrome }"
      >
        <SpatialNavIconButton
          :id="SPATIAL_NAV_NODE_IDS.streamPage.menu"
          class="stream-page__chrome"
          :label="t('streamPage.actions.menu')"
          :icon-src="xboxLogoIcon"
          :round="true"
          :disabled="!shouldShowChrome"
          @click="openActionSheet"
        />
      </div>

      <div
        v-if="isConnected && canUseDiagnosticsMenu"
        class="stream-page__diagnostics-container"
        :class="{ 'stream-page__diagnostics-container--hidden': !shouldShowChrome }"
      >
        <SpatialNavIconButton
          :id="SPATIAL_NAV_NODE_IDS.streamPage.diagnostics"
          class="stream-page__chrome"
          :label="t('streamPage.diagnosticsMenu.iconButtonLabel')"
          :icon-src="streamDiagnosticsIcon"
          :round="true"
          :disabled="!shouldShowChrome"
          @click="openDiagnosticsMenu"
        />
      </div>

      <!-- 沉浸式加载层 -->
      <Transition name="overlay-fade">
        <div v-if="showBusyOverlay" class="stream-page__overlay stream-page__overlay--immersive stream-page__overlay--keep-chrome">
          <div class="stream-page__loading-stack">
            <BrandedLoading size="xl" :label="busyStatusText" />
            <p v-if="waitingForConnection" class="stream-page__loading-detail" role="status">
              {{ t('streamPage.waiting.elapsed', { seconds: waitingSeconds }) }}
            </p>
            <p v-if="hostRegistrationRetryingNotice" class="stream-page__loading-detail stream-page__loading-detail--notice">
              {{ hostRegistrationRetryingNotice }}
            </p>
            <div v-if="queueMetrics.length > 0" class="stream-page__queue-panel">
              <div
                v-for="metric in queueMetrics"
                :key="metric.id"
                class="stream-page__queue-row"
              >
                <span>{{ metric.label }}</span>
                <strong>{{ formatQueueSeconds(metric.seconds as number) }}</strong>
              </div>
            </div>
            <Focusable v-if="waitingForConnection" id="stream.cancel-connection" as="button" type="button" class="ui-action-button stream-page__cancel" :busy="operations.pending.exit" @click="cancelConnection">
              {{ t(queueMetrics.length ? 'streamPage.waiting.cancelQueue' : 'streamPage.waiting.cancelConnection') }}
            </Focusable>
          </div>
        </div>
      </Transition>

      <StreamActionSheet
        :open="isMenuSheetOpen"
        scope-id="stream.action-sheet"
        :title="displayName"
        :eyebrow="eyebrow"
        :items="streamMenuActions.map(item => ({ ...item, busy: item.busy || (item.id !== 'exit' && menuBusy) }))"
        :error="menuError"
        :hint="t(streamRoute.targetType.value === 'home' ? 'streamPage.actions.disconnectHint' : 'streamPage.actions.endCloudHint')"
        @close="closeActionSheet"
        @select="handleStreamMenuAction"
      />
      <StreamAlertSheet
        :open="isPowerOffConfirmOpen"
        scope-id="stream.power-off-confirm"
        :title="t('streamPage.actions.powerOffExit')"
        :body="t('streamPage.actions.powerOffConfirm')"
        :actions="[
          { id: 'stream.power-off.cancel', label: t('setting.editor.cancel'), primary: true, busy: operations.pending.powerOff },
          { id: 'stream.power-off.confirm', label: t('streamPage.actions.powerOffExit'), danger: true, busy: operations.pending.powerOff },
        ]"
        :busy="operations.pending.powerOff"
        @close="closePowerOffConfirmation"
        @select="$event === 'stream.power-off.confirm' ? confirmPowerOff() : closePowerOffConfirmation()"
      />
      <StreamActionSheet
        :open="isDiagnosticsMenuSheetOpen"
        scope-id="stream.diagnostics-menu-sheet"
        :title="t('streamPage.diagnosticsMenu.title')"
        :eyebrow="eyebrow"
        :items="diagnosticsMenuActions.map(item => ({ ...item, busy: item.busy || menuBusy }))"
        :error="menuError"
        @close="closeDiagnosticsMenu"
        @select="handleDiagnosticsMenuAction"
      />
      <SettingDisplayOptionsSheet
        :open="isDisplaySheetOpen"
        scope-id="stream.display-sheet"
        :title="t('setting.renderControls.title')"
        :hint="t('setting.renderControls.sessionHint')"
        :current-value="renderControls"
        configuration-scope="session"
        :value-source="renderControlsSource"
        :loading="operations.pending.display"
        :error="operations.errors.display"
        @close="closeDisplaySheet"
        @change="handleDisplayPreview"
        @submit="handleDisplaySubmit"
        @restore-defaults="handleRestoreRenderDefaults"
      />
      <StreamTextSheet :open="isTextSheetOpen" scope-id="stream.text-sheet" :loading="sendingText" :error="operations.errors.text" @close="closeTextSheet" @submit="handleSendText" />
      <StreamAudioSheet
        :open="isAudioSheetOpen"
        scope-id="stream.audio-sheet"
        :value="audioVolume"
        @close="closeAudioSheet"
        @change="handleAudioChange"
      />
      <StreamAlertSheet
        :open="showFailedSheet"
        scope-id="stream.failed-sheet"
        :title="pageFailure ? streamFailureTitle(pageFailure, t) : ''"
        :body="pageFailure ? streamFailureBody(pageFailure, t) : ''"
        :eyebrow="eyebrow"
        :help="pageFailure?.error.retryable ? t(streamRoute.targetType.value === 'cloud' ? 'streamPage.failure.cloudRetryHelp' : 'streamPage.failure.retryHelp') : ''"
        :feedback="failureFeedback"
        :details="failureDetails"
        :clipboard-text="failureClipboard"
        :reset-key="pageFailure?.occurredAt"
        :dismiss-on-backdrop="false"
        :busy="menuBusy || cleanupState === 'running'"
        :actions="failedSheetActions"
        @close="handleFailedSheetAction"
        @select="handleFailedSheetAction"
      />
      <StreamAlertSheet
        :open="showWarningSheet"
        scope-id="stream.warning-sheet"
        :title="t(warningPhase === 'firstFrame' ? 'streamPage.failure.waitingTitle' : 'streamPage.failure.stallTitle')"
        :body="t(warningPhase === 'firstFrame' ? 'streamPage.failure.waitingBody' : 'streamPage.failure.stallBody')"
        :feedback="operations.errors.exit"
        :busy="operations.pending.exit"
        :details="waitingSnapshot ? failureDiagnosticRows(waitingSnapshot, 'idle', t, appVersion) : []"
        :clipboard-text="waitingSnapshot ? buildFailureClipboard(waitingSnapshot, 'idle', t, appVersion) : ''"
        :actions="warningSheetActions"
        @close="handleWarningSheetAction('stream.alert.warning.wait')"
        @select="handleWarningSheetAction"
      />
      <StreamAlertSheet
        :open="isExportErrorSheetOpen && !pageHasError"
        scope-id="stream.export-sr-comparison-error-sheet"
        :title="t('streamPage.actions.exportSuperResolutionComparison')"
        :body="exportSrComparisonError"
        :feedback="operations.errors.export"
        :busy="exportingSrComparison"
        :actions="exportSrComparisonErrorActions"
        @close="dismissExportSrComparisonError"
        @select="handleExportErrorAction"
      />

      <svg id="stream-video-filters" class="stream-page__filters" aria-hidden="true">
        <defs>
          <filter id="stream-video-filter-usm">
            <feConvolveMatrix id="stream-video-filter-usm-matrix" order="3" />
          </filter>
        </defs>
      </svg>
    </section>
  </FocusScope>
</template>

<style scoped src="../components/stream/stream-menu-chrome.css"></style>

<style scoped>
.stream-page__quick-actions {
  position: absolute;
  top: max(24px, env(safe-area-inset-top));
  right: max(24px, env(safe-area-inset-right));
  z-index: var(--z-stream-chrome);
  display: flex;
  align-items: center;
  gap: var(--space-12);
  transition: opacity 0.3s ease, transform 0.3s ease, visibility 0.3s;
}
.stream-page__quick-actions--hidden {
  opacity: 0;
  visibility: hidden;
  pointer-events: none;
  transform: translateX(20px) scale(0.9);
}
.stream-page__quick-actions :deep(.stream-page__chrome) {
  background: color-mix(in srgb, var(--ui-surface-overlay) 12%, transparent);
  border-color: color-mix(in srgb, var(--ui-border-hover) 24%, transparent);
  box-shadow: none;
}
.stream-page__quick-actions :deep(.stream-page__chrome:hover:not(:disabled)),
.stream-page__quick-actions :deep(.stream-page__chrome[data-focused='true']) {
  background: color-mix(in srgb, var(--ui-surface-overlay) 24%, transparent);
  border-color: var(--ui-border-focus);
}
.stream-page__quick-actions :deep(.stream-page__chrome[data-focused='true']) {
  box-shadow: var(--shadow-xbox-focus);
}
.stream-page__quick-actions--hidden :deep(.stream-page__chrome) {
  pointer-events: none;
}
.stream-page__capture-icon { width:var(--ui-size-icon-lg); height:var(--ui-size-icon-lg); }
.stream-page__capture-notice { color:var(--color-text-primary); background:var(--ui-surface-overlay); border:1px solid var(--ui-border-hover); border-radius:var(--ui-radius-md); padding:var(--space-8) var(--space-12); font-size:var(--ui-text-body-sm); }
.stream-page__capture-notice { position:absolute; right:24px; top:132px; z-index:var(--z-stream-chrome); max-width:min(400px, calc(100vw - 48px)); }
.stream-page__capture-notice.is-error { color:var(--color-danger); }
.stream-page {
  position: relative;
  width: 100vw;
  height: 100vh;
  overflow: hidden;
  background: transparent;
}

.stream-page__focus-sink {
  position: absolute;
  width: 1px;
  height: 1px;
  padding: 0;
  margin: 0;
  overflow: hidden;
  clip: rect(0, 0, 0, 0);
  white-space: nowrap;
  border: 0;
  pointer-events: none;
  opacity: 0;
  z-index: 0;
}

.stream-page__video {
  position: absolute;
  inset: 0;
  z-index: 0;
}

/* 覆盖层 Overlays：默认与 ActionSheet 同级（盖住角标）；加载/连接中加 --keep-chrome 例外 */
.stream-page__overlay {
  position: absolute;
  inset: 0;
  z-index: var(--z-overlay);
  display: flex;
  align-items: center;
  justify-content: center;
}

.stream-page__overlay--keep-chrome {
  z-index: var(--z-stream-busy-overlay);
}

.stream-page__overlay--immersive {
  background: var(--ui-overlay-immersive-bg);
}

.stream-page__loading-stack {
  display: inline-flex;
  flex-direction: column;
  align-items: center;
  gap: 20px;
  max-height: calc(100dvh - 48px);
  max-width: calc(100vw - 48px);
  overflow-y: auto;
  padding: var(--ui-focus-safe-inset);
}

.stream-page__loading-stack > * { flex-shrink: 0; }
@media (max-height: 480px) {
  .stream-page__loading-stack { gap: 12px; }
  .stream-page__loading-stack :deep(.branded-loading__visual) { width: 80px; height: 80px; }
}

.stream-page__loading-detail {
  margin: 0;
  max-width: min(420px, calc(100vw - 48px));
  font-size: 14px;
  line-height: 1.6;
  text-align: center;
  color: var(--ui-page-text-soft);
}

.stream-page__loading-detail--notice {
  padding: 12px 16px;
  background: color-mix(in srgb, var(--brand-primary) 12%, transparent);
  border: 1px solid color-mix(in srgb, var(--brand-primary) 24%, transparent);
  border-radius: var(--ui-radius-lg);
  color: var(--ui-page-text);
}

.stream-page__queue-panel {
  width: min(320px, calc(100vw - 48px));
  padding: 14px 16px;
  background: var(--ui-surface-overlay);
  border: 1px solid var(--ui-border-subtle);
  border-radius: var(--ui-radius-panel);
  color: var(--ui-page-text-soft);
  box-shadow: var(--ui-shadow-low);
}

.stream-page__cancel:hover:not(:disabled) {
  background: var(--ui-material-hover);
}

.stream-page__cancel[data-focused='true'] {
  background: var(--ui-material-selected);
  color: var(--ui-focus-text);
  box-shadow: var(--shadow-xbox-focus);
}
.stream-page__queue-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  font-size: 13px;
  line-height: 1.5;
}

.stream-page__queue-row + .stream-page__queue-row {
  margin-top: 8px;
}

.stream-page__queue-row strong {
  color: var(--ui-page-text);
  font-family: var(--ui-font-family-mono, monospace);
}

.stream-page__filters {
  position: absolute;
  width: 0;
  height: 0;
  overflow: hidden;
  pointer-events: none;
}

/* 动画 */
.overlay-fade-enter-active,
.overlay-fade-leave-active {
  transition: opacity 0.4s ease;
}

.overlay-fade-enter-from,
.overlay-fade-leave-to {
  opacity: 0;
}
</style>
