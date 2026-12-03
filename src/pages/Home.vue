<script setup lang="ts">
import type { HostSummary } from '@/shared/rpc/hosts'
import { computed, onActivated, onMounted, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import { usePageFocus } from '@/navigation/core/usePageFocus'
import { Focusable } from '@/navigation/core/vue'
import { usePlayPreferences } from '../app/play-preferences'
import seriesSImage from '../assets/console/series-s-transparent.png'
import seriesXImage from '../assets/console/series-x-transparent.png'
import ConsoleStatusCard from '../components/common/ConsoleStatusCard.vue'
import PageUnavailable from '../components/common/PageUnavailable.vue'
import RefreshIcon from '../components/common/RefreshIcon.vue'
import UiMotionTransition from '../components/common/UiMotionTransition.vue'
import { useShellPageHints } from '../components/layout/shell-context'
import { SPATIAL_NAV_NODE_IDS, SPATIAL_NAV_SCOPE_IDS } from '../navigation/spatial-nav.constants'
import { diagnosticIssueId } from '../services/diagnostics'
import { useHosts } from './home/use-hosts'
import { formatBytes } from './library/library-view'

const pageRef = ref<HTMLElement | null>(null)
const { t } = useI18n()
const router = useRouter()
const playPreferences = usePlayPreferences()
onMounted(() => void playPreferences.load())
onActivated(() => void playPreferences.load())

interface HostCardViewModel {
  host: HostSummary
  sourceIndex: number
  consoleType: string
  hostKey: string
  nodeId: string
  title: string
  imageSrc: string
  status: string
  description: string
}

const { store: hostsStore, refresh: refreshHosts } = useHosts()
const { loading: isLoading, hasLoaded } = hostsStore
const emptyHosts: HostSummary[] = []
const hosts = computed(() => hostsStore.snapshot.value?.hosts ?? emptyHosts)
const selectedHostKey = ref('')
const loadError = computed(() => {
  const error = hostsStore.error.value
  return error ? error instanceof Error && error.message ? error.message : t('homePage.hero.error') : ''
})
const loadIssueId = computed(() => diagnosticIssueId(hostsStore.error.value))
watch(() => hostsStore.snapshot.value?.scopeKey, (scope, previous) => {
  if (scope !== previous)
    selectedHostKey.value = ''
})

function resolveHostId(host: HostSummary, index: number): string {
  return host.serverId ?? host.id ?? host.deviceId ?? `host-${index}`
}

function resolveStreamTargetId(host: HostSummary, index: number): string {
  return host.serverId ?? host.id ?? host.deviceId ?? `host-${index}`
}

function resolveConsoleCommandId(host: HostSummary, index: number): string {
  // XCCS RemoteManagement 命令优先使用 console identity（`id`），
  // 而 xHome 建 session 仍应继续优先走 `serverId`。
  return host.id ?? host.serverId ?? host.deviceId ?? `host-${index}`
}

function resolveHostTitle(host: HostSummary): string {
  const title = host.name ?? host.deviceName
  return typeof title === 'string' && title.trim() !== '' ? title.trim() : 'Xbox'
}

function resolveHostConsoleType(host: HostSummary): string {
  return typeof host.consoleType === 'string' && host.consoleType !== '' ? host.consoleType : 'Xbox'
}

function resolveConsoleImage(consoleType: string): string {
  if (consoleType === 'Series S') {
    return seriesSImage
  }
  if (consoleType === 'Series X') {
    return seriesXImage
  }
  return seriesXImage
}

function resolvePowerState(
  rawState: HostSummary['powerState'],
): 'on' | 'standby' | 'off' | 'unknown' {
  if (rawState === 'On') {
    return 'on'
  }
  if (rawState === 'ConnectedStandby' || rawState === 'Connected') {
    return 'standby'
  }
  if (rawState === 'Off') {
    return 'off'
  }
  return 'unknown'
}

function resolveHostStatus(host: HostSummary): string {
  const powerState = resolvePowerState(host.powerState)
  if (powerState === 'on') {
    return t('homePage.consoleCard.states.availableOn')
  }
  if (powerState === 'standby') {
    return t('homePage.consoleCard.states.availableStandby')
  }
  if (powerState === 'off') {
    return t('homePage.consoleCard.states.unavailableOff')
  }
  return t('homePage.consoleCard.states.unavailableUnknown')
}

function resolveHostDescription(host: HostSummary): string {
  const powerState = resolvePowerState(host.powerState)
  if (powerState === 'on' && host.consoleStreamingEnabled !== false) {
    return t('homePage.consoleCard.actions.readyToPlay')
  }
  if (powerState === 'standby' && host.remoteManagementEnabled) {
    return t('homePage.consoleCard.actions.canWakeRemotely')
  }
  if (powerState === 'off') {
    return t('homePage.consoleCard.actions.checkNetwork')
  }
  return t('homePage.consoleCard.actions.notReady')
}

const hostCards = computed<HostCardViewModel[]>(() =>
  hosts.value.map((host, index) => ({
    host,
    sourceIndex: index,
    consoleType: resolveHostConsoleType(host),
    hostKey: resolveHostId(host, index),
    nodeId: `xhome.host.${resolveHostId(host, index)}`,
    title: resolveHostTitle(host),
    imageSrc: resolveConsoleImage(resolveHostConsoleType(host)),
    status: resolveHostStatus(host),
    description: resolveHostDescription(host),
  })),
)

const recentHost = computed(() => playPreferences.value.value.recentHome)
const selectedCard = computed(() => hostCards.value.find(card => card.hostKey === selectedHostKey.value)
  ?? hostCards.value.find(card => [card.host.serverId, card.host.id, card.host.deviceId].some(id => id && (id === recentHost.value?.targetId || id === recentHost.value?.consoleId)))
  ?? hostCards.value[0])
const canStreamSelected = computed(() => {
  const host = selectedCard.value?.host
  if (!host)
    return false
  const state = resolvePowerState(host.powerState)
  return (state === 'on' && host.consoleStreamingEnabled !== false)
    || (state === 'standby' && host.remoteManagementEnabled === true)
})
const primaryLabel = computed(() => !canStreamSelected.value
  ? t('homePage.hero.play')
  : t(resolvePowerState(selectedCard.value?.host.powerState) === 'standby' ? 'homePage.hero.wake' : 'homePage.hero.play'))
const updatedAtLabel = computed(() => {
  const updatedAt = hostsStore.snapshot.value?.updatedAt
  if (!updatedAt)
    return ''
  return new Date(updatedAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
})
const selectedWarnings = computed(() => {
  const host = selectedCard.value?.host
  if (!host)
    return []
  const items: string[] = []
  if (host.wirelessWarning)
    items.push(t('homePage.facts.wirelessWarning'))
  if (host.outOfHomeWarning)
    items.push(t('homePage.facts.outOfHomeWarning'))
  return items
})
const selectedCapabilities = computed(() => {
  const host = selectedCard.value?.host
  if (!host)
    return []
  return [
    { label: t('homePage.facts.remotePlay'), active: host.consoleStreamingEnabled !== false },
    { label: t('homePage.facts.remoteWake'), active: host.remoteManagementEnabled === true },
  ]
})
const selectedStorage = computed(() => (selectedCard.value?.host.storageDevices ?? []).map((device, index) => {
  const free = device.freeSpaceBytes ?? device.freeBytes ?? null
  const total = device.totalSpaceBytes ?? device.totalBytes ?? null
  return {
    id: device.storageDeviceId ?? device.id ?? `storage-${index}`,
    name: device.storageDeviceName ?? device.name ?? 'Xbox',
    free,
    total,
  }
}).filter(item => item.free != null || item.total != null))
useShellPageHints(() => ({ status: loadError.value || selectedCard.value?.description, error: !!loadError.value }))

function handlePrimaryAction(): void {
  const card = selectedCard.value
  if (card && canStreamSelected.value)
    handleSelectHost(card.host, card.sourceIndex)
  else handleRefresh()
}
function handleSelectHost(host: HostSummary, index: number): void {
  void router.push({
    name: 'xhome-stream',
    params: {
      targetId: resolveStreamTargetId(host, index),
    },
    query: {
      name: resolveHostTitle(host),
      consoleId: resolveConsoleCommandId(host, index),
      powerState: host.powerState ?? '',
      remoteManagementEnabled: host.remoteManagementEnabled === true ? '1' : '0',
      from: router.currentRoute.value.fullPath,
    },
  })
}

function handleRefresh(): void {
  void refreshHosts()
}

usePageFocus(() => pageRef.value, () => selectedHostKey.value, () => SPATIAL_NAV_NODE_IDS.pagePrimary.xhome, false)
</script>

<template>
  <section ref="pageRef" class="home-page ui-page-shell" :aria-label="t('homePage.hero.title')">
    <header v-if="selectedCard" class="home-page__header">
      <div>
        <h1 class="home-page__title">
          {{ t('homePage.hero.title') }}
        </h1><p class="home-page__hint">
          {{ t('homePage.hero.hint') }}<span v-if="updatedAtLabel"> · {{ t('homePage.facts.updatedAt', { time: updatedAtLabel }) }}</span>
        </p>
      </div>
      <Focusable id="xhome.refresh" as="button" type="button" class="home-page__refresh" :aria-label="t('homePage.refresh')" :title="t('homePage.refresh')" :busy="isLoading" @click="handleRefresh">
        <RefreshIcon :spinning="isLoading" />
      </Focusable>
    </header>
    <!-- 刷新保留原状态入口，使请求前后的焦点保持连续。 -->
    <div v-if="!selectedCard && !hasLoaded" class="home-page__skeleton" role="status" :aria-label="t('homePage.loading')">
      <div class="home-page__header">
        <div class="home-page__skeleton-title">
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--xl" style="width: 180px" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 260px" />
        </div>
        <span class="ui-skeleton" style="width: 36px; height: 36px" />
      </div>
      <div class="home-page__hero home-page__hero--skeleton" aria-hidden="true">
        <div class="home-page__skeleton-copy">
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 140px" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--xl" style="width: 65%" />
          <span class="ui-skeleton ui-skeleton-line" style="width: 48%" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 80%" />
          <div class="home-page__actions">
            <span class="ui-skeleton" style="width: 136px; height: 42px" />
            <span class="ui-skeleton" style="width: 120px; height: 42px" />
          </div>
        </div>
        <span class="ui-skeleton home-page__skeleton-art" />
      </div>
      <div class="home-page__facts" aria-hidden="true">
        <div class="home-page__fact-card">
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 110px" />
          <div class="home-page__fact-pills">
            <span class="ui-skeleton ui-skeleton--pill" style="width: 96px; height: 28px" />
            <span class="ui-skeleton ui-skeleton--pill" style="width: 108px; height: 28px" />
          </div>
        </div>
        <div class="home-page__fact-card">
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 96px" />
          <span class="ui-skeleton ui-skeleton-line" style="width: 100%" />
          <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 72%" />
        </div>
      </div>
    </div>
    <template v-else-if="selectedCard">
      <div class="home-page__hero-edge ui-motion-stack">
        <UiMotionTransition kind="panel">
          <section :key="selectedCard.hostKey" class="home-page__hero" :aria-label="selectedCard.title">
            <div class="home-page__hero-copy">
              <p class="home-page__eyebrow">
                {{ t('homePage.hero.remotePlay') }} · {{ selectedCard.consoleType }}
                <span v-if="recentHost && [selectedCard.host.serverId, selectedCard.host.id, selectedCard.host.deviceId].includes(recentHost.targetId)"> · {{ t('homePage.lastUsed') }}</span>
              </p>
              <h2 class="home-page__console-name">
                {{ selectedCard.title }}
              </h2>
              <p class="home-page__status" :data-power="resolvePowerState(selectedCard.host.powerState)">
                {{ selectedCard.status }}
              </p>
              <p class="home-page__description">
                {{ selectedCard.description }}
              </p>
              <div class="home-page__actions">
                <Focusable :id="SPATIAL_NAV_NODE_IDS.pagePrimary.xhome" as="button" type="button" class="home-page__primary ui-action-button ui-action-button--brand" :disabled="!canStreamSelected" @click="handlePrimaryAction">
                  {{ primaryLabel }}
                </Focusable>
                <Focusable v-if="!canStreamSelected" id="xhome.recheck" as="button" type="button" class="home-page__library ui-action-button" :busy="isLoading" @click="handleRefresh">
                  {{ t('homePage.facts.recheck') }}
                </Focusable>
                <Focusable v-if="selectedCard.host.id || selectedCard.host.deviceId" id="xhome.installed-games" as="button" type="button" class="home-page__library ui-action-button" @click="router.push({ name: 'console-games', params: { consoleKey: selectedCard.host.id || selectedCard.host.deviceId }, query: { from: '/xhome' } })">
                  {{ t('homePage.hero.installedGames') }}
                </Focusable>
              </div>
            </div>
            <img class="home-page__console-art" :src="selectedCard.imageSrc" :alt="selectedCard.consoleType">
          </section>
        </UiMotionTransition>
      </div>
      <section class="home-page__facts" :aria-label="t('homePage.facts.title')">
        <div class="home-page__fact-card">
          <p class="home-page__fact-label">
            {{ t('homePage.facts.capabilities') }}
          </p>
          <div class="home-page__fact-pills">
            <span v-for="cap in selectedCapabilities" :key="cap.label" class="home-page__fact-pill" :data-active="cap.active">
              <span class="home-page__fact-dot" aria-hidden="true" />{{ cap.label }} · {{ t(cap.active ? 'homePage.facts.ready' : 'homePage.facts.disabled') }}
            </span>
          </div>
          <div v-if="selectedWarnings.length" class="home-page__warnings">
            <p v-for="warning in selectedWarnings" :key="warning" class="home-page__warning" role="status">
              {{ warning }}
            </p>
          </div>
        </div>
        <div v-if="selectedStorage.length" class="home-page__fact-card">
          <p class="home-page__fact-label">
            {{ t('homePage.facts.storage') }}
          </p>
          <div class="home-page__storage-list">
            <div v-for="device in selectedStorage" :key="device.id" class="home-page__storage-item">
              <div class="home-page__storage-row">
                <span>{{ device.name }}</span>
                <strong>{{ t('library.console.freeSpace', { size: formatBytes(device.free) }) }}</strong>
              </div>
              <progress v-if="device.total && device.free != null" class="home-page__storage-bar" :value="device.total - device.free" :max="device.total" :aria-label="t('library.console.usedSpaceAria', { name: device.name })" />
            </div>
          </div>
        </div>
      </section>
      <section v-if="hostCards.length > 1" class="home-page__devices" :aria-label="t('homePage.hero.switch')">
        <header class="home-page__devices-header">
          <h2>{{ t('homePage.hero.switch') }}</h2><span>{{ t('homePage.railHint', { count: hosts.length }) }}</span>
        </header>
        <div class="home-page__device-grid">
          <ConsoleStatusCard v-for="card in hostCards" :id="card.nodeId" :key="card.hostKey" :scope-id="SPATIAL_NAV_SCOPE_IDS.appShell" :title="card.title" :status="card.status" :description="card.description" :power-state="resolvePowerState(card.host.powerState)" :image-src="card.imageSrc" :image-alt="card.consoleType" :selected="card.hostKey === selectedCard.hostKey" :aria-label="t('homePage.consoleCard.ariaLabel', { name: card.title })" @click="selectedHostKey = card.hostKey" />
        </div>
      </section>
    </template>
    <PageUnavailable v-else :id="SPATIAL_NAV_NODE_IDS.pagePrimary.xhome" :title="loadError ? t('homePage.errorTitle') : t('homePage.hero.title')" :body="loadError || t('homePage.empty')" :action-label="t('homePage.refresh')" :busy="isLoading" :error="!!loadError" :issue-id="loadIssueId" @retry="handleRefresh" />
  </section>
</template>

<style scoped>
/* 内层滚动区为控件四边保留焦点轮廓空间。 */
.home-page { display: flex; flex-direction: column; gap: var(--space-16); height: 100%; min-height: 0; overflow: auto; padding: var(--ui-focus-safe-inset); scroll-padding: var(--ui-focus-safe-inset); }
.home-page__header, .home-page__devices-header { display: flex; align-items: center; justify-content: space-between; gap: var(--space-16); }
.home-page__title { font-size: 24px; line-height: 32px; font-weight: var(--ui-font-weight-semibold); letter-spacing: -.02em; }
.home-page__hint { margin-top: var(--space-8); color: var(--color-text-secondary); font-size: 12px; line-height: 18px; }
.home-page__refresh { display: grid; place-items: center; flex: 0 0 36px; width: 36px; height: 36px; padding: 8px; border: 1px solid transparent; border-radius: var(--ui-radius-md); background: transparent; color: var(--color-text-primary); cursor: pointer; }
.home-page__refresh svg { width: 20px; height: 20px; }
.home-page__refresh[aria-busy='true'] { opacity: .5; cursor: progress; }
.home-page__hero-edge { min-height: var(--ui-console-hero-height); border-radius: var(--ui-radius-panel); }
.home-page__hero { display: grid; grid-template-columns: 1.15fr 1fr; align-items: center; gap: var(--space-24); min-height: var(--ui-console-hero-height); padding: var(--ui-console-hero-padding); border: 1px solid var(--ui-border-subtle); border-radius: var(--ui-radius-panel); background: var(--ui-console-hero-bg); backdrop-filter: blur(16px); box-shadow: inset 0 1px 0 var(--ui-material-edge), var(--ui-shadow-low); }
.home-page__hero-copy { min-width: 0; }
.home-page__eyebrow { margin-bottom: var(--space-12); color: var(--color-text-secondary); font-size: 12px; line-height: 16px; letter-spacing: .08em; }
.home-page__console-name { font-size: var(--ui-console-hero-title-size); line-height: 1.18; font-weight: 500; letter-spacing: -.02em; overflow-wrap: anywhere; }
.home-page__status { display: flex; align-items: center; gap: var(--space-8); margin-top: var(--space-12); color: var(--color-text-secondary); font-size: 14px; line-height: 20px; }
.home-page__status::before { content: ''; width: 6px; height: 6px; flex-shrink: 0; border-radius: 50%; background: var(--color-text-tertiary); }
.home-page__status[data-power='on']::before, .home-page__status[data-power='standby']::before { background: var(--ui-status-positive); }
.home-page__description { margin-top: var(--space-4); color: var(--color-text-secondary); font-size: 12px; line-height: 18px; }
.home-page__actions { display: flex; align-items: center; gap: var(--space-12); flex-wrap: wrap; margin-top: var(--space-16); }
.home-page__library { min-width: 0; border: 0; background: color-mix(in srgb, var(--color-text-primary) 14%, var(--color-surface-1)); }
.home-page__library:hover { background: color-mix(in srgb, var(--color-text-primary) 20%, var(--color-surface-1)); }
.home-page__library[data-focused='true'] { box-shadow: var(--shadow-xbox-focus); }
.home-page__primary { min-width: 0; }
.home-page__primary[data-focused='true'], .home-page__refresh[data-focused='true'] { box-shadow: var(--shadow-xbox-focus); }
.home-page__primary:hover { background: var(--btn-primary-bg-hover); }
.home-page__refresh:hover { background: var(--ui-material-hover); }
.home-page__console-art { width: 100%; height: var(--ui-console-hero-image-height); object-fit: contain; filter: drop-shadow(12px 16px 12px color-mix(in srgb, var(--neutral-0) 40%, transparent)); }
.home-page__facts { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(260px, 100%), 1fr)); gap: var(--space-16); }
.home-page__fact-card { display: flex; flex-direction: column; gap: var(--space-12); padding: var(--space-16); border: 1px solid var(--ui-border-subtle); border-radius: var(--ui-radius-panel); background: var(--ui-material-glass); box-shadow: inset 0 1px 0 var(--ui-material-edge), var(--ui-shadow-low); }
.home-page__fact-label { margin: 0; font-size: 12px; font-weight: var(--ui-font-weight-semibold); color: var(--color-text-tertiary); letter-spacing: .04em; }
.home-page__fact-pills { display: flex; flex-wrap: wrap; gap: var(--space-8); }
.home-page__fact-pill { display: inline-flex; align-items: center; gap: 6px; padding: 4px 10px; border-radius: var(--ui-radius-md); background: var(--ui-settings-choice-bg); color: var(--color-text-secondary); font-size: 12px; line-height: 18px; }
.home-page__fact-dot { width: 6px; height: 6px; border-radius: 50%; background: var(--color-text-tertiary); flex-shrink: 0; }
.home-page__fact-pill[data-active='true'] .home-page__fact-dot { background: var(--ui-status-positive); }
.home-page__warnings { display: flex; flex-direction: column; gap: var(--space-6); }
.home-page__warning { margin: 0; padding: 6px 10px; border: 1px solid var(--ui-notice-warning-border); border-radius: var(--ui-radius-md); background: var(--ui-notice-warning-bg); color: var(--color-text-primary); font-size: 12px; line-height: 1.5; }
.home-page__storage-list { display: flex; flex-direction: column; gap: var(--space-12); }
.home-page__storage-item { display: flex; flex-direction: column; gap: 6px; }
.home-page__storage-row { display: flex; align-items: baseline; justify-content: space-between; gap: var(--space-12); font-size: 13px; color: var(--color-text-secondary); }
.home-page__storage-row strong { font-size: 13px; font-weight: var(--ui-font-weight-semibold); color: var(--color-text-primary); font-variant-numeric: tabular-nums; }
.home-page__storage-bar { display: block; appearance: none; width: 100%; height: 4px; border: 0; border-radius: var(--ui-radius-sm); overflow: hidden; background: var(--ui-material-selected); }
.home-page__storage-bar::-webkit-progress-bar { background: var(--ui-material-selected); border-radius: inherit; }
.home-page__storage-bar::-webkit-progress-value { background: var(--ui-status-positive); border-radius: inherit; }
.home-page__storage-bar::-moz-progress-bar { background: var(--ui-status-positive); border-radius: inherit; }
.home-page__devices { display: flex; flex-direction: column; gap: var(--space-16); }
.home-page__devices-header h2 { font-size: 18px; line-height: 24px; font-weight: 500; }
.home-page__devices-header span { color: var(--color-text-secondary); font-size: 12px; line-height: 18px; }
.home-page__device-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: var(--space-16); }
.home-page__skeleton { display: flex; flex-direction: column; gap: var(--space-16); flex: 1; min-height: 0; }
.home-page__skeleton-title { display: flex; flex-direction: column; gap: 10px; }
.home-page__skeleton-copy { display: flex; flex-direction: column; gap: 12px; }
.home-page__skeleton-art { width: 100%; height: var(--ui-console-hero-image-height); border-radius: var(--ui-radius-lg); }
@media(max-height:680px) { .home-page { gap: var(--space-12); } .home-page__actions { margin-top: var(--space-12); } .home-page__eyebrow { margin-bottom: var(--space-8); } }
@media(max-width:700px) { .home-page__header { flex-wrap: wrap; } .home-page__title { font-size: 24px; line-height: 32px; } .home-page__hero { grid-template-columns: 1fr .55fr; gap: var(--space-12); padding: var(--space-12); } .home-page__console-name { font-size: 24px; } .home-page__console-art { height: 160px; } .home-page__device-grid { grid-template-columns: minmax(0, 1fr); } }
@media(max-width:370px) { .home-page__hero { grid-template-columns: minmax(0, 1fr) .35fr; gap: var(--space-8); padding: var(--space-12); } .home-page__console-name { font-size: 22px; } .home-page__console-art { height: 144px; } }
</style>
