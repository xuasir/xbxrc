<script setup lang="ts">
import type { ColorPreset, FrameGenerationPreset, FrameGenerationResolution, RenderControlsValue, SharpeningChoice } from '@shared/config/render-controls'
import { COLOR_PRESETS, colorPresetChoice, copyRenderControls, isDefaultRenderControls, normalizeRenderControls, renderControlsLabel, selectColorPreset, selectSharpening, setDebanding, sharpeningChoice } from '@shared/config/render-controls'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { Focusable } from '@/navigation/core/vue'
import ExportDiagnosticsButton from '../common/ExportDiagnosticsButton.vue'
import SettingModalShell from './SettingModalShell.vue'
import SettingToggleRow from './SettingToggleRow.vue'

interface SettingDisplayOptionsSheetProps {
  open: boolean
  scopeId: string
  title: string
  hint?: string
  currentValue: RenderControlsValue | null
  configurationScope?: 'default' | 'session'
  valueSource?: 'default' | 'session'
  loading?: boolean
  diagnosticIssueId?: string
  error?: string
}

const props = withDefaults(defineProps<SettingDisplayOptionsSheetProps>(), {
  hint: '',
  configurationScope: 'default',
  valueSource: 'default',
})

const emit = defineEmits<{
  (event: 'close'): void
  (event: 'change', value: RenderControlsValue): void
  (event: 'submit', value: RenderControlsValue, saveAsDefault: boolean): void
  (event: 'restoreDefaults'): void
}>()

const { t } = useI18n()
const draft = ref(normalizeRenderControls({}))

const cancelNodeId = computed(() => `${props.scopeId}.cancel`)
const submitNodeId = computed(() => `${props.scopeId}.submit`)
const defaultFocusId = computed(() => `${props.scopeId}.sr`)
const choices: SharpeningChoice[] = ['off', 'soft', 'clear']
const presetKeys: ColorPreset[] = ['standard', 'clear', 'soft']
const fgPresets: FrameGenerationPreset[] = ['lowLatency', 'balanced', 'smooth']
const fgResolutions: FrameGenerationResolution[] = ['auto', '540p', '720p', '1080p']
const selectedLabel = computed(() => renderControlsLabel(draft.value, t))
const activeChoice = computed(() => sharpeningChoice(draft.value))
const activePresetKey = computed<ColorPreset | null>(() => colorPresetChoice(draft.value))
const isOriginalPicture = computed(() => isDefaultRenderControls(draft.value))

function syncDraft(): void {
  draft.value = props.currentValue ? copyRenderControls(props.currentValue) : normalizeRenderControls({})
}

function handleClose(): void {
  if (!props.loading)
    emit('close')
}

function publish(): void {
  emit('change', copyRenderControls(draft.value))
}

function toggleSr(): void {
  if (props.loading)
    return
  draft.value.superResolution = !draft.value.superResolution
  publish()
}

function toggleFrameGeneration(): void {
  if (props.loading)
    return
  draft.value.frameGenerationEnabled = !draft.value.frameGenerationEnabled
  publish()
}

function applyFrameGenerationPreset(preset: FrameGenerationPreset): void {
  if (props.loading)
    return
  draft.value.frameGenerationPreset = preset
  publish()
}

function applyFrameGenerationResolution(resolution: FrameGenerationResolution): void {
  if (props.loading)
    return
  draft.value.frameGenerationResolution = resolution
  publish()
}

function toggleDebanding(): void {
  if (props.loading)
    return
  draft.value = setDebanding(draft.value, !draft.value.displayOptions.debanding)
  publish()
}

function applySharpening(choice: SharpeningChoice): void {
  if (props.loading)
    return
  draft.value = selectSharpening(draft.value, choice)
  publish()
}

function useDefaultRendering(): void {
  if (props.loading)
    return
  draft.value.superResolution = false
  draft.value.frameGenerationEnabled = false
  draft.value.displayOptions = { sharpness: 0, ...COLOR_PRESETS.standard, debanding: false }
  publish()
}

function applyPreset(key: ColorPreset): void {
  if (props.loading)
    return
  draft.value = selectColorPreset(draft.value, key)
  publish()
}

function createPresetNodeId(key: ColorPreset): string {
  return `${props.scopeId}.preset.${key}`
}

function handleSubmit(saveAsDefault = false): void {
  if (!props.loading)
    emit('submit', copyRenderControls(draft.value), props.configurationScope === 'default' || saveAsDefault)
}

watch(
  () => [props.open, props.currentValue] as const,
  () => {
    syncDraft()
  },
  { immediate: true },
)
</script>

<template>
  <SettingModalShell
    :open="props.open"
    :scope-id="props.scopeId"
    :title="props.title"
    :hint="props.hint"
    width="min(100%, 640px)"
    :default-focus-id="defaultFocusId"
    :busy="props.loading"
    @close="handleClose"
  >
    <div class="setting-display-options-sheet__summary">
      <div class="setting-display-options-sheet__summary-copy">
        <p class="setting-display-options-sheet__selected">
          {{ t('setting.renderControls.selected', { mode: selectedLabel }) }}
        </p>
        <p v-if="props.configurationScope === 'session'" class="setting-display-options-sheet__preset-help">
          {{ t(`setting.renderControls.sources.${props.valueSource}`) }}
        </p>
      </div>
      <div class="setting-display-options-sheet__summary-actions">
        <Focusable
          :id="`${props.scopeId}.video`"
          as="button"
          type="button"
          class="setting-panel__action setting-display-options-sheet__compact-action"
          :class="{ 'setting-display-options-sheet__compact-action--muted': isOriginalPicture }"
          :scope-id="props.scopeId"
          :busy="props.loading"
          :on-back="handleClose"
          @click="useDefaultRendering"
        >
          {{ t('setting.renderControls.useDefaultRendering') }}
        </Focusable>
        <Focusable
          v-if="props.configurationScope === 'session'"
          :id="`${props.scopeId}.restore`"
          as="button"
          type="button"
          class="setting-panel__action setting-display-options-sheet__compact-action"
          :scope-id="props.scopeId"
          :busy="props.loading"
          :on-back="handleClose"
          @click="emit('restoreDefaults')"
        >
          {{ t('setting.renderControls.restoreDefaults') }}
        </Focusable>
      </div>
    </div>

    <section class="setting-display-options-sheet__section">
      <h3 class="setting-display-options-sheet__group-title">
        {{ t('setting.experience.sections.pictureEnhancement') }}
      </h3>
      <SettingToggleRow
        :id="`${props.scopeId}.sr`"
        :scope-id="props.scopeId"
        :label="t('setting.renderControls.sr')"
        :description="t('setting.renderControls.srHint')"
        :enabled="draft.superResolution"
        :busy="props.loading"
        :on-back="handleClose"
        @confirm="toggleSr"
      />
      <div class="setting-display-options-sheet__field">
        <p class="setting-display-options-sheet__section-title">
          {{ t('setting.renderControls.sharpening') }}
        </p>
        <div class="setting-display-options-sheet__preset-list" role="group" :aria-label="t('setting.renderControls.sharpening')">
          <Focusable
            v-for="choice in choices"
            :id="`${props.scopeId}.sharpening.${choice}`"
            :key="choice"
            as="button"
            type="button"
            class="setting-display-options-sheet__preset"
            :class="{ 'setting-display-options-sheet__preset--active': activeChoice === choice }"
            :aria-pressed="activeChoice === choice"
            :scope-id="props.scopeId"
            :on-back="handleClose"
            :busy="props.loading"
            @click="applySharpening(choice)"
          >
            {{ t(`setting.renderControls.choices.${choice}`) }}
          </Focusable>
        </div>
        <p class="setting-display-options-sheet__preset-help">
          {{ t('setting.renderControls.sharpeningHint') }}
        </p>
      </div>
      <div class="setting-display-options-sheet__field">
        <p class="setting-display-options-sheet__section-title">
          {{ t('setting.renderControls.colors.title') }}
        </p>
        <div class="setting-display-options-sheet__preset-list" role="group" :aria-label="t('setting.renderControls.colors.title')">
          <Focusable
            v-for="presetKey in presetKeys"
            :id="createPresetNodeId(presetKey)"
            :key="presetKey"
            as="button"
            type="button"
            class="setting-display-options-sheet__preset"
            :class="{ 'setting-display-options-sheet__preset--active': activePresetKey === presetKey }"
            :aria-pressed="activePresetKey === presetKey"
            :scope-id="props.scopeId"
            :on-back="handleClose"
            :busy="props.loading"
            @click="applyPreset(presetKey)"
          >
            {{ t(`setting.renderControls.colors.${presetKey}`) }}
          </Focusable>
        </div>
      </div>
      <SettingToggleRow
        :id="`${props.scopeId}.debanding`"
        :scope-id="props.scopeId"
        :label="t('setting.renderControls.debanding')"
        :description="t('setting.renderControls.debandingHint')"
        :enabled="draft.displayOptions.debanding === true"
        :busy="props.loading"
        :on-back="handleClose"
        @confirm="toggleDebanding"
      />
    </section>

    <section class="setting-display-options-sheet__section">
      <h3 class="setting-display-options-sheet__group-title">
        {{ t('setting.experience.sections.frameGeneration') }}
      </h3>
      <SettingToggleRow
        :id="`${props.scopeId}.frameGeneration`"
        :scope-id="props.scopeId"
        :label="t('setting.renderControls.frameGeneration')"
        :description="t('setting.renderControls.frameGenerationHint')"
        :enabled="draft.frameGenerationEnabled"
        :busy="props.loading"
        :on-back="handleClose"
        @confirm="toggleFrameGeneration"
      />
      <div v-if="draft.frameGenerationEnabled" class="setting-display-options-sheet__subpanel">
        <div class="setting-display-options-sheet__field">
          <p class="setting-display-options-sheet__section-title">
            {{ t('setting.renderControls.frameGenerationPreset') }}
          </p>
          <div class="setting-display-options-sheet__preset-list" role="group" :aria-label="t('setting.renderControls.frameGenerationPreset')">
            <Focusable
              v-for="preset in fgPresets"
              :id="`${props.scopeId}.fgPreset.${preset}`"
              :key="preset"
              as="button"
              type="button"
              class="setting-display-options-sheet__preset"
              :class="{ 'setting-display-options-sheet__preset--active': draft.frameGenerationPreset === preset }"
              :aria-pressed="draft.frameGenerationPreset === preset"
              :scope-id="props.scopeId"
              :on-back="handleClose"
              :busy="props.loading"
              @click="applyFrameGenerationPreset(preset)"
            >
              {{ t(`setting.renderControls.frameGenerationPresets.${preset}`) }}
            </Focusable>
          </div>
          <p class="setting-display-options-sheet__preset-help">
            {{ t('setting.renderControls.frameGenerationPresetHint') }}
          </p>
        </div>
        <div class="setting-display-options-sheet__field">
          <p class="setting-display-options-sheet__section-title">
            {{ t('setting.renderControls.frameGenerationResolution') }}
          </p>
          <div class="setting-display-options-sheet__preset-list setting-display-options-sheet__preset-list--4" role="group" :aria-label="t('setting.renderControls.frameGenerationResolution')">
            <Focusable
              v-for="res in fgResolutions"
              :id="`${props.scopeId}.fgResolution.${res}`"
              :key="res"
              as="button"
              type="button"
              class="setting-display-options-sheet__preset"
              :class="{ 'setting-display-options-sheet__preset--active': draft.frameGenerationResolution === res }"
              :aria-pressed="draft.frameGenerationResolution === res"
              :scope-id="props.scopeId"
              :on-back="handleClose"
              :busy="props.loading"
              @click="applyFrameGenerationResolution(res)"
            >
              {{ t(`setting.renderControls.frameGenerationResolutions.${res}`) }}
            </Focusable>
          </div>
          <p class="setting-display-options-sheet__preset-help">
            {{ t('setting.renderControls.frameGenerationResolutionHint') }}
          </p>
        </div>
      </div>
    </section>

    <template #footer>
      <p v-if="props.error" class="setting-display-options-sheet__error" role="alert">
        {{ props.error }}
        <ExportDiagnosticsButton :id="`${props.scopeId}.export`" :scope-id="props.scopeId" :issue-id="props.diagnosticIssueId" />
      </p>
      <div class="setting-panel__actions">
        <Focusable
          :id="cancelNodeId"
          as="button"
          type="button"
          class="setting-panel__action"
          :busy="props.loading"
          :scope-id="props.scopeId"
          :on-back="handleClose"
          @click="handleClose"
        >
          {{ t('setting.editor.cancel') }}
        </Focusable>

        <Focusable
          v-if="props.configurationScope === 'session'"
          :id="`${props.scopeId}.save-default`"
          as="button"
          type="button"
          class="setting-panel__action setting-display-options-sheet__save-default"
          :busy="props.loading"
          :scope-id="props.scopeId"
          :on-back="handleClose"
          @click="handleSubmit(true)"
        >
          {{ t('setting.renderControls.saveDefaultAndApply') }}
        </Focusable>
        <Focusable
          :id="submitNodeId"
          as="button"
          type="button"
          class="setting-panel__action setting-panel__action--primary"
          :busy="props.loading"
          :scope-id="props.scopeId"
          :on-back="handleClose"
          @click="handleSubmit()"
        >
          {{ props.loading ? t('streamPage.failure.saving') : t(props.configurationScope === 'session' ? 'setting.renderControls.applySession' : 'setting.renderControls.saveDefault') }}
        </Focusable>
      </div>
    </template>
  </SettingModalShell>
</template>

<style scoped src="./setting-layout.css"></style>

<style scoped>
.setting-display-options-sheet__error { color: var(--ui-status-danger); font-size: 13px; margin: 0 0 12px; }
.setting-display-options-sheet__summary {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: var(--ui-space-md);
  padding-bottom: var(--ui-space-md);
  border-bottom: 1px solid color-mix(in srgb, var(--color-text-secondary) 16%, transparent);
}
.setting-display-options-sheet__summary-copy { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
.setting-display-options-sheet__summary-actions { display: flex; align-items: center; flex-wrap: wrap; gap: var(--ui-space-sm); }
.setting-display-options-sheet__compact-action { min-height: 32px; padding: 4px 12px; font-size: var(--ui-settings-row-description-size); }
.setting-display-options-sheet__compact-action--muted { opacity: 0.7; }
.setting-display-options-sheet__selected { margin: 0; color: var(--color-text-primary); font-weight: var(--ui-font-weight-semibold); }
.setting-display-options-sheet__section { display: flex; flex-direction: column; gap: var(--ui-settings-form-gap); margin-top: var(--ui-space-lg); }
.setting-display-options-sheet__group-title {
  margin: 0;
  font-size: var(--ui-settings-section-title-size);
  font-weight: var(--ui-font-weight-semibold);
  color: var(--color-text-secondary);
  letter-spacing: 0.02em;
}
.setting-display-options-sheet__field { display: flex; flex-direction: column; gap: var(--ui-space-xs); }
.setting-display-options-sheet__subpanel {
  display: flex;
  flex-direction: column;
  gap: var(--ui-settings-form-gap);
  padding: var(--ui-space-md);
  border-radius: var(--ui-radius-md);
  background: color-mix(in srgb, var(--ui-settings-choice-bg) 55%, transparent);
}
.setting-display-options-sheet__section-title { margin: 0; font-size: var(--ui-settings-row-label-size); font-weight: var(--ui-font-weight-medium); color: var(--color-text-primary); }
.setting-display-options-sheet__preset-list { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: var(--ui-space-sm); }
.setting-display-options-sheet__preset-list--4 { grid-template-columns: repeat(4, minmax(0, 1fr)); }
.setting-display-options-sheet__preset { position: relative; min-height: var(--ui-settings-control-height); padding: var(--ui-space-sm) var(--ui-settings-control-padding); border: 1px solid transparent; border-radius: var(--ui-radius-md); background: var(--ui-settings-choice-bg); color: var(--color-text-primary); font-size: var(--ui-settings-row-label-size); line-height: var(--ui-line-height-relaxed); font-weight: var(--ui-font-weight-medium); transition: all var(--ui-motion-fast); }
.setting-display-options-sheet__preset--active { background: var(--ui-choice-selected-bg, var(--ui-material-selected)); border-color: var(--ui-choice-selected-border, transparent); }
.setting-display-options-sheet__preset[data-focused='true'] { border-color: transparent; background: var(--ui-material-hover); color: var(--ui-focus-text); box-shadow: var(--shadow-xbox-focus); z-index: 10; }
.setting-display-options-sheet__preset-help { margin: 0; font-size: var(--ui-settings-row-description-size); line-height: var(--ui-line-height-relaxed); color: var(--color-text-secondary); }
@media (max-width: 480px) {
  .setting-display-options-sheet__save-default { order: -1; flex-basis: 100%; }
}
</style>
