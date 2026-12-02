import type { PlayPreferences, PlayPreferencesPatch } from '@/shared/rpc/play'
import { describe, expect, it, vi } from 'vitest'
import { PlayPreferencesStore, startupPath } from './play-preferences'

vi.mock('@/shared/dev-log', () => ({ devWarn: vi.fn() }))
const empty = (): PlayPreferences => ({ lastPage: 'xhome', recentHome: null, recentCloud: null })
function deferred<T>() {
  let resolve!: (value: T) => void
  const promise = new Promise<T>(yes => resolve = yes)
  return { promise, resolve }
}
describe('账户游玩偏好', () => {
  it('旧读取与旧保存完成后，继续保留新账户状态', async () => {
    const oldRead = deferred<[string, PlayPreferences]>()
    const oldSave = deferred<PlayPreferences>()
    const api = { get: vi.fn().mockReturnValueOnce(oldRead.promise).mockResolvedValue(['b', empty()]), update: vi.fn().mockReturnValueOnce(oldSave.promise) }
    const store = new PlayPreferencesStore(api)
    const read = store.load()
    store.clear()
    await store.load()
    oldRead.resolve(['a', { ...empty(), lastPage: 'my' }])
    expect(await read).toBe('')
    expect(store.scopeKey.value).toBe('b')
    const save = store.update({ lastPage: 'my' })
    await Promise.resolve()
    await Promise.resolve()
    store.clear()
    api.get.mockResolvedValue(['c', empty()])
    await store.load()
    oldSave.resolve({ ...empty(), lastPage: 'my' })
    await save
    expect(store.scopeKey.value).toBe('c')
    expect(store.value.value.lastPage).toBe('xhome')
    await store.record({ targetType: 'home', targetId: 'old', name: 'Old' }, 'b')
    expect(api.update).toHaveBeenCalledTimes(1)
  })

  it('页面记忆和最近目标串行合并，保存失败后可继续保存', async () => {
    let value = empty()
    const api = {
      get: vi.fn(async (): Promise<[string, PlayPreferences]> => ['account', value]),
      update: vi.fn(async (_scope: string, patch: PlayPreferencesPatch) => {
        value = { ...value, ...(patch.lastPage ? { lastPage: patch.lastPage } : {}), ...(patch.recent ? { recentHome: { ...patch.recent, playedAt: 10 } } : {}) }
        return value
      }),
    }
    const store = new PlayPreferencesStore(api)
    await store.load()
    await Promise.all([store.update({ lastPage: 'my' }), store.record({ targetType: 'home', targetId: 'console', name: 'Xbox' }, 'account')])
    expect(store.value.value).toMatchObject({ lastPage: 'my', recentHome: { targetId: 'console' } })
    api.update.mockRejectedValueOnce(new Error('disk'))
    await store.update({ lastPage: 'setting' })
    await store.update({ lastPage: 'xcloud' })
    expect(store.value.value).toMatchObject({ lastPage: 'xcloud', recentHome: { targetId: 'console' } })
  })

  it('启动页面只采用一级页面枚举，缺失或非法值回退主机', () => {
    expect(startupPath('xcloud')).toBe('/xcloud')
    expect(startupPath('last', 'my')).toBe('/my/account')
    expect(startupPath('last', '/xhome/stream/id')).toBe('/xhome')
    expect(startupPath(undefined)).toBe('/xhome')
  })
})
