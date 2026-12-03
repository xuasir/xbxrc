<script setup lang="ts">
import type { MySection } from './library/library-view'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import UiMotionTransition from '@/components/common/UiMotionTransition.vue'
import { useShellPageHints } from '@/components/layout/shell-context'
import { SPATIAL_NAV_SCOPE_IDS } from '@/navigation/spatial-nav.constants'
import AccountPanel from './library/AccountPanel.vue'
import AlbumPanel from './library/AlbumPanel.vue'
import GameHistoryPanel from './library/GameHistoryPanel.vue'
import { MY_SECTIONS, mySectionLabel, useLibraryNavigation, useLibraryRoute } from './library/library-view'
import SettingSidebar from './settings/SettingSidebar.vue'
import './library/library.scss'

const { t } = useI18n()
const route = useLibraryRoute()
const router = useRouter()
const panel = ref<HTMLElement | null>(null)
const active = computed(() => (route.params.section || 'account') as MySection)
const tabs = computed(() => MY_SECTIONS.map(key => ({ key, label: mySectionLabel(key), nodeId: `library.tab.${key}` })))
const panelDirection = ref<'forward' | 'back'>('forward')
watch(active, (next, previous) => {
  panelDirection.value = MY_SECTIONS.indexOf(next) > MY_SECTIONS.indexOf(previous) ? 'forward' : 'back'
}, { flush: 'sync' })
const component = computed(() => active.value === 'account' ? AccountPanel : active.value === 'album' ? AlbumPanel : GameHistoryPanel)
function select(key: string) {
  void router.push(`/my/${key}`)
}
useShellPageHints(() => ({ regionLabel: t('library.categories'), status: mySectionLabel(active.value) }))
useLibraryNavigation(() => panel.value, () => `/my/${active.value}`, () => MY_SECTIONS, () => active.value, select, () => '/xhome')
</script>

<template>
  <section class="library-page ui-page-shell">
    <div class="library-layout">
      <SettingSidebar :title="t('library.myTitle')" :tabs="tabs" :active-tab-key="active" :scope-id="SPATIAL_NAV_SCOPE_IDS.appShell" @tab-change="select" />
      <div ref="panel" class="library-content ui-motion-stack" data-nav-scroll-container>
        <UiMotionTransition kind="panel" :direction="panelDirection">
          <KeepAlive><component :is="component" :key="active" :mode="active" /></KeepAlive>
        </UiMotionTransition>
      </div>
    </div>
  </section>
</template>
