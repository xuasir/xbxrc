import type { PlayPage, PlayPreferences, PlayPreferencesPatch, PlayTarget } from '@/shared/rpc/play'
import { ref } from 'vue'
import { events } from '@/services/events'
import { rpc } from '@/services/rpc'
import { devWarn } from '@/shared/dev-log'
import { withOperationTimeout } from '@/streaming/execution/async-operation'

const empty = (): PlayPreferences => ({ lastPage: 'xhome', recentHome: null, recentCloud: null })

export class PlayPreferencesStore {
  readonly value = ref<PlayPreferences>(empty())
  readonly scopeKey = ref('')
  private epoch = 0
  private pending: Promise<string> | undefined
  private queue: Promise<unknown> = Promise.resolve()

  constructor(private readonly api: {
    get: () => Promise<[string, PlayPreferences]>
    update: (scopeKey: string, patch: PlayPreferencesPatch) => Promise<PlayPreferences>
  }) {}

  clear(): void {
    this.epoch++
    this.scopeKey.value = ''
    this.value.value = empty()
    this.pending = undefined
  }

  load(): Promise<string> {
    if (this.scopeKey.value)
      return Promise.resolve(this.scopeKey.value)
    if (this.pending)
      return this.pending
    const epoch = this.epoch
    const operation = withOperationTimeout(Promise.resolve().then(() => this.api.get()), 3_000, 'playPreferencesTimeout').then(([scope, value]) => {
      if (epoch !== this.epoch)
        return ''
      this.scopeKey.value = scope
      this.value.value = value
      return scope
    }).catch((error: unknown) => {
      devWarn('[play] load preferences failed:', error)
      return ''
    }).finally(() => {
      if (this.pending === operation)
        this.pending = undefined
    })
    this.pending = operation
    return operation
  }

  async update(patch: PlayPreferencesPatch, expectedScope?: string): Promise<void> {
    const epoch = this.epoch
    const loadedScope = await this.load()
    const scope = expectedScope ?? loadedScope
    if (!scope || epoch !== this.epoch || scope !== this.scopeKey.value)
      return
    // 服务端按字段合并；页面记忆与首帧记录共享串行保存，保持最近事实。
    const operation = this.queue.then(async () => {
      if (epoch !== this.epoch || scope !== this.scopeKey.value)
        return
      const value = await withOperationTimeout(this.api.update(scope, patch), 3_000, 'playPreferencesSaveTimeout')
      if (epoch === this.epoch && scope === this.scopeKey.value)
        this.value.value = value
    }).catch((error: unknown) => devWarn('[play] save preferences failed:', error))
    this.queue = operation
    await operation
  }

  record(target: PlayTarget, scope: string): Promise<void> {
    return this.update({ recent: target }, scope)
  }
}

const store = new PlayPreferencesStore({
  get: () => rpc.data.getPlayPreferences(),
  update: (scopeKey, patch) => rpc.data.updatePlayPreferences({ scopeKey, patch }),
})
let initialized = false
export function usePlayPreferences(): PlayPreferencesStore {
  if (!initialized) {
    initialized = true
    events.on('auth.stateChanged', (state) => {
      if (!state.isAuthenticated)
        store.clear()
    })
    events.on('auth.sessionReady', () => store.clear())
  }
  return store
}

export const PLAY_PAGE_PATHS: Record<PlayPage, string> = {
  xhome: '/xhome',
  xcloud: '/xcloud',
  my: '/my/account',
  controller: '/controller',
  setting: '/setting',
}
export function playPage(value: unknown): PlayPage | undefined {
  return typeof value === 'string' && Object.hasOwn(PLAY_PAGE_PATHS, value) ? value as PlayPage : undefined
}

export function startupPath(mode: unknown, lastPage?: unknown): string {
  if (mode === 'xcloud')
    return '/xcloud'
  return mode === 'last' ? PLAY_PAGE_PATHS[playPage(lastPage) ?? 'xhome'] : '/xhome'
}
