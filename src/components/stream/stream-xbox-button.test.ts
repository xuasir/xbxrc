import { afterEach, describe, expect, it, vi } from 'vitest'
import { h, nextTick } from 'vue'
import { enableClientTemplate, vueFocusFixture } from '@/navigation/core/__tests__/vue-focus'
import { inputDispatcher, NavigationIntent } from '@/navigation/core/input'
import { Focusable, FocusScope } from '@/navigation/core/vue'
import StreamXboxButton from './StreamXboxButton.vue'

const listeners = vi.hoisted(() => new Set<(snapshot: { owner: string, exclusiveCapture: boolean, uiState: { buttons: { south: number } } }) => void>())
vi.mock('@shared/gamepad/runtime', () => ({ inputController: { subscribe: (listener: any) => {
  listeners.add(listener)
  return () => listeners.delete(listener)
} } }))
vi.mock('@/navigation/core/haptics', () => ({ playNavSound: vi.fn(), triggerNavHaptic: vi.fn() }))
enableClientTemplate(Focusable, new URL('../../navigation/core/vue/Focusable.vue', import.meta.url))
enableClientTemplate(FocusScope, new URL('../../navigation/core/vue/FocusScope.vue', import.meta.url))
enableClientTemplate(StreamXboxButton, new URL('./StreamXboxButton.vue', import.meta.url))
const fixtures: ReturnType<typeof vueFocusFixture>[] = []
afterEach(() => {
  for (const f of fixtures.splice(0)) f.dispose()
  vi.useRealTimers()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})
async function fixture() {
  vi.useFakeTimers()
  const f = vueFocusFixture()
  fixtures.push(f)
  const short = vi.fn()
  const long = vi.fn()
  f.render(h(FocusScope, { id: 'stream.page' }, () => h(StreamXboxButton, { id: 'xbox', label: 'Xbox', onShortPress: short, onLongPress: long })))
  for (let i = 0; i < 4; i++) await nextTick()
  const button = f.find('xbox')
  Object.assign(button, { setPointerCapture: vi.fn() })
  const releaseA = () => listeners.forEach(listener => listener({ owner: 'ui', exclusiveCapture: false, uiState: { buttons: { south: 0 } } }))
  return { ...f, button, short, long, releaseA }
}
describe('xbox button activation through touch and spatial navigation', () => {
  it('fires one touch short press and suppresses the following native click', async () => {
    const f = await fixture()
    f.fire(f.button, 'pointerdown', { pointerId: 1, button: 0, pointerType: 'touch' })
    f.fire(f.button, 'pointerup', { pointerId: 1 })
    const click = f.fire(f.button, 'click-capture', { pointerType: 'touch' })
    expect(click.defaultPrevented).toBe(true)
    expect(f.short).toHaveBeenCalledTimes(1)
    expect(f.long).toHaveBeenCalledTimes(0)
  })
  it('distinguishes hand controller A press and hold through the same focusable', async () => {
    const f = await fixture()
    f.focus(f.button)
    inputDispatcher.dispatch(NavigationIntent.Action)
    f.releaseA()
    expect(f.short).toHaveBeenCalledTimes(1)
    inputDispatcher.dispatch(NavigationIntent.Action)
    vi.advanceTimersByTime(600)
    f.releaseA()
    expect(f.long).toHaveBeenCalledTimes(1)
    expect(f.short).toHaveBeenCalledTimes(1)
  })
})
