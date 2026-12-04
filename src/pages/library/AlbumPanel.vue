<script setup lang="ts">
import type { LibraryMedia, LibraryPage, MediaKind, QueryResult } from '@/shared/rpc/library'
import { convertFileSrc } from '@tauri-apps/api/core'
import { computed, onActivated, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'
import ExportDiagnosticsButton from '@/components/common/ExportDiagnosticsButton.vue'
import RemoteImage from '@/components/common/RemoteImage.vue'
import SettingModalShell from '@/components/settings/SettingModalShell.vue'
import { navigationEngine } from '@/navigation/core'
import { Focusable } from '@/navigation/core/vue'
import { rpc } from '@/services/rpc'
import AlbumVideoPlayer from './AlbumVideoPlayer.vue'
import { formatDate, useLibraryFocusFallback } from './library-view'
import LibraryRefresh from './LibraryRefresh.vue'
import LibrarySelectControl from './LibrarySelectControl.vue'
import { coveredMediaRange } from './media-range'
import { libraryAccountId, libraryEpoch, useLibraryPage } from './use-library-query'

const props = withDefaults(defineProps<{ xboxTitleId?: string }>(), { xboxTitleId: '' })
interface MediaView extends LibraryMedia { pageToken?: string, local?: boolean }
const { t } = useI18n()
const route = useRoute()
const router = useRouter()
async function load(kind: MediaKind, continuation?: string): Promise<QueryResult<LibraryPage<MediaView>>> {
  const result = await rpc.data.getMedia({ kind, continuation })
  return { ...result, data: { ...result.data, items: result.data.items.map(item => ({ ...item, pageToken: continuation })) } }
}
const screenshots = useLibraryPage(() => 'media:screenshot', token => load('screenshot', token), m => m.id)
const clips = useLibraryPage(() => 'media:clip', token => load('clip', token), m => m.id)
const localItems = ref<MediaView[]>([])
const localBusy = ref(false)
const localError = ref('')
const sourceFilter = ref('all')
let localRevision = 0
async function refreshLocal() {
  if (localBusy.value)
    return
  const revision = ++localRevision
  localBusy.value = true
  localError.value = ''
  try {
    const result = await rpc.data.getLocalMedia()
    if (revision === localRevision) {
      localItems.value = result.map((item) => {
        const url = convertFileSrc(item.filePath)
        return { ...item, local: true, url, thumbnailUrl: item.kind === 'screenshot' ? url : null }
      })
    }
  }
  catch (error) {
    if (revision === localRevision)
      localError.value = error instanceof Error ? error.message : t('library.album.localLoadFailed')
  }
  finally {
    if (revision === localRevision)
      localBusy.value = false
  }
}
onMounted(refreshLocal)
onActivated(refreshLocal)
const sourceOptions = computed(() => [
  { value: 'all', label: t('library.album.allSources') },
  { value: 'local', label: t('library.album.localSource') },
  { value: 'xbox', label: t('library.album.xboxSource') },
])
const filter = ref('all')
const gameFilter = ref('')
const preview = ref<MediaView | null>(null)
const previewError = ref('')
const previewBusy = ref(false)
const previewImageLoaded = ref(false)
const saveBusy = ref(false)
const mediaAction = ref<'save' | 'share'>('save')
const saveMessage = ref('')
const items = computed(() => [
  ...(sourceFilter.value !== 'xbox' ? localItems.value : []),
  ...(sourceFilter.value !== 'local' ? coveredMediaRange([...(filter.value !== 'clip' ? [{ page: screenshots.state.value.value, failed: !!screenshots.state.value.error }] : []), ...(filter.value !== 'screenshot' ? [{ page: clips.state.value.value, failed: !!clips.state.value.error }] : [])]) : []),
].sort((a, b) => (b.capturedAt ?? '').localeCompare(a.capturedAt ?? '')))
const games = computed(() => [...new Map(items.value.filter(m => m.xboxTitleId).map(m => [m.xboxTitleId!, m.titleName])).entries()])
const gameOptions = computed(() => [{ value: '', label: t('library.album.allGames') }, ...games.value.map(([value, label]) => ({ value, label }))])
const mediaTypeOptions = computed(() => [
  { value: 'all', label: t('library.album.filterAll') },
  { value: 'screenshot', label: t('library.album.screenshot') },
  { value: 'clip', label: t('library.album.clip') },
])
const visible = computed(() => items.value.filter(m => (filter.value === 'all' || m.kind === filter.value) && (!props.xboxTitleId || m.xboxTitleId === props.xboxTitleId) && (!gameFilter.value || m.xboxTitleId === gameFilter.value)))
const busy = computed(() => (sourceFilter.value !== 'xbox' && localBusy.value) || (sourceFilter.value !== 'local' && (screenshots.state.value.loading || clips.state.value.loading)))
const moreAvailable = computed(() => sourceFilter.value !== 'local' && (screenshots.state.value.value?.continuation || clips.state.value.value?.continuation))
useLibraryFocusFallback(() => ['album.filter', ...visible.value.map(m => `album.${m.kind}.${m.id}`), ...(moreAvailable.value ? ['album.more'] : [])])
async function refresh() {
  await Promise.allSettled([refreshLocal(), ...(sourceFilter.value !== 'local' ? [screenshots.refresh(), clips.refresh()] : [])])
}
async function more() {
  await Promise.allSettled([screenshots.more(), clips.more()])
}
let renewal = 0
let previewRevision = 0
let saveRevision = 0
let automaticRetried = false
async function renew() {
  const current = preview.value
  if (!current || previewBusy.value)
    return
  const generation = ++renewal
  const epoch = libraryEpoch.value
  previewBusy.value = true
  previewError.value = ''
  try {
    if (current.local) {
      const result = (await rpc.data.getLocalMedia()).find(item => item.id === current.id)
      if (!result)
        throw new Error(t('library.album.localMissing'))
      if (generation === renewal) {
        const url = convertFileSrc(result.filePath)
        preview.value = { ...result, local: true, url, thumbnailUrl: result.kind === 'screenshot' ? url : null }
      }
      return
    }
    const result = await rpc.data.resolveMedia({ id: current.id, kind: current.kind, continuation: current.pageToken })
    if (generation === renewal && epoch === libraryEpoch.value && result.accountId === libraryAccountId.value)
      preview.value = { ...result.data, pageToken: current.pageToken }
  }
  catch (error) {
    if (generation === renewal)
      previewError.value = error instanceof Error ? error.message : t('library.album.resourceUnavailable')
  }
  finally {
    if (generation === renewal)
      previewBusy.value = false
  }
}
function failed() {
  if (!automaticRetried) {
    automaticRetried = true
    void renew()
  }
  else {
    previewError.value = t('library.album.resourceRetry')
  }
}
function open(item: MediaView) {
  previewRevision++
  renewal++
  saveRevision++
  previewBusy.value = saveBusy.value = false
  preview.value = item
  previewImageLoaded.value = false
  previewError.value = ''
  saveMessage.value = ''
  automaticRetried = false
  if (!item.url || (item.expiresAt && new Date(item.expiresAt).getTime() < Date.now() + 30_000))
    void renew()
}
function close() {
  previewRevision++
  saveRevision++
  preview.value = null
  renewal++
  previewBusy.value = false
  saveBusy.value = false
}
const previewIndex = computed(() => preview.value ? visible.value.findIndex(item => item.id === preview.value!.id && item.kind === preview.value!.kind) : -1)
function stepPreview(delta: number) {
  if (saveBusy.value || !visible.value.length || previewIndex.value < 0)
    return
  const next = visible.value[(previewIndex.value + delta + visible.value.length) % visible.value.length]
  if (next)
    open(next)
}
let disposePreviewSwitch: (() => void) | undefined
function handlePreviewKeydown(event: KeyboardEvent) {
  if (!preview.value || visible.value.length <= 1 || event.defaultPrevented || !navigationEngine.isTopmostScope('album.preview'))
    return
  if (event.key === 'ArrowLeft') {
    event.preventDefault()
    stepPreview(-1)
  }
  else if (event.key === 'ArrowRight') {
    event.preventDefault()
    stepPreview(1)
  }
}
function teardownPreviewListeners() {
  if (typeof window !== 'undefined')
    window.removeEventListener('keydown', handlePreviewKeydown)
  disposePreviewSwitch?.()
  disposePreviewSwitch = undefined
}
watch(() => !!preview.value, (isOpen) => {
  teardownPreviewListeners()
  if (isOpen && typeof window !== 'undefined') {
    window.addEventListener('keydown', handlePreviewKeydown)
    disposePreviewSwitch = navigationEngine.onPageSwitch((direction) => {
      if (preview.value && visible.value.length > 1 && navigationEngine.isTopmostScope('album.preview'))
        stepPreview(direction === 'next' ? 1 : -1)
    })
  }
})
onDeactivated(() => {
  localRevision++
  localBusy.value = false
  teardownPreviewListeners()
  close()
})
onBeforeUnmount(() => {
  localRevision++
  teardownPreviewListeners()
})
watch(libraryEpoch, close)
watch(() => route.fullPath, close)
async function save(action: 'save' | 'share' = 'save') {
  const current = preview.value
  if (!current || saveBusy.value)
    return
  const epoch = libraryEpoch.value
  const session = previewRevision
  const request = ++saveRevision
  const currentPreview = () => request === saveRevision && session === previewRevision && epoch === libraryEpoch.value && preview.value?.id === current.id && preview.value?.kind === current.kind
  saveBusy.value = true
  mediaAction.value = action
  saveMessage.value = ''
  try {
    let message: string
    if (action === 'share') {
      await rpc.data.shareMedia({ id: current.id, kind: current.kind, local: current.local === true, continuation: current.pageToken })
      message = t('library.album.shareOpened')
    }
    else if (current.local) {
      const result = await rpc.data.exportLocalMedia({ id: current.id })
      message = t(result.saved ? 'library.album.saved' : 'library.album.saveCancelled')
    }
    else {
      await rpc.data.downloadMedia({ id: current.id, kind: current.kind, continuation: current.pageToken })
      message = t('library.album.downloaded')
    }
    if (!currentPreview())
      return
    saveMessage.value = message
    if (!current.local)
      await refreshLocal()
  }
  catch (error) {
    if (currentPreview())
      saveMessage.value = error instanceof Error ? error.message : t(action === 'share' ? 'library.album.shareFailed' : 'library.album.saveFailed')
  }
  finally {
    if (request === saveRevision)
      saveBusy.value = false
  }
}
async function openDirectory() {
  try {
    await rpc.data.openLocalMediaDirectory()
  }
  catch (error) { localError.value = error instanceof Error ? error.message : t('library.album.localLoadFailed') }
}
function openGame() {
  const current = preview.value
  if (!current?.xboxTitleId)
    return
  close()
  void router.push({ name: 'my-game', params: { xboxTitleId: current.xboxTitleId }, query: { tab: 'album', from: route.fullPath } })
}
</script>

<template>
  <section class="library-stack" :aria-label="t('library.album.aria')" :aria-busy="busy">
    <header class="library-toolbar">
      <h1 class="library-section-title">
        {{ t('library.album.title') }}
      </h1><span class="library-caption">{{ t('library.album.subtitle') }}</span><LibraryRefresh id="album.refresh" :busy="busy" @refresh="refresh" />
    </header>
    <template v-for="(source, index) in [screenshots.state.value, clips.state.value]" :key="index">
      <p v-if="source.error && sourceFilter !== 'local'" class="library-notice" role="alert">
        {{ t('library.album.sourceError', { kind: t(index ? 'library.album.clip' : 'library.album.screenshot'), error: source.error }) }} <ExportDiagnosticsButton :id="`album.error.export.${index}`" scope-id="app.shell" :issue-id="source.issueId" /> <LibraryRefresh :id="`album.retry.${index}`" :busy="source.loading" @refresh="index ? clips.refresh() : screenshots.refresh()" />
      </p>
    </template>
    <p v-if="localError && sourceFilter !== 'xbox'" class="library-notice" role="alert">
      {{ localError }}
    </p>
    <div class="library-toolbar">
      <LibrarySelectControl id="album.source" v-model="sourceFilter" :label="t('library.album.source')" :options="sourceOptions" />
      <Focusable id="album.open-directory" as="button" class="library-control" @click="openDirectory">
        {{ t('library.album.openDirectory') }}
      </Focusable>
      <LibrarySelectControl id="album.filter" v-model="filter" :label="t('library.album.mediaType')" :options="mediaTypeOptions" /><LibrarySelectControl v-if="!xboxTitleId" id="album.game-filter" v-model="gameFilter" :label="t('library.album.gameFilter')" :options="gameOptions" /><span class="library-caption">{{ t('library.album.rangeSummary', { count: items.length }) }}</span>
    </div>
    <div v-if="busy && !items.length" class="album-grid" role="status" :aria-label="t('library.album.loading')">
      <div v-for="item in 6" :key="item" class="album-card album-card--skeleton" aria-hidden="true">
        <span class="ui-skeleton library-skeleton-media" />
        <span class="ui-skeleton ui-skeleton-line" style="width: 68%; margin-top: 10px" />
        <span class="ui-skeleton ui-skeleton-line ui-skeleton-line--sm" style="width: 44%; margin-top: 6px" />
      </div>
    </div>
    <div v-else-if="visible.length" class="album-grid">
      <Focusable v-for="item in visible" :id="`album.${item.kind}.${item.id}`" :key="`${item.kind}:${item.id}`" as="button" type="button" class="album-card" :aria-label="`${item.titleName} ${t(item.kind === 'clip' ? 'library.album.clip' : 'library.album.screenshot')}`" @click="open(item)">
        <span class="album-card__media"><RemoteImage class="album-card__art" :src="item.thumbnailUrl" /><span v-if="item.kind === 'clip'" class="album-card__duration">▶ {{ t('library.album.durationSeconds', { seconds: item.durationSeconds ?? '—' }) }}</span></span><strong>{{ item.titleName }}</strong><span class="library-caption">{{ formatDate(item.capturedAt) }} · {{ t(item.local ? 'library.album.localSource' : 'library.album.xboxSource') }}</span>
      </Focusable>
    </div>
    <p v-else class="library-state">
      {{ items.length ? t('library.emptyFilter') : t('library.album.empty') }}
    </p>
    <Focusable v-if="moreAvailable" id="album.more" as="button" class="library-control" :busy="busy" @click="more">
      {{ t('library.loadMore') }}
    </Focusable>
    <SettingModalShell :open="!!preview" scope-id="album.preview" :title="preview?.titleName ?? t('library.album.previewTitle')" :eyebrow="t('library.album.aria')" width="min(100%, 1000px)" default-focus-id="album.preview.close" :busy="saveBusy" @close="close">
      <template v-if="preview">
        <AlbumVideoPlayer v-if="preview.kind === 'clip' && preview.url" :src="preview.url" :busy="previewBusy || saveBusy" @error="failed" @operation-error="previewError = $event" />
        <div v-else class="album-preview__stage" :data-loaded="previewImageLoaded || undefined">
          <img v-if="preview.thumbnailUrl" class="album-preview__placeholder" :src="preview.thumbnailUrl" alt="" aria-hidden="true">
          <img v-if="preview.url" :key="preview.url" class="album-preview__image" :class="{ 'is-loaded': previewImageLoaded }" :src="preview.url" :alt="preview.titleName" loading="eager" decoding="async" @load="previewImageLoaded = true" @error="failed">
        </div>
        <p class="library-copy">
          {{ t(preview.kind === 'clip' ? 'library.album.clip' : 'library.album.screenshot') }} · {{ formatDate(preview.capturedAt) }}
        </p><p v-if="previewError" class="library-notice" role="alert">
          {{ previewError }}
        </p><p v-if="saveMessage" class="library-copy" role="status">
          {{ saveMessage }}
        </p>
      </template>
      <template #footer>
        <div class="library-actions album-preview__footer">
          <div v-if="visible.length > 1 && previewIndex >= 0" class="album-preview__pager">
            <Focusable id="album.preview.previous" as="button" type="button" class="library-control" :aria-label="t('xcloudUx.previousImage')" :busy="saveBusy" @click="stepPreview(-1)">
              ←
            </Focusable>
            <span class="library-caption">{{ previewIndex + 1 }} / {{ visible.length }}</span>
            <Focusable id="album.preview.next" as="button" type="button" class="library-control" :aria-label="t('xcloudUx.nextImage')" :busy="saveBusy" @click="stepPreview(1)">
              →
            </Focusable>
          </div>
          <LibraryRefresh id="album.preview.refresh" :busy="previewBusy || saveBusy" @refresh="renew" /><Focusable id="album.preview.save" as="button" class="library-control" :busy="saveBusy || previewBusy" @click="save()">
            {{ t(saveBusy && mediaAction === 'save' ? 'library.album.saving' : preview?.local ? 'library.album.exportCopy' : 'library.album.downloadSave') }}
          </Focusable><Focusable id="album.preview.share" as="button" class="library-control" :busy="saveBusy || previewBusy" @click="save('share')">
            {{ t(saveBusy && mediaAction === 'share' ? 'library.album.sharing' : 'library.album.share') }}
          </Focusable><Focusable v-if="preview?.xboxTitleId && !xboxTitleId" id="album.preview.game" as="button" class="library-control" :busy="saveBusy" @click="openGame">
            {{ t('library.album.openGame') }}
          </Focusable>
        </div>
      </template>
    </SettingModalShell>
  </section>
</template>

<style scoped>
.album-grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(min(240px,100%),1fr)); gap:16px; }
.album-card { padding:0; min-width:0; background:transparent; border:1px solid transparent; border-radius:var(--ui-radius-md); text-align:left; color:var(--color-text-primary); cursor:pointer; }
.album-card__media { display:block; position:relative; aspect-ratio:16/9; overflow:hidden; border-radius:var(--ui-radius-md); background:var(--ui-material-glass); }
.album-card__art { width:100%; height:100%; }
.album-card__duration { position:absolute; right:8px; bottom:8px; color:var(--color-text-on-media); background:color-mix(in srgb,var(--neutral-0) 88%,transparent); padding:4px 8px; border-radius:var(--ui-radius-md); font-size:var(--ui-text-body-sm); line-height:var(--ui-line-height-default); font-weight:var(--ui-font-weight-medium); }
.album-card strong { display:block; font-size:var(--ui-text-body-md); line-height:var(--ui-line-height-default); font-weight:var(--ui-font-weight-medium); margin:8px 0 4px; overflow-wrap:anywhere; }
.album-card[data-focused='true'] { box-shadow:var(--shadow-xbox-focus); }
.album-preview__stage { position:relative; width:100%; height:min(56dvh, 520px); overflow:hidden; border-radius:var(--ui-radius-lg); background:var(--ui-media-hero-bg); border:1px solid var(--color-border-subtle); }
.album-preview__placeholder { position:absolute; inset:0; width:100%; height:100%; object-fit:contain; opacity:.7; filter:blur(2px); transform:scale(1.01); }
.album-preview__image { position:relative; z-index:1; display:block; width:100%; height:100%; object-fit:contain; opacity:0; transition:opacity 180ms ease-out; }
.album-preview__image.is-loaded { opacity:1; }
.album-preview__footer { width:100%; }
.album-preview__pager { display:inline-flex; align-items:center; gap:var(--space-8); margin-right:auto; font-variant-numeric:tabular-nums; }
</style>
