<script setup lang="ts">
import type { GameSection } from './library/library-view'
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import RemoteImage from '@/components/common/RemoteImage.vue'
import { useShellPageHints } from '@/components/layout/shell-context'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import AchievementsPanel from './library/AchievementsPanel.vue'
import AlbumPanel from './library/AlbumPanel.vue'
import { mergeConsoleLibrary } from './library/library-merge'
import { formatBytes, formatDate, formatMinutes, GAME_SECTIONS, gameSectionLabel, progressText, useLibraryNavigation, useLibraryRoute } from './library/library-view'
import LibraryBack from './library/LibraryBack.vue'
import LibraryRefresh from './library/LibraryRefresh.vue'
import { useConsole } from './library/use-console'
import { useLibraryQuery } from './library/use-library-query'
import SettingSidebar from './settings/SettingSidebar.vue'
import { useCloudCatalog } from './xcloud/use-cloud-catalog'
import './library/library.scss'

const { t } = useI18n()
const route = useLibraryRoute()
const router = useRouter()
const panel = ref<HTMLElement | null>(null)
const consoleKey = computed(() => String(route.params.consoleKey || ''))
const target = computed(() => typeof route.query.targetXuid === 'string' ? route.query.targetXuid : '')
const consoleState = useConsole(() => consoleKey.value)
const installedQuery = useLibraryQuery(() => consoleKey.value ? `console:${consoleKey.value}` : '', () => rpc.data.getConsoleLibrary({ consoleId: consoleKey.value }), mergeConsoleLibrary)
const installed = computed(() => installedQuery.state.value.value?.games?.find(g => g.id === route.params.installedItemKey))
const titleId = computed(() => String(route.params.xboxTitleId || installed.value?.xboxTitleId || ''))
const gameQuery = useLibraryQuery(() => titleId.value ? `game:${target.value || 'self'}:${titleId.value}` : '', () => rpc.data.getLibraryGame({ targetXuid: target.value || undefined, xboxTitleId: titleId.value }))
const game = computed(() => gameQuery.state.value.value)
const cloudCatalog = useCloudCatalog()
const cloudProductId = computed(() => {
  const productId = game.value?.productId || installed.value?.productId || ''
  return productId && cloudCatalog.getTitle(productId) ? productId : ''
})
const active = computed(() => GAME_SECTIONS.includes(route.query.tab as GameSection) ? route.query.tab as GameSection : 'overview')
const times = useLibraryQuery(() => titleId.value && ['overview', 'statistics'].includes(active.value) ? `time:${target.value || 'self'}:${titleId.value}` : '', () => rpc.data.getPlaytimes({ targetXuid: target.value || undefined, xboxTitleIds: [titleId.value] }))
const time = computed(() => times.state.value.value?.[0])
const tabs = computed(() => GAME_SECTIONS.map(key => ({ key, label: gameSectionLabel(key), nodeId: `library.tab.${key}` })))
function select(key: string) {
  void router.replace({ name: route.name, params: route.params, query: { ...route.query, tab: key } })
}
async function refresh() {
  await Promise.allSettled([...(titleId.value ? [gameQuery.refresh()] : []), ...(consoleKey.value ? [installedQuery.refresh(), consoleState.refresh()] : []), ...(titleId.value && ['overview', 'statistics'].includes(active.value) ? [times.refresh()] : [])])
}
const nav = useLibraryNavigation(() => panel.value, () => `${target.value || 'self'}:${consoleKey.value}:${route.params.installedItemKey || titleId.value}:${active.value}`, () => GAME_SECTIONS, () => active.value, select, () => typeof route.query.sourceProductId === 'string' ? `/xcloud/games/${encodeURIComponent(route.query.sourceProductId)}` : consoleKey.value ? `/xhome/${encodeURIComponent(consoleKey.value)}/games` : '/my/achievements')
useShellPageHints(() => ({ regionLabel: t('library.categories'), status: gameSectionLabel(active.value), error: !!gameQuery.state.value.error }))
</script>

<template>
  <section class="library-page ui-page-shell" @nav-back="nav.navBack">
    <div class="library-layout">
      <SettingSidebar :title="t('library.gameDetailTitle')" :tabs="tabs" :active-tab-key="active" scope-id="app.shell" @tab-change="select" />
      <section class="library-panel">
        <header class="library-header">
          <div class="library-detail-heading">
            <LibraryBack id="game.back" :label="t('library.back')" @back="nav.back" /><h1>
              {{ gameSectionLabel(active) }}
            </h1>
          </div><LibraryRefresh id="game.refresh" :busy="gameQuery.state.value.loading || installedQuery.state.value.loading || times.state.value.loading || consoleState.loading.value" @refresh="refresh" />
        </header>
        <div ref="panel" class="library-content library-stack" data-nav-scroll-container>
          <p v-if="gameQuery.state.value.error" class="library-notice" role="alert">
            {{ gameQuery.state.value.error }}
          </p>
          <p v-if="consoleKey && installedQuery.state.value.error" class="library-notice" role="alert">
            {{ installedQuery.state.value.error }}
          </p>
          <p v-for="notice in installedQuery.state.value.value?.notices" :key="notice" class="library-notice" role="status">
            {{ notice }}
          </p>
          <div v-if="(gameQuery.state.value.loading || installedQuery.state.value.loading) && !game && !installed" class="library-detail-hero library-detail-hero--card" role="status" :aria-label="t('xcloudUx.loading')">
            <span class="ui-skeleton library-detail-art" aria-hidden="true" />
            <div class="library-detail-hero__body" aria-hidden="true">
              <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--lg" style="width: 48%" />
              <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 34%" />
              <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 60%; height: 6px" />
              <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 40%" />
            </div>
          </div>
          <div v-else class="library-detail-hero library-detail-hero--card">
            <RemoteImage class="library-detail-art" :src="game?.artworkUrl || installed?.artworkUrl" /><div class="library-detail-hero__body">
              <h2>{{ game?.name || installed?.name || t('library.gameDetail.defaultName') }}</h2><p class="library-copy">
                {{ progressText(game?.progress) }}
              </p>
              <progress v-if="game?.progress?.totalCount && game.progress.unlockedCount != null" class="library-progress" :value="game.progress.unlockedCount" :max="game.progress.totalCount" :aria-label="progressText(game.progress)" />
              <p v-if="game?.lastPlayedAt" class="library-copy">
                {{ t('library.history.lastPlayed', { date: formatDate(game.lastPlayedAt) }) }}
              </p><p v-if="target" class="library-copy">
                {{ t('library.gameDetail.friendViewHint') }}
              </p><div v-if="consoleKey || cloudProductId" class="library-actions">
                <Focusable v-if="consoleKey" id="game.stream" as="button" class="ui-action-button ui-action-button--brand" :disabled="!consoleState.streamAvailable.value" :busy="consoleState.loading.value" @click="consoleState.stream">
                  {{ t('library.console.streamConsole') }}
                </Focusable>
                <Focusable v-if="cloudProductId" id="game.open-cloud" as="button" class="ui-action-button" @click="router.push({ name: 'cloud-game', params: { productId: cloudProductId } })">
                  {{ t('library.gameDetail.openInCloud') }}
                </Focusable>
              </div>
            </div>
          </div>
          <template v-if="active === 'overview'">
            <div v-if="titleId || installed" class="library-metrics">
              <div v-if="titleId" class="library-metric">
                <span class="library-caption">{{ t('library.gameDetail.gameTotalPlaytime') }}</span>
                <strong>{{ times.state.value.loading && !time ? t('library.playtimes.loading') : formatMinutes(time?.minutes) }}</strong>
                <span class="library-caption">{{ t('library.gameDetail.xboxPlaytimeRecord') }}</span>
              </div>
              <div v-if="installed" class="library-metric">
                <span class="library-caption">{{ t('library.gameDetail.installInfoTitle') }}</span>
                <strong>{{ formatBytes(installed.sizeBytes) }}</strong>
                <span class="library-caption">{{ consoleState.host.value?.name || 'Xbox' }} · {{ installedQuery.state.value.value?.storage?.find(s => s.id === installed?.storageDeviceId)?.name || t('library.gameDetail.storageUnknown') }}</span>
                <span class="library-caption">{{ t('library.gameDetail.installedAt', { date: formatDate(installed.installedAt) }) }}</span>
              </div>
            </div>
            <p v-if="times.state.value.error || time?.error" class="library-notice" role="alert">
              {{ times.state.value.error || time?.error }}
            </p>
            <section v-if="game?.description" class="library-card">
              <p class="library-copy library-copy--prose">
                {{ game.description }}
              </p>
            </section>
            <div v-if="titleId" class="library-actions">
              <Focusable id="game.open-achievements" as="button" class="library-control library-control--link" @click="select('achievements')">
                {{ t(target ? 'library.gameDetail.openAchievementsCompare' : 'library.gameDetail.openAchievements') }}
              </Focusable><Focusable id="game.open-album" as="button" class="library-control library-control--link" @click="select('album')">
                {{ t('library.gameDetail.openAlbum') }}
              </Focusable>
            </div>
          </template>
          <KeepAlive><AchievementsPanel v-if="active === 'achievements' && titleId" :key="`${target}:${titleId}`" :xbox-title-id="titleId" :target-xuid="target" /><AlbumPanel v-else-if="active === 'album' && titleId" :key="`album:${titleId}`" :xbox-title-id="titleId" /></KeepAlive>
          <template v-if="active === 'statistics' && titleId">
            <div class="library-metric">
              <span class="library-caption">{{ t('library.gameDetail.gameTotalPlaytime') }}</span><strong>{{ times.state.value.loading && !time ? t('library.playtimes.loading') : formatMinutes(time?.minutes) }}</strong><span class="library-caption">{{ t('library.gameDetail.xboxPlaytimeRecord') }}</span>
            </div><p v-if="times.state.value.error || time?.error" class="library-notice" role="alert">
              {{ times.state.value.error || time?.error }}
            </p><p class="library-copy">
              {{ progressText(game?.progress) }}
            </p>
          </template>
          <p v-if="!titleId && !installedQuery.state.value.loading" class="library-state">
            {{ t('library.gameDetail.noExtraData') }}
          </p>
        </div>
      </section>
    </div>
  </section>
</template>
