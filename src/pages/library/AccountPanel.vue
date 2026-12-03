<script setup lang="ts">
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'
import ExportDiagnosticsButton from '@/components/common/ExportDiagnosticsButton.vue'
import RemoteImage from '@/components/common/RemoteImage.vue'
import SettingInputControl from '@/components/settings/SettingInputControl.vue'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import { mergePersonalAccount } from './library-merge'
import { formatDate, useLibraryFocusFallback } from './library-view'
import LibraryRefresh from './LibraryRefresh.vue'
import LibrarySelectControl from './LibrarySelectControl.vue'
import { useLibraryQuery } from './use-library-query'

const { t } = useI18n()
const route = useRoute()
const router = useRouter()
const query = useLibraryQuery(() => 'account:self', () => rpc.data.getPersonalAccount({}), mergePersonalAccount)
const state = query.state
const profile = computed(() => state.value.value?.profile)
const search = ref('')
const filter = ref('all')
const filterOptions = computed(() => [
  { value: 'all', label: t('library.account.filterAll') },
  { value: 'online', label: t('library.account.filterOnline') },
  { value: 'playing', label: t('library.account.filterPlaying') },
])
const friends = computed(() => (state.value.value?.friends ?? []).filter(p => `${p.gamertag} ${p.displayName}`.toLowerCase().includes(search.value.toLowerCase()) && (filter.value === 'all' || (p.presenceState === 'Online' && (filter.value === 'online' || !!p.currentTitleId)))).sort((a, b) => Number(b.presenceState === 'Online') - Number(a.presenceState === 'Online') || Number(!!b.currentTitleId) - Number(!!a.currentTitleId) || a.gamertag.localeCompare(b.gamertag)))
useLibraryFocusFallback(() => ['my.friends.filter', ...friends.value.map(p => `my.friend.${p.xuid}`)])
</script>

<template>
  <section class="library-stack" :aria-label="t('library.sections.account')" :aria-busy="state.loading">
    <header class="library-toolbar">
      <h1 class="library-section-title">
        {{ t('library.sections.account') }}
      </h1><span class="library-caption">{{ state.updatedAt ? t('library.account.updatedAt', { date: formatDate(state.updatedAt) }) : '' }}</span><LibraryRefresh id="my.account.refresh" :busy="state.loading" @refresh="query.refresh" />
    </header>
    <p v-if="state.error" class="library-notice" role="alert">
      {{ state.error }}
      <ExportDiagnosticsButton id="account.error.export" scope-id="app.shell" :issue-id="state.issueId" />
    </p>
    <p v-for="notice in state.value?.notices" :key="notice" class="library-notice" role="status">
      {{ notice }}
    </p>
    <div v-if="profile" class="library-profile">
      <RemoteImage class="library-profile__avatar" :src="profile.avatarUrl" :fallback="(profile.displayName || profile.gamertag).slice(0, 1)" />
      <div>
        <h2>{{ profile.displayName || profile.gamertag }}</h2><p class="library-copy">
          {{ profile.gamertag }} · {{ profile.gamerscore ?? '—' }} G
        </p><p class="library-copy">
          {{ profile.presenceState === 'Online' ? t('library.presence.online') : profile.presenceState === 'Offline' ? t('library.presence.offline') : t('library.presence.unknown') }}<span v-if="profile.presenceText"> · {{ profile.presenceText }}</span>
        </p>
      </div>
    </div>
    <div class="library-toolbar">
      <SettingInputControl id="my.friends.search" v-model="search" scope-id="app.shell" :label="t('library.account.searchFriends')" :placeholder="t('library.account.searchFriends')" />
      <LibrarySelectControl id="my.friends.filter" v-model="filter" :label="t('library.account.friendStatus')" :options="filterOptions" />
      <span class="library-caption">{{ state.value?.friends ? t('library.account.loadedCount', { count: state.value.friends.length }) : state.loading ? t('library.account.loadingFriends') : t('library.account.friendsMissing') }}</span>
    </div>
    <div class="library-list">
      <Focusable v-for="person in friends" :id="`my.friend.${person.xuid}`" :key="person.xuid" as="button" type="button" class="library-row library-row--person" @click="router.push({ name: 'my-friend', params: { targetXuid: person.xuid }, query: { from: route.fullPath } })">
        <RemoteImage class="library-thumb" :src="person.avatarUrl" :fallback="(person.gamertag || person.displayName).slice(0, 1)" />
        <span class="library-row__body"><strong>{{ person.gamertag || person.displayName }}</strong><span class="library-caption">{{ person.presenceState === 'Online' ? t('library.presence.online') : person.presenceState === 'Offline' ? t('library.presence.offline') : t('library.presence.shortUnknown') }}<span v-if="person.presenceText"> · {{ person.presenceText }}</span></span></span><span class="library-row__value">{{ person.gamerscore ?? '—' }} G</span>
      </Focusable>
    </div>
    <p v-if="state.loading && !state.value" class="library-state" role="status">
      {{ t('library.account.loading') }}
    </p>
    <p v-else-if="state.value?.friends && !friends.length" class="library-state">
      {{ search || filter !== 'all' ? t('library.emptyFilter') : t('library.account.empty') }}
    </p>
  </section>
</template>
