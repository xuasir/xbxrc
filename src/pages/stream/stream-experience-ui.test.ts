import { afterEach, describe, expect, it, vi } from 'vitest'
import { h, nextTick, ref } from 'vue'
import BrandedLoading from '@/components/common/BrandedLoading.vue'
import SpatialNavIconButton from '@/components/navigation/SpatialNavIconButton.vue'
import StreamActionSheet from '@/components/stream/StreamActionSheet.vue'
import StreamAlertSheet from '@/components/stream/StreamAlertSheet.vue'
import { enableClientTemplate, vueFocusFixture } from '@/navigation/core/__tests__/vue-focus'
import { Focusable, FocusScope } from '@/navigation/core/vue'
import { SPATIAL_NAV_NODE_IDS } from '@/navigation/spatial-nav.constants'
import { normalizeRenderControls } from '@/shared/config/render-controls'
import Stream from '../Stream.vue'

const harness = vi.hoisted(() => ({ vm: {} as any, disconnect: vi.fn(async () => {}), powerOff: vi.fn(async () => {}) }))
vi.mock('@/streaming/useStreamExecution', () => ({ useStreamExecution: () => harness.vm }))
vi.mock('vue-router', () => ({ useRoute: () => ({ name: 'xhome-stream', fullPath: '/xhome/stream/id' }), useRouter: () => ({}) }))
vi.mock('@/services/rpc', () => ({ rpc: { app: { getVersion: vi.fn(async () => 'test') } } }))
vi.mock('@/pages/stream/stream-input-route-controller', () => ({ streamInputRouteController: { captureUiInput: vi.fn(), releaseUiInput: vi.fn(async () => {}), replaceUiCapture: vi.fn(), resetOnLeaveStream: vi.fn(async () => {}) } }))
vi.mock('@/components/stream/StreamExperiencePanel.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/stream/StreamBrowserDiagnosticsPanel.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/stream/StreamMicrophoneStatus.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/stream/StreamStatusNotice.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/settings/SettingDisplayOptionsSheet.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/stream/StreamTextSheet.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/stream/StreamAudioSheet.vue', () => ({ default: { render: () => null } }))

let fixture: ReturnType<typeof vueFocusFixture> | undefined
async function settle() {
  for (let i = 0; i < 8; i++) await nextTick()
}
function mount(playing = false) {
  harness.disconnect.mockClear()
  harness.powerOff.mockClear()
  const connected = ref(playing)
  const presented = ref(playing)
  const controls = normalizeRenderControls({})
  harness.vm = {
    route: { targetType: ref('home'), displayName: ref('Xbox'), eyebrow: ref('home'), exitRoute: ref('/xhome') },
    ability: Object.fromEntries(['canPowerOffConsole', 'canPressNexus', 'canLongPressNexus', 'canOpenDisplaySettings', 'canOpenAudioSettings', 'canToggleMicrophone', 'canSendText', 'canToggleExperienceMetrics', 'canToggleBrowserDiagnostics', 'canExportSuperResolutionComparison'].map(key => [key, ref(key === 'canPowerOffConsole')])),
    execution: {
      isConnected: connected,
      hasPresentedFrame: presented,
      isLoading: ref(!playing),
      statusText: ref('preparing'),
      closing: ref(false),
      failure: ref(null),
      hasError: ref(false),
      cleanupState: ref('idle'),
      warningPhase: ref('firstFrame'),
      errorKind: ref('none'),
      startupBoundedRetry: ref(null),
      warningVisible: ref(false),
      renderControls: ref(controls),
      renderControlsSource: ref('defaults'),
      renderState: ref({ engine: 'passthrough' }),
      runtimeMode: ref('webrtc-direct'),
      experienceMetricsVisible: ref(false),
      browserDiagnosticsVisible: ref(false),
      experienceMetricsViewModel: ref(null),
      browserDiagnosticsViewModel: ref(null),
      enhancementBindings: ref([]),
      sessionHealth: ref(null),
      sessionId: ref('session'),
      sessionUiPhase: ref('subscribing'),
      lifecyclePhase: ref('starting'),
      diagnostics: ref({}),
      performanceSnapshot: ref(null),
      audioVolume: ref(1),
      microphone: ref({ desiredEnabled: false }),
      microphoneOpen: ref(false),
    },
    actions: { disconnectStream: harness.disconnect, powerOffAndDisconnect: harness.powerOff, dismissWarning: vi.fn(), toggleBrowserDiagnostics: vi.fn() },
  }
  fixture = vueFocusFixture()
  Object.assign(document.body, { classList: { add: vi.fn(), remove: vi.fn() } })
  Object.assign(window, { setTimeout, clearTimeout })
  for (const [component, path] of [
    [Stream, '../Stream.vue'],
    [StreamActionSheet, '../../components/stream/StreamActionSheet.vue'],
    [StreamAlertSheet, '../../components/stream/StreamAlertSheet.vue'],
    [BrandedLoading, '../../components/common/BrandedLoading.vue'],
    [SpatialNavIconButton, '../../components/navigation/SpatialNavIconButton.vue'],
    [Focusable, '../../navigation/core/vue/Focusable.vue'],
    [FocusScope, '../../navigation/core/vue/FocusScope.vue'],
  ] as const) {
    enableClientTemplate(component, new URL(path, import.meta.url))
  }
  fixture.render(h(Stream))
  return { fixture, connected, presented, loading: harness.vm.execution.isLoading }
}
afterEach(() => {
  fixture?.dispose()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('串流等待与退出操作', () => {
  it('连接已建立仍保留取消入口，有效首帧到达后收起等待', async () => {
    const { fixture, connected, presented, loading } = mount()
    await settle()
    connected.value = true
    loading.value = false
    await settle()
    fixture.fireClick(fixture.find('stream.cancel-connection'), 'mouse')
    await settle()
    expect(harness.disconnect).toHaveBeenCalledWith({ navigateBack: true, reason: 'cancelConnection' })
    presented.value = true
    await settle()
    expect(document.getElementById('stream.cancel-connection')).toBeNull()
  })

  it('关机先确认，取消保留游玩，确认后执行一次关机', async () => {
    const { fixture } = mount(true)
    await settle()
    fixture.fireClick(fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.menu), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('powerOffExit'), 'mouse')
    await settle()
    expect(harness.powerOff).not.toHaveBeenCalled()
    fixture.fireClick(fixture.find('stream.power-off.cancel'), 'mouse')
    await settle()
    expect(harness.powerOff).not.toHaveBeenCalled()
    fixture.fireClick(fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.menu), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('powerOffExit'), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('stream.power-off.confirm'), 'mouse')
    await settle()
    expect(harness.powerOff).toHaveBeenCalledTimes(1)
  })
})
