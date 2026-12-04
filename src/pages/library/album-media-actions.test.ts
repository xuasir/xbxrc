import type { LibraryMedia } from '@/shared/rpc/library'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { h, nextTick } from 'vue'
import { enableClientTemplate, vueFocusFixture } from '@/navigation/core/__tests__/vue-focus'
import { Focusable, FocusScope } from '@/navigation/core/vue'
import AlbumPanel from './AlbumPanel.vue'

const api = vi.hoisted(() => ({ getLocalMedia: vi.fn(), downloadMedia: vi.fn(), exportLocalMedia: vi.fn(), shareMedia: vi.fn() }))
vi.mock('@/services/rpc', () => ({ rpc: { data: api } }))
vi.mock('@tauri-apps/api/core', () => ({ convertFileSrc: (path: string) => `asset://${path}` }))
vi.mock('vue-router', () => ({ useRoute: () => ({ fullPath: '/my/album' }), useRouter: () => ({ push: vi.fn() }) }))
vi.mock('@/navigation/core/haptics', () => ({ playNavSound: vi.fn(), triggerNavHaptic: vi.fn() }))
vi.mock('./use-library-query', async () => {
  const { ref } = await import('vue')
  return { libraryAccountId: ref('account'), libraryEpoch: ref(0), useLibraryPage: (key: () => string) => ({
    state: ref({ value: { items: key().endsWith('screenshot') ? [{ id: 'remote', kind: 'screenshot', titleName: 'Remote', url: 'https://test/image.png', capturedAt: '2026-12-04T00:00:00Z' }] : [], continuation: null }, loading: false, error: '' }),
    refresh: vi.fn(),
    more: vi.fn(),
  }) }
})
vi.mock('@/components/settings/SettingModalShell.vue', async () => {
  const { defineComponent, h } = await import('vue')
  const { FocusScope, Focusable } = await import('@/navigation/core/vue')
  return { default: defineComponent({ props: ['open'], emits: ['close'], setup: (props, { slots, emit }) => () => props.open ? h(FocusScope, { id: 'album.preview' }, () => [h(Focusable, { id: 'album.preview.close', as: 'button', onClick: () => emit('close') }, () => 'Close'), slots.default?.(), slots.footer?.()]) : null }) }
})
vi.mock('./LibraryRefresh.vue', () => ({ default: { render: () => null } }))
vi.mock('./LibrarySelectControl.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/common/RemoteImage.vue', () => ({ default: { render: () => null } }))
vi.mock('@/components/common/ExportDiagnosticsButton.vue', () => ({ default: { render: () => null } }))
vi.mock('./AlbumVideoPlayer.vue', () => ({ default: { render: () => null } }))
enableClientTemplate(Focusable, new URL('../../navigation/core/vue/Focusable.vue', import.meta.url))
enableClientTemplate(FocusScope, new URL('../../navigation/core/vue/FocusScope.vue', import.meta.url))
enableClientTemplate(AlbumPanel, new URL('./AlbumPanel.vue', import.meta.url))
const fixtures: ReturnType<typeof vueFocusFixture>[] = []
afterEach(() => {
  for (const f of fixtures.splice(0)) f.dispose()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})
async function settle() {
  for (let i = 0; i < 5; i++) await nextTick()
}
describe('album download, export, and file sharing', () => {
  it('routes remote and local previews to their independent media actions', async () => {
    const local: LibraryMedia & { filePath: string } = { id: 'capture-local', kind: 'screenshot', titleName: 'Local', capturedAt: '2026-12-04T01:00:00Z', url: null, thumbnailUrl: null, durationSeconds: null, expiresAt: null, xboxTitleId: null, filePath: '/pictures/shot.png' }
    api.getLocalMedia.mockResolvedValue([local])
    api.downloadMedia.mockResolvedValue(local)
    api.exportLocalMedia.mockResolvedValue({ saved: true, canceled: false })
    api.shareMedia.mockResolvedValue({ opened: true })
    const f = vueFocusFixture()
    fixtures.push(f)
    f.render(h(FocusScope, { id: 'app.shell' }, () => h(AlbumPanel)))
    await settle()
    f.fire(f.find('album.screenshot.remote'), 'click')
    await settle()
    f.fire(f.find('album.preview.save'), 'click')
    await settle()
    expect(api.downloadMedia).toHaveBeenCalledWith({ id: 'remote', kind: 'screenshot', continuation: undefined })
    f.fire(f.find('album.preview.share'), 'click')
    await settle()
    expect(api.shareMedia).toHaveBeenLastCalledWith({ id: 'remote', kind: 'screenshot', local: false, continuation: undefined })
    // 模拟从当前预览返回，随后打开本地截图。
    f.fire(f.find('album.preview.close'), 'click')
    await settle()
    f.fire(f.find('album.screenshot.capture-local'), 'click')
    await settle()
    f.fire(f.find('album.preview.save'), 'click')
    await settle()
    expect(api.exportLocalMedia).toHaveBeenCalledWith({ id: 'capture-local' })
    f.fire(f.find('album.preview.share'), 'click')
    await settle()
    expect(api.shareMedia).toHaveBeenLastCalledWith({ id: 'capture-local', kind: 'screenshot', local: true, continuation: undefined })
  })
})
