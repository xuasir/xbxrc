<script setup lang="ts">
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import GameCard from '@/components/common/GameCard.vue'
import { useShellPageHints } from '@/components/layout/shell-context'
import SettingInputControl from '@/components/settings/SettingInputControl.vue'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import { mergeConsoleLibrary } from './library/library-merge'
import { formatBytes, formatDate, useLibraryFocusFallback, useLibraryNavigation, useLibraryRoute } from './library/library-view'
import LibraryBack from './library/LibraryBack.vue'
import LibraryRefresh from './library/LibraryRefresh.vue'
import LibrarySelectControl from './library/LibrarySelectControl.vue'
import { useConsole } from './library/use-console'
import { useLibraryQuery } from './library/use-library-query'
import './library/library.scss'

const route = useLibraryRoute()
const router = useRouter()
const { t } = useI18n()
const consoleKey = computed(() => String(route.params.consoleKey ?? ''))
const consoleState = useConsole(() => consoleKey.value)
const query = useLibraryQuery(() => `console:${consoleKey.value}`, () => rpc.data.getConsoleLibrary({ consoleId: consoleKey.value }), mergeConsoleLibrary)
const state = query.state
const panel = ref<HTMLElement | null>(null)
const nav = useLibraryNavigation(() => panel.value, () => route.fullPath, () => [], () => '', () => {}, () => '/xhome')
const search = ref('')
const storageFilter = ref('')
const sort = ref('recent')
const games = computed(() => state.value.value?.games ?? [])
const storage = computed(() => state.value.value?.storage ?? [])
const storageOptions = computed(() => [{ value: '', label: t('library.console.allStorage') }, ...storage.value.map(device => ({ value: device.id, label: device.name }))])
const sortOptions = computed(() => [
  { value: 'recent', label: t('library.console.sortRecent') },
  { value: 'name', label: t('library.console.sortName') },
  { value: 'installed', label: t('library.console.sortInstalled') },
  { value: 'size', label: t('library.console.sortSize') },
])
const statusLabel = computed(() => {
  const power = state.value.value?.powerState || consoleState.host.value?.powerState
  const status = power === 'On' ? 'availableOn' : power === 'Connected' || power === 'ConnectedStandby' ? 'availableStandby' : power === 'Off' ? 'unavailableOff' : 'unavailableUnknown'
  return t(`homePage.consoleCard.states.${status}`)
})
const visible = computed(() => games.value.filter(g => g.name.toLowerCase().includes(search.value.toLowerCase()) && (!storageFilter.value || g.storageDeviceId === storageFilter.value)).sort((a, b) => {
  if (sort.value === 'size')
    return (b.sizeBytes ?? -1) - (a.sizeBytes ?? -1) || a.name.localeCompare(b.name)
  if (sort.value === 'name')
    return a.name.localeCompare(b.name)
  const field = sort.value === 'installed' ? 'installedAt' : 'lastPlayedAt'
  return (b[field] ?? '').localeCompare(a[field] ?? '') || a.name.localeCompare(b.name)
}))
const history = useLibraryQuery(() => 'console-covers:self', () => rpc.data.getGameHistory({}))
useLibraryFocusFallback(() => ['console.games.back', ...(games.value.length ? ['console.games.sort', ...visible.value.map(g => `console.game.${g.id}`)] : [])])
const covers = computed(() => new Map((history.state.value.value?.items ?? []).map(g => [g.xboxTitleId, g.artworkUrl])))
useShellPageHints(() => ({ status: state.value.error || t('library.console.installedGames'), error: !!state.value.error }))
async function refresh() {
  await Promise.allSettled([query.refresh(), consoleState.refresh()])
}
</script>

<template>
  <section class="library-page library-panel ui-page-shell" @nav-back="nav.navBack">
    <header class="library-header">
      <div class="library-heading">
        <LibraryBack id="console.games.back" :label="t('library.console.backToConsole')" @back="nav.back" />
        <div>
          <h1>{{ consoleState.host.value?.name || consoleState.host.value?.deviceName || 'Xbox' }} · {{ t('library.console.installedGames') }}</h1>
          <p class="library-copy">
            {{ consoleState.host.value?.consoleType }} · {{ statusLabel }}<span v-if="state.updatedAt"> · {{ formatDate(state.updatedAt) }}</span>
          </p>
        </div>
      </div><div class="library-actions">
        <Focusable id="console.games.stream" as="button" class="ui-action-button ui-action-button--brand" :disabled="!consoleState.streamAvailable.value" :busy="consoleState.loading.value" @click="consoleState.stream">
          {{ t('library.console.streamConsole') }}
        </Focusable><LibraryRefresh id="console.games.refresh" :busy="state.loading || consoleState.loading.value" @refresh="refresh" />
      </div>
    </header>
    <div ref="panel" class="library-content library-stack" data-nav-scroll-container>
      <p v-if="state.error" class="library-notice" role="alert">
        {{ state.error }}
      </p><p v-for="notice in state.value?.notices" :key="notice" class="library-notice" role="status">
        {{ notice }}
      </p>
      <template v-if="state.loading && !state.value">
        <div class="library-metrics" role="status" :aria-label="t('library.console.loading')">
          <div v-for="item in 2" :key="item" class="library-metric" aria-hidden="true">
            <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 96px" />
            <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--lg" style="width: 140px; margin: 6px 0" />
            <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 100%; height: 6px" />
          </div>
        </div>
        <div class="library-grid" aria-hidden="true">
          <div v-for="item in 8" :key="item" class="library-game">
            <span class="ui-skeleton library-skeleton-card" />
            <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 72%; margin-top: 8px" />
          </div>
        </div>
      </template>
      <template v-else>
        <div v-if="storage.length" class="library-metrics">
          <div v-for="device in storage" :key="device.id" class="library-metric library-metric--storage">
            <div class="library-metric__heading">
              <span class="library-caption">{{ device.name }}</span><strong>{{ t('library.console.freeSpace', { size: formatBytes(device.freeBytes) }) }}</strong>
            </div><p class="library-caption">
              {{ t('library.console.totalSpace', { size: formatBytes(device.totalBytes) }) }}
            </p><progress v-if="device.totalBytes && device.freeBytes != null" :value="device.totalBytes - device.freeBytes" :max="device.totalBytes" :aria-label="t('library.console.usedSpaceAria', { name: device.name })" />
          </div>
        </div>
        <div v-if="!games.length" class="library-empty" role="status">
          {{ state.value?.games ? t('library.console.empty') : t('library.console.unavailable') }}
        </div>
        <template v-else>
          <div class="library-toolbar">
            <SettingInputControl id="console.games.search" v-model="search" scope-id="app.shell" :label="t('library.console.searchLabel')" :placeholder="t('library.console.searchPlaceholder')" />
            <Focusable v-if="search" id="console.games.search.clear" as="button" type="button" class="library-control" @click="search = ''">
              {{ t('xcloudPage.actions.clearSearch') }}
            </Focusable>
            <LibrarySelectControl id="console.games.storage" v-model="storageFilter" :label="t('library.console.storageLocation')" :options="storageOptions" /><LibrarySelectControl id="console.games.sort" v-model="sort" :label="t('library.console.sortLabel')" :options="sortOptions" />
          </div>
          <section class="library-results" :aria-label="t('library.console.listAria')">
            <p class="library-caption">
              {{ t('library.console.loadedCount', { count: games.length }) }}
            </p>
            <div class="library-grid">
              <div v-for="game in visible" :key="game.id" class="library-game">
                <GameCard :id="`console.game.${game.id}`" scope-id="app.shell" :title="game.name" :image-url="game.artworkUrl || covers.get(game.xboxTitleId ?? '') || ''" @select="router.push({ name: 'console-game', params: { consoleKey, installedItemKey: game.id }, query: { from: route.fullPath } })" /><p class="library-caption">
                  {{ formatBytes(game.sizeBytes) }} · {{ storage.find(s => s.id === game.storageDeviceId)?.name || t('library.console.storageMissing') }}
                </p>
              </div>
            </div>
          </section>
          <p v-if="!visible.length" class="library-state">
            {{ t('library.emptyFilter') }}
          </p>
        </template>
      </template>
    </div>
  </section>
</template>
