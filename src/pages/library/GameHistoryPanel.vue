<script setup lang="ts">
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'
import ExportDiagnosticsButton from '@/components/common/ExportDiagnosticsButton.vue'
import GameCard from '@/components/common/GameCard.vue'
import RemoteImage from '@/components/common/RemoteImage.vue'
import SettingInputControl from '@/components/settings/SettingInputControl.vue'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import { formatDate, formatMinutes, isCompleted, progressText, rankGames, useLibraryFocusFallback } from './library-view'
import LibraryRefresh from './LibraryRefresh.vue'
import LibrarySelectControl from './LibrarySelectControl.vue'
import { useLibraryPage, useLibraryQuery } from './use-library-query'
import { usePlaytimes } from './use-playtimes'

const props = withDefaults(defineProps<{ mode?: string, targetXuid?: string }>(), { mode: 'achievements', targetXuid: '' })
const { t } = useI18n()
const router = useRouter()
const route = useRoute()
const history = useLibraryPage(() => `history:${props.targetXuid || 'self'}`, continuation => rpc.data.getGameHistory({ targetXuid: props.targetXuid || undefined, continuation }), g => g.xboxTitleId)
const state = history.state
const account = useLibraryQuery(() => props.targetXuid ? '' : 'account:self', () => rpc.data.getPersonalAccount({}))
const games = computed(() => state.value.value?.items ?? [])
const refreshingHistory = ref(false)
const times = usePlaytimes(() => games.value.map(g => g.xboxTitleId), () => props.targetXuid, () => props.mode === 'statistics' && !refreshingHistory.value)
const { values: timeValues, loading: timesLoading, error: timeError } = times
const search = ref('')
const filter = ref('all')
const filterOptions = computed(() => [
  { value: 'all', label: t('library.history.filterAll') },
  { value: 'progress', label: t('library.history.filterInProgress') },
  { value: 'completed', label: t('library.history.filterCompleted') },
])
const visible = computed(() => {
  const items = games.value.filter(g => g.name.toLowerCase().includes(search.value.toLowerCase()) && (filter.value === 'all' || (filter.value === 'completed' ? isCompleted(g.progress) : !isCompleted(g.progress) && (g.progress?.unlockedCount ?? 0) > 0)))
  return props.mode === 'statistics' ? rankGames(items, timeValues.value) : [...items].sort((a, b) => (b.lastPlayedAt ?? '').localeCompare(a.lastPlayedAt ?? '') || a.name.localeCompare(b.name))
})
useLibraryFocusFallback(() => [`my.${props.mode}.filter`, ...visible.value.map(g => `my.${props.mode}.game.${g.xboxTitleId}`), ...(state.value.value?.continuation ? [`my.${props.mode}.more`] : [])])
const knownTimes = computed(() => games.value.filter(g => timeValues.value.get(g.xboxTitleId) != null))
const totalMinutes = computed(() => knownTimes.value.reduce((sum, g) => sum + (timeValues.value.get(g.xboxTitleId) ?? 0), 0))
function open(id: string) {
  void router.push({ name: 'my-game', params: { xboxTitleId: id }, query: { from: route.fullPath, tab: props.mode === 'statistics' ? 'statistics' : 'achievements', targetXuid: props.targetXuid || undefined } })
}
async function refresh() {
  refreshingHistory.value = true
  times.reset()
  try {
    await history.refresh()
  }
  finally {
    refreshingHistory.value = false
  }
  await times.load()
}
</script>

<template>
  <section class="library-stack" :aria-label="t(mode === 'statistics' ? 'library.history.statisticsAria' : 'library.history.achievementsAria')" :aria-busy="state.loading || timesLoading">
    <header class="library-toolbar">
      <component :is="targetXuid ? 'h2' : 'h1'" class="library-section-title">
        {{ t(mode === 'statistics' ? 'library.history.totalPlaytime' : targetXuid ? 'library.history.playerHistory' : 'library.sections.achievements') }}
      </component><LibraryRefresh :id="`my.${mode}.refresh`" :busy="state.loading || timesLoading" @refresh="refresh" />
    </header>
    <p v-if="mode === 'achievements' && !targetXuid" class="library-caption">
      {{ t('library.history.gamerscoreHint', { score: account.state.value.value?.profile?.gamerscore ?? '—' }) }}
    </p>
    <p v-if="state.error || timeError" class="library-notice" role="alert">
      {{ state.error || timeError }}
      <ExportDiagnosticsButton id="history.error.export" scope-id="app.shell" :issue-id="state.issueId || times.issueId.value" />
    </p>
    <div v-if="mode === 'statistics'" class="library-metrics">
      <div class="library-metric">
        <span class="library-caption">{{ t('library.history.totalPlaytime') }}</span><strong>{{ formatMinutes(knownTimes.length ? totalMinutes : null) }}</strong><span class="library-caption">{{ t('library.history.knownTimesCount', { known: knownTimes.length, total: games.length }) }}</span>
      </div>
      <div class="library-metric">
        <span class="library-caption">{{ t('library.history.loadedGames') }}</span><strong>{{ games.length }}</strong><span class="library-caption">{{ t('library.history.loadedGamesScope') }}</span>
      </div>
      <div class="library-metric">
        <span class="library-caption">{{ t('library.history.completedGames') }}</span><strong>{{ games.filter(g => isCompleted(g.progress)).length }}</strong><span class="library-caption">{{ t('library.history.completedGamesScope') }}</span>
      </div>
    </div>
    <div class="library-toolbar">
      <SettingInputControl :id="`my.${mode}.search`" v-model="search" scope-id="app.shell" :label="t('library.history.searchGames')" :placeholder="t('library.history.searchGames')" />
      <Focusable v-if="search" :id="`my.${mode}.search.clear`" as="button" type="button" class="library-control" @click="search = ''">
        {{ t('xcloudPage.actions.clearSearch') }}
      </Focusable>
      <LibrarySelectControl :id="`my.${mode}.filter`" v-model="filter" :label="t('library.history.progressFilter')" :options="filterOptions" />
    </div>
    <template v-if="state.loading && !games.length">
      <div v-if="mode === 'statistics'" class="library-skeleton-list" role="status" :aria-label="t('library.history.loading')">
        <div v-for="item in 6" :key="item" class="library-skeleton-row" aria-hidden="true">
          <span class="ui-skeleton library-skeleton-row__thumb" />
          <div class="library-skeleton-row__body">
            <span class="ui-skeleton ui-skeleton-line" style="width: 42%" />
            <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 28%" />
          </div>
          <span class="ui-skeleton library-skeleton-row__value" />
        </div>
      </div>
      <div v-else class="library-grid" role="status" :aria-label="t('library.history.loading')">
        <div v-for="item in 8" :key="item" class="library-game" aria-hidden="true">
          <span class="ui-skeleton library-skeleton-card" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 72%; margin-top: 8px" />
        </div>
      </div>
    </template>
    <template v-else>
      <div v-if="mode === 'statistics' && visible.length" class="library-list">
        <Focusable v-for="(game, index) in visible" :id="`my.statistics.game.${game.xboxTitleId}`" :key="game.xboxTitleId" as="button" class="library-row" @click="open(game.xboxTitleId)">
          <span class="library-caption">{{ index + 1 }}</span><RemoteImage class="library-thumb" :src="game.artworkUrl" /><span class="library-row__body"><strong>{{ game.name }}</strong><span class="library-caption">{{ t('library.history.lastPlayed', { date: formatDate(game.lastPlayedAt) }) }}<span v-if="isCompleted(game.progress)"> · {{ t('library.history.completedBadge') }}</span></span></span><span class="library-row__value">{{ times.label(game.xboxTitleId) }}</span>
        </Focusable>
      </div>
      <div v-else-if="mode !== 'statistics' && visible.length" class="library-grid">
        <div v-for="game in visible" :key="game.xboxTitleId" class="library-game">
          <GameCard :id="`my.${mode}.game.${game.xboxTitleId}`" scope-id="app.shell" :title="game.name" :image-url="game.artworkUrl ?? ''" @select="open(game.xboxTitleId)" />
          <progress v-if="game.progress?.totalCount && game.progress.unlockedCount != null" class="library-progress" :value="game.progress.unlockedCount" :max="game.progress.totalCount" :aria-label="progressText(game.progress)" />
          <p class="library-caption">
            {{ progressText(game.progress) }}
          </p>
        </div>
      </div>
      <section v-if="mode === 'statistics' && games.some(g => isCompleted(g.progress))" class="library-stack">
        <h2 class="library-section-title">
          {{ t('library.history.completedGames') }}
        </h2>
        <div class="library-list">
          <Focusable v-for="game in games.filter(g => isCompleted(g.progress))" :id="`statistics.completed.${game.xboxTitleId}`" :key="game.xboxTitleId" as="button" class="library-row" @click="open(game.xboxTitleId)">
            <span class="library-row__body"><strong>{{ game.name }}</strong><span class="library-caption">{{ progressText(game.progress) }}</span></span>
          </Focusable>
        </div>
      </section>
      <p v-if="!visible.length && !state.error" class="library-state">
        {{ search || filter !== 'all' ? t('library.emptyFilter') : t('library.history.empty') }}
      </p>
    </template>
    <div class="library-actions">
      <span class="library-caption">{{ t('library.history.loadedFooter', { count: games.length }) }}<span v-if="state.updatedAt"> · {{ formatDate(state.updatedAt) }}</span></span><Focusable v-if="state.value?.continuation" :id="`my.${mode}.more`" as="button" class="library-control" :busy="state.loading" @click="history.more">
        {{ t('library.loadMore') }}
      </Focusable>
    </div>
  </section>
</template>
