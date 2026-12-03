<script setup lang="ts">
import type { LibraryAchievement } from '@/shared/rpc/library'
import { computed, onDeactivated, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useEffectiveGameLanguage } from '@/app/game-language'
import ExportDiagnosticsButton from '@/components/common/ExportDiagnosticsButton.vue'
import RemoteImage from '@/components/common/RemoteImage.vue'
import SettingInputControl from '@/components/settings/SettingInputControl.vue'
import SettingModalShell from '@/components/settings/SettingModalShell.vue'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import { achievementKey, formatDate, useLibraryFocusFallback } from './library-view'
import LibraryRefresh from './LibraryRefresh.vue'
import LibrarySelectControl from './LibrarySelectControl.vue'
import { libraryEpoch, useLibraryPage } from './use-library-query'

const props = withDefaults(defineProps<{ xboxTitleId: string, targetXuid?: string }>(), { targetXuid: '' })
const { t } = useI18n()
const language = useEffectiveGameLanguage()
const own = useLibraryPage(() => `achievements:self:${props.xboxTitleId}:${language.value}`, continuation => rpc.data.getAchievements({ xboxTitleId: props.xboxTitleId, language: language.value, continuation }), achievementKey)
const friend = useLibraryPage(() => props.targetXuid ? `achievements:${props.targetXuid}:${props.xboxTitleId}:${language.value}` : '', continuation => rpc.data.getAchievements({ xboxTitleId: props.xboxTitleId, targetXuid: props.targetXuid, language: language.value, continuation }), achievementKey)
const revealed = ref(new Set<string>())
const search = ref('')
const filter = ref('all')
const detail = ref<LibraryAchievement | null>(null)
onDeactivated(() => {
  detail.value = null
})
watch(libraryEpoch, () => {
  detail.value = null
  revealed.value.clear()
})
const ownMap = computed(() => new Map((own.state.value.value?.items ?? []).map(a => [achievementKey(a), a])))
const friendMap = computed(() => new Map((friend.state.value.value?.items ?? []).map(a => [achievementKey(a), a])))
const rows = computed(() => [...new Map([...(own.state.value.value?.items ?? []), ...(props.targetXuid ? friend.state.value.value?.items ?? [] : [])].map(a => [achievementKey(a), a])).values()].filter(a => name(a).toLowerCase().includes(search.value.toLowerCase()) && (filter.value === 'all' || (filter.value === 'unlocked' ? ownMap.value.get(achievementKey(a))?.isUnlocked : !ownMap.value.get(achievementKey(a))?.isUnlocked))))
useLibraryFocusFallback(() => ['game.achievements.filter', ...rows.value.map(a => `achievement.${achievementKey(a)}`), ...(own.state.value.value?.continuation || friend.state.value.value?.continuation ? ['game.achievements.more'] : [])])
function secret(a: LibraryAchievement) {
  return a.isSecret && !ownMap.value.get(achievementKey(a))?.isUnlocked && !revealed.value.has(achievementKey(a))
}
function name(a: LibraryAchievement) {
  return secret(a) ? t('library.achievements.secretName') : a.name
}
function status(a: LibraryAchievement | undefined) {
  return !a ? t('library.achievements.missing') : a.isUnlocked ? t('library.achievements.unlocked') : `${t('library.achievements.locked')}${a.progressPercentage != null ? ` · ${Math.round(a.progressPercentage)}%` : ''}`
}
const filterOptions = computed(() => [
  { value: 'all', label: t('library.achievements.filterAll') },
  { value: 'locked', label: t('library.achievements.filterLocked') },
  { value: 'unlocked', label: t('library.achievements.filterUnlocked') },
])
async function refresh() {
  await Promise.allSettled([own.refresh(), ...(props.targetXuid ? [friend.refresh()] : [])])
}
async function more() {
  await Promise.allSettled([own.more(), ...(props.targetXuid ? [friend.more()] : [])])
}
</script>

<template>
  <section class="library-stack" :aria-label="t(targetXuid ? 'library.achievements.compare' : 'library.achievements.listTitle')">
    <div class="library-toolbar">
      <h2 class="library-section-title">
        {{ t(targetXuid ? 'library.achievements.compare' : 'library.achievements.listTitle') }}
      </h2><LibraryRefresh id="game.achievements.refresh" :busy="own.state.value.loading || friend.state.value.loading" @refresh="refresh" />
    </div>
    <p v-if="own.state.value.error" class="library-notice" role="alert">
      {{ t('library.achievements.minePrefix', { error: own.state.value.error }) }}
      <ExportDiagnosticsButton id="achievements.own.export" scope-id="app.shell" :issue-id="own.state.value.issueId" />
    </p><p v-if="targetXuid && friend.state.value.error" class="library-notice" role="alert">
      {{ t('library.achievements.friendPrefix', { error: friend.state.value.error }) }}
      <ExportDiagnosticsButton id="achievements.friend.export" scope-id="app.shell" :issue-id="friend.state.value.issueId" />
    </p>
    <div class="library-toolbar">
      <SettingInputControl id="game.achievements.search" v-model="search" scope-id="app.shell" :label="t('library.achievements.search')" :placeholder="t('library.achievements.search')" /><LibrarySelectControl id="game.achievements.filter" v-model="filter" :label="t('library.achievements.statusFilter')" :options="filterOptions" />
    </div>
    <p v-if="targetXuid" class="library-caption">
      {{ t('library.achievements.compareHint') }}
    </p>
    <div v-if="(own.state.value.loading || (targetXuid && friend.state.value.loading)) && !rows.length" class="library-skeleton-list" role="status" :aria-label="t('library.achievements.loading')">
      <div v-for="item in 6" :key="item" class="library-skeleton-row" aria-hidden="true">
        <span class="ui-skeleton library-skeleton-row__thumb" />
        <div class="library-skeleton-row__body">
          <span class="ui-skeleton ui-skeleton-line" style="width: 38%" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 66%" />
        </div>
        <span class="ui-skeleton library-skeleton-row__value" />
      </div>
    </div>
    <div v-else-if="rows.length" class="library-list">
      <Focusable v-for="item in rows" :id="`achievement.${achievementKey(item)}`" :key="achievementKey(item)" as="button" class="library-row achievement-row" @click="detail = ownMap.get(achievementKey(item)) || item">
        <RemoteImage v-if="!secret(item)" class="library-thumb" :src="item.imageUrl" /><span class="library-row__body"><strong>{{ name(item) }}</strong><span class="library-caption">{{ secret(item) ? t('library.achievements.secretHint') : item.isUnlocked ? item.description : item.lockedDescription || item.description }}</span><span class="library-caption"> · {{ item.gamerscore ?? '—' }} G</span></span><span class="achievement-status"><span class="library-caption">{{ t('library.achievements.mine') }}</span><strong>{{ status(ownMap.get(achievementKey(item))) }}</strong></span><span v-if="targetXuid" class="achievement-status"><span class="library-caption">{{ t('library.achievements.friend') }}</span><strong>{{ status(friendMap.get(achievementKey(item))) }}</strong></span>
      </Focusable>
    </div>
    <p v-else-if="!own.state.value.error && !(targetXuid && friend.state.value.error)" class="library-state">
      {{ search || filter !== 'all' ? t('library.emptyFilter') : t('library.achievements.empty') }}
    </p>
    <Focusable v-if="own.state.value.value?.continuation || (targetXuid && friend.state.value.value?.continuation)" id="game.achievements.more" as="button" class="library-control" :busy="own.state.value.loading || friend.state.value.loading" @click="more">
      {{ t('library.achievements.loadMore') }}
    </Focusable>
    <SettingModalShell :open="!!detail" scope-id="achievement.detail" :title="detail ? name(detail) : t('library.achievements.detailTitle')" :eyebrow="t('library.achievements.detailTitle')" @close="detail = null">
      <template v-if="detail">
        <p class="library-copy">
          {{ detail.gamerscore ?? '—' }} G · {{ status(detail) }}
        </p><Focusable v-if="secret(detail)" id="achievement.reveal" as="button" class="library-control" @click="revealed.add(achievementKey(detail))">
          {{ t('library.achievements.revealSecret') }}
        </Focusable><template v-else>
          <p class="library-copy">
            {{ detail.isUnlocked ? detail.description : detail.lockedDescription || detail.description }}
          </p><p v-if="detail.isUnlocked" class="library-copy">
            {{ t('library.achievements.unlockedAt', { date: formatDate(detail.unlockedAt) }) }}
          </p><div v-for="requirement in detail.requirements" :key="requirement.id" class="library-copy">
            {{ t('library.achievements.requirementProgress', { current: requirement.current ?? '—', target: requirement.target ?? '—' }) }}
          </div>
        </template>
      </template>
    </SettingModalShell>
  </section>
</template>

<style scoped>
.achievement-status { display:flex; flex-direction:column; gap:4px; min-width:88px; }
.achievement-status strong { font-size:var(--ui-text-body-sm); line-height:var(--ui-line-height-relaxed); font-weight:var(--ui-font-weight-medium); }
@media(max-width:960px) { .achievement-row { flex-wrap:wrap; } .achievement-row .library-row__body { flex-basis:calc(100% - 80px); } }
</style>
