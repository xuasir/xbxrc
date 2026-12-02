import { afterEach, describe, expect, it, vi } from 'vitest'
import { createRenderer, defineComponent, h, nextTick, ref, ssrContextKey } from 'vue'
import { createMemoryHistory, createRouter } from 'vue-router'
import App from './App.vue'
import { enableClientTemplate } from './navigation/core/__tests__/vue-focus'

const harness = vi.hoisted(() => ({ active: false, mounts: 0, authChanged: undefined as undefined | ((state: any) => void) }))
vi.mock('./app/theme', () => ({ setupTheme: vi.fn() }))
vi.mock('./app/ui-density', () => ({ setupUiDensity: () => () => {} }))
vi.mock('./app/ui-motion', () => ({ useUiMotionLifecycle: vi.fn() }))
vi.mock('./navigation/core', () => ({ useGamepadNavigation: vi.fn() }))
vi.mock('./services/rpc', () => ({ rpc: { config: { get: vi.fn(async () => ({})) }, auth: { getState: vi.fn(async () => ({ isAuthenticated: true })) }, data: { primeXcloudTitles: vi.fn(async () => {}) } } }))
vi.mock('./services/events', () => ({ events: { on: (name: string, cb: any) => {
  if (name === 'auth.stateChanged')
    harness.authChanged = cb
  return () => {}
} } }))
vi.mock('./components/layout/AppShellLayout.vue', async () => {
  const vue = await import('vue')
  return { default: vue.defineComponent({ setup: (_, { slots }) => {
    vue.onMounted(() => harness.mounts++)
    vue.onActivated(() => harness.active = true)
    vue.onDeactivated(() => harness.active = false)
    return () => vue.h('section', slots.default?.())
  } }) }
})
vi.mock('./components/common/UiMotionTransition.vue', async () => ({ default: (await import('vue')).defineComponent({ setup: (_, { slots }) => () => slots.default?.() }) }))
vi.mock('./components/navigation/FocusFlowLayer.vue', () => ({ default: { render: () => null } }))
vi.mock('./components/navigation/SpatialNavGlobalHotkeys.vue', () => ({ default: { render: () => null } }))

interface Node { tag: string, parent: Node | null, children: Node[], text: string, props: Record<string, unknown> }
const node = (tag: string): Node => ({ tag, parent: null, children: [], text: '', props: {} })
const renderer = createRenderer<Node, Node>({
  createElement: node,
  createText: () => node('#text'),
  createComment: () => node('#comment'),
  setText: (el, text) => el.text = text,
  setElementText: (el, text) => el.text = text,
  parentNode: el => el.parent,
  nextSibling: el => el.parent?.children[el.parent.children.indexOf(el) + 1] ?? null,
  patchProp: (el, key, _old, value) => el.props[key] = value,
  insert: (el, parent, anchor) => {
    if (el.parent)
      el.parent.children.splice(el.parent.children.indexOf(el), 1)
    const i = anchor ? parent.children.indexOf(anchor) : -1
    parent.children.splice(i < 0 ? parent.children.length : i, 0, el)
    el.parent = parent
  },
  remove: (el) => {
    if (el.parent)
      el.parent.children.splice(el.parent.children.indexOf(el), 1)
    el.parent = null
  },
})
let app: ReturnType<typeof renderer.createApp> | undefined
afterEach(() => {
  app?.unmount()
  vi.unstubAllGlobals()
  harness.mounts = 0
})

describe('串流往返壳层缓存', () => {
  it('保存来源页实例和筛选，串流期间暂停壳层，账户退出后清除旧缓存', async () => {
    vi.stubGlobal('window', { addEventListener: vi.fn(), removeEventListener: vi.fn() })
    let pageMounts = 0
    let filter = ref('')
    const Page = defineComponent({ setup: () => {
      pageMounts++
      filter = ref('original')
      return () => h('main', filter.value)
    } })
    const router = createRouter({ history: createMemoryHistory(), routes: [
      { path: '/xcloud', name: 'xcloud', meta: { layout: 'shell' }, component: Page },
      { path: '/xcloud/stream/id', name: 'xcloud-stream', component: { render: () => h('div') } },
    ] })
    await router.push('/xcloud')
    enableClientTemplate(App, new URL('./App.vue', import.meta.url))
    app = renderer.createApp(App).use(router)
    app.provide(ssrContextKey, { modules: new Set() })
    app.mount(node('root'))
    await nextTick()
    filter.value = 'saved search'
    await router.push('/xcloud/stream/id')
    await nextTick()
    expect(harness.active).toBe(false)
    await router.push('/xcloud')
    await nextTick()
    expect(harness.active).toBe(true)
    expect(pageMounts).toBe(1)
    expect(filter.value).toBe('saved search')
    harness.authChanged?.({ isAuthenticated: false, isAuthenticating: false })
    await nextTick()
    expect(harness.mounts).toBe(2)
    expect(pageMounts).toBe(2)
    expect(filter.value).toBe('original')
  })
})
