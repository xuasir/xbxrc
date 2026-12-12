import { InputController } from '@shared/gamepad/input-controller'
import { inputController } from '@shared/gamepad/runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { h, nextTick, ref } from 'vue'
import BrandedLoading from '@/components/common/BrandedLoading.vue'
import SpatialNavIconButton from '@/components/navigation/SpatialNavIconButton.vue'
import StreamActionSheet from '@/components/stream/StreamActionSheet.vue'
import StreamAlertSheet from '@/components/stream/StreamAlertSheet.vue'
import StreamXboxButton from '@/components/stream/StreamXboxButton.vue'
import { enableClientTemplate, vueFocusFixture } from '@/navigation/core/__tests__/vue-focus'
import { inputDispatcher, NavigationIntent } from '@/navigation/core/input'
import { Focusable, FocusScope } from '@/navigation/core/vue'
import { SPATIAL_NAV_NODE_IDS } from '@/navigation/spatial-nav.constants'
import { normalizeRenderControls } from '@/shared/config/render-controls'
import { parseGamepadPreferences } from '@/shared/gamepad/preferences'
import { neutralState } from '@/shared/gamepad/state'
import Stream from '../Stream.vue'

const harness = vi.hoisted(() => ({ vm: {} as any, disconnect: vi.fn(async () => {}), powerOff: vi.fn(async () => {}), shortPress: vi.fn(), longPress: vi.fn(), capture: vi.fn(), saveScreenshot: vi.fn(async (_request: unknown) => {}) }))
vi.mock('@/streaming/useStreamExecution', () => ({ useStreamExecution: () => harness.vm }))
vi.mock('vue-router', () => ({ useRoute: () => ({ name: 'xhome-stream', fullPath: '/xhome/stream/id', query: {} }), useRouter: () => ({}) }))
vi.mock('@/services/rpc', () => ({ rpc: { app: { getVersion: vi.fn(async () => 'test') }, data: { saveStreamScreenshot: harness.saveScreenshot } } }))
vi.mock('@shared/gamepad/runtime', () => ({ inputController: new InputController() }))
vi.mock('@/navigation/core/haptics', () => ({ playNavSound: vi.fn(), triggerNavHaptic: vi.fn() }))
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
  harness.shortPress.mockClear()
  harness.longPress.mockClear()
  harness.capture.mockReset()
  harness.saveScreenshot.mockClear()
  inputController.configure(parseGamepadPreferences({ gamepad_control_source: 'keyboard' }))
  inputController.setStreamReady(playing)
  const connected = ref(playing)
  const presented = ref(playing)
  const controls = normalizeRenderControls({})
  harness.vm = {
    route: { targetType: ref('home'), displayName: ref('Xbox'), eyebrow: ref('home'), exitRoute: ref('/xhome') },
    ability: Object.fromEntries(['canPowerOffConsole', 'canPressNexus', 'canLongPressNexus', 'canOpenDisplaySettings', 'canOpenAudioSettings', 'canToggleMicrophone', 'canSendText', 'canToggleExperienceMetrics', 'canToggleBrowserDiagnostics', 'canExportSuperResolutionComparison'].map(key => [key, ref(key === 'canPowerOffConsole' || (playing && ['canPressNexus', 'canLongPressNexus'].includes(key)))])),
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
      currentTitleId: ref(null),
      pendingSystemUiTransaction: ref(null),
      sessionUiPhase: ref('subscribing'),
      lifecyclePhase: ref('starting'),
      diagnostics: ref({}),
      performanceSnapshot: ref(null),
      audioVolume: ref(1),
      microphone: ref({ desiredEnabled: false }),
      microphoneOpen: ref(false),
    },
    actions: { disconnectStream: harness.disconnect, powerOffAndDisconnect: harness.powerOff, pressNexus: harness.shortPress, longPressNexus: harness.longPress, captureStreamRenderedFrame: harness.capture, saveNativeStreamScreenshot: vi.fn(async () => false), dismissWarning: vi.fn(), toggleBrowserDiagnostics: vi.fn() },
  }
  fixture = vueFocusFixture()
  Object.assign(document.body, { classList: { add: vi.fn(), remove: vi.fn() } })
  Object.assign(window, { setTimeout, clearTimeout })
  for (const [component, path] of [
    [Stream, '../Stream.vue'],
    [StreamActionSheet, '../../components/stream/StreamActionSheet.vue'],
    [StreamAlertSheet, '../../components/stream/StreamAlertSheet.vue'],
    [StreamXboxButton, '../../components/stream/StreamXboxButton.vue'],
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
afterEach(async () => {
  fixture?.dispose()
  await inputController.stop()
  vi.useRealTimers()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('串流右上快捷按钮自动隐藏', () => {
  it.each(['mousemove', 'touchstart', 'keydown'])('闲置2秒后共同隐藏，%s 唤回并重新计时', async (eventName) => {
    vi.useFakeTimers()
    const { fixture } = mount(true)
    await settle()
    const xbox = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.xbox)
    const screenshot = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.screenshot)
    const group = xbox.parentElement!
    expect(group.querySelectorAll('button').map(button => button.id)).toEqual([screenshot.id, xbox.id])
    expect([screenshot.disabled, xbox.disabled]).toEqual([false, false])

    await vi.advanceTimersByTimeAsync(2000)
    await settle()
    expect(group.getAttribute('aria-hidden')).toBe('true')
    expect([screenshot.disabled, xbox.disabled]).toEqual([true, true])
    expect(group.querySelectorAll('[data-focusable="true"]')).toHaveLength(0)
    fixture.fireClick(xbox, 'mouse')
    fixture.fireClick(screenshot, 'touch')
    expect(harness.shortPress).toHaveBeenCalledTimes(0)
    expect(harness.capture).toHaveBeenCalledTimes(0)

    window.dispatchEvent(new Event(eventName))
    await settle()
    expect(group.getAttribute('aria-hidden')).toBeNull()
    expect([screenshot.disabled, xbox.disabled]).toEqual([false, false])
    await vi.advanceTimersByTimeAsync(1000)
    window.dispatchEvent(new Event(eventName))
    await vi.advanceTimersByTimeAsync(1999)
    expect([screenshot.disabled, xbox.disabled]).toEqual([false, false])
    await vi.advanceTimersByTimeAsync(1)
    await settle()
    expect([screenshot.disabled, xbox.disabled]).toEqual([true, true])
  })

  it('手柄快捷导航期间保持可见，退出后归还输入并延迟隐藏', async () => {
    vi.useFakeTimers()
    const { fixture } = mount(true)
    await settle()
    fixture.fireClick(fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.menu), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('quickActions'), 'mouse')
    await settle()
    const xbox = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.xbox)
    const screenshot = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.screenshot)
    await vi.advanceTimersByTimeAsync(3000)
    await settle()
    expect([screenshot.disabled, xbox.disabled]).toEqual([false, false])
    expect(fixture.active()?.id).toBe(xbox.id)
    expect(inputController.getSnapshot().owner).toBe('ui')

    fixture.fire(xbox, 'keydown', { key: 'Escape' })
    await settle()
    expect(inputController.getSnapshot().owner).toBe('stream')
    expect(fixture.active()?.id).toBe(SPATIAL_NAV_NODE_IDS.streamPage.focusSink)
    await vi.advanceTimersByTimeAsync(1999)
    expect([screenshot.disabled, xbox.disabled]).toEqual([false, false])
    await vi.advanceTimersByTimeAsync(1)
    await settle()
    expect([screenshot.disabled, xbox.disabled]).toEqual([true, true])
  })
})

describe('串流快捷操作完成后的输入交接', () => {
  function expectGameplayFocus(f: ReturnType<typeof vueFocusFixture>) {
    expect(inputController.getSnapshot()).toMatchObject({ owner: 'stream', uiCapturing: false })
    expect(f.active()?.id).toBe(SPATIAL_NAV_NODE_IDS.streamPage.focusSink)
  }

  it.each([false, true])('触屏 Xbox 长按=%s，输出后消费补发 click 并保持游玩焦点', async (long) => {
    vi.useFakeTimers()
    const { fixture } = mount(true)
    await settle()
    const xbox = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.xbox)
    Object.assign(xbox, { setPointerCapture: vi.fn() })
    fixture.fire(xbox, 'pointerdown', { pointerId: 1, button: 0, pointerType: 'touch' })
    expect(inputController.getSnapshot().owner).toBe('ui')
    if (long) {
      vi.advanceTimersByTime(600)
      expect(inputController.getSnapshot().owner).toBe('stream')
    }
    fixture.fire(xbox, 'pointerup', { pointerId: 1 })
    // 受控 DOM 分别派发捕获与冒泡，复现浏览器在 pointerup 后补发 click 的顺序。
    const click = fixture.fire(xbox, 'click-capture', { pointerType: 'touch' })
    if (!click.defaultPrevented)
      fixture.fireClick(xbox, 'touch')
    await settle()
    expect(click.defaultPrevented).toBe(true)
    expect(harness.shortPress).toHaveBeenCalledTimes(long ? 0 : 1)
    expect(harness.longPress).toHaveBeenCalledTimes(long ? 1 : 0)
    expectGameplayFocus(fixture)
    expect(document.getElementById('stream.action.resume')).toBeNull()
  })

  it.each([false, true])('手柄导航 Xbox 长按=%s，动作执行即归还输入并隔离持键', async (long) => {
    vi.useFakeTimers()
    const { fixture } = mount(true)
    await settle()
    fixture.fireClick(fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.menu), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('quickActions'), 'mouse')
    await settle()
    expect(fixture.active()?.id).toBe(SPATIAL_NAV_NODE_IDS.streamPage.xbox)
    expect(inputController.getSnapshot().owner).toBe('ui')
    const held = neutralState()
    held.buttons.south = 1
    inputController.setKeyboardState(held)
    inputDispatcher.dispatch(NavigationIntent.Action)
    if (long) {
      vi.advanceTimersByTime(600)
      expect(inputController.getSnapshot().owner).toBe('stream')
      expect(inputController.getSnapshot().gameState.buttons.south).toBe(0)
    }
    inputController.setKeyboardState(neutralState())
    await settle()
    expect(harness.shortPress).toHaveBeenCalledTimes(long ? 0 : 1)
    expect(harness.longPress).toHaveBeenCalledTimes(long ? 1 : 0)
    expectGameplayFocus(fixture)
    inputController.setKeyboardState(held)
    expect(inputController.getSnapshot().gameState.buttons.south).toBe(1)
  })

  it('截图启动即归还输入，异步抓帧保存期间持续游玩', async () => {
    const { fixture } = mount(true)
    await settle()
    let resolveCapture!: (frame: HTMLCanvasElement) => void
    harness.capture.mockImplementation(() => new Promise<HTMLCanvasElement>((resolve) => {
      resolveCapture = resolve
    }))
    vi.stubGlobal('FileReader', class {
      result = 'data:image/png;base64,c2NyZWVuc2hvdA=='
      onload?: () => void
      readAsDataURL() { this.onload?.() }
    })
    fixture.fireClick(fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.menu), 'mouse')
    await settle()
    fixture.fireClick(fixture.find('quickActions'), 'mouse')
    await settle()
    const screenshot = fixture.find(SPATIAL_NAV_NODE_IDS.streamPage.screenshot)
    fixture.fireClick(screenshot, 'touch')
    expect(inputController.getSnapshot().owner).toBe('stream')
    await settle()
    expectGameplayFocus(fixture)
    expect(harness.capture).toHaveBeenCalledTimes(1)
    expect(harness.saveScreenshot).toHaveBeenCalledTimes(0)
    resolveCapture({ width: 1920, height: 1080, toBlob: (callback: BlobCallback) => callback(new Blob(['screenshot'], { type: 'image/png' })) } as HTMLCanvasElement)
    await settle()
    expect(harness.saveScreenshot).toHaveBeenCalledWith({ pngBase64: 'c2NyZWVuc2hvdA==', titleName: 'Xbox', xboxTitleId: undefined })
    expectGameplayFocus(fixture)
  })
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
