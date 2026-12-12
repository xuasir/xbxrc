<script setup lang="ts">
import { inputController } from '@shared/gamepad/runtime'
import { computed, onActivated, onBeforeUnmount, onDeactivated, ref, shallowRef } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import controllerImage from '../../assets/ctrl/series-ctrl-transparent.png'
import ControllerDeviceList from '../../components/navigation/ControllerDeviceList.vue'
import SettingRow from '../../components/settings/SettingRow.vue'

const { t } = useI18n()
const router = useRouter()
const snapshot = shallowRef(inputController.getSnapshot())
const frequency = ref(0)
let lastSequence = snapshot.value.sequence
let sampleCount = 0
let intervalStart = performance.now()
const receive: Parameters<typeof inputController.subscribe>[0] = (next) => {
  snapshot.value = next
  if (next.sampling?.pollingHz !== undefined) {
    frequency.value = Math.round(next.sampling.pollingHz)
    return
  }
  if (next.sequence !== lastSequence) {
    ++sampleCount
    lastSequence = next.sequence
  }
  const now = performance.now()
  if (now - intervalStart >= 1000) {
    frequency.value = Math.round(sampleCount * 1000 / (now - intervalStart))
    sampleCount = 0
    intervalStart = now
  }
}
let dispose = inputController.subscribe(receive)
const device = computed(() => snapshot.value.devices.find(item => item.id === snapshot.value.activeDeviceId))
const rescanning = ref(false)
function startLiveInput(): void {
  void router.push({ name: 'controller-tool', params: { tool: 'live' } })
}
async function rescanDevices(): Promise<void> {
  if (rescanning.value)
    return
  rescanning.value = true
  try {
    await inputController.rescanDevices()
  }
  finally {
    rescanning.value = false
  }
}
function formatConnection(conn?: string): string {
  switch (conn) {
    case 'usb':
      return t('gamepadSettings.connectionUsb')
    case 'bluetooth':
      return t('gamepadSettings.connectionBluetooth')
    case 'wireless-dongle':
      return t('gamepadSettings.connectionWirelessDongle')
    case 'builtin-handheld':
      return t('gamepadSettings.connectionBuiltinHandheld')
    default:
      return '—'
  }
}
function formatBattery(): string {
  if (!device.value || typeof device.value.batteryPercent !== 'number')
    return '—'
  const suffix = device.value.powerState === 'charging' ? t('gamepadSettings.chargingSuffix') : ''
  return `${device.value.batteryPercent}%${suffix}`
}
onActivated(() => {
  dispose()
  intervalStart = performance.now()
  sampleCount = 0
  dispose = inputController.subscribe(receive)
})
onDeactivated(() => {
  dispose()
})
onBeforeUnmount(() => {
  dispose()
})
const details = computed(() => [
  [t('controllerPage.inputSource'), t(snapshot.value.preferences.controlSource === 'keyboard' ? 'gamepadSettings.keyboard' : 'shell.controller')],
  [t('controllerPage.inputOwner'), t(`controllerPage.owners.${snapshot.value.owner}`)],
  [t('gamepadCard.runtime.sampling'), `${frequency.value} Hz`],
  [t('gamepadCard.detailLabels.mapping'), device.value ? t(device.value.standard ? 'gamepadCard.deviceTypes.standard' : 'gamepadSettings.nonstandard') : '—'],
  [t('gamepadCard.deviceCapabilities.rumble'), device.value ? t(device.value.rumble ? 'gamepadCard.values.yes' : 'gamepadCard.values.no') : '—'],
  [t('gamepadSettings.connectionLabel'), formatConnection(device.value?.connection)],
  [t('gamepadSettings.batteryLabel'), formatBattery()],
])
</script>

<template>
  <div class="controller-connection">
    <section class="controller-connection__hero" :aria-label="t('controllerPage.connection')">
      <img :src="controllerImage" :alt="t('shell.controller')" class="controller-connection__art">
      <div class="controller-connection__identity">
        <p class="controller-connection__status" :data-connected="!!device">
          {{ snapshot.devices.length ? t('gamepadCard.connectedSummary', { count: snapshot.devices.length }) : t('gamepadCard.empty') }}
        </p>
        <h2>{{ device?.name || t('gamepadSettings.noDevice') }}</h2>
        <dl class="controller-connection__details">
          <div v-for="[label, value] in details" :key="label">
            <dt>{{ label }}</dt><dd>{{ value }}</dd>
          </div>
        </dl>
      </div>
    </section>
    <section class="controller-connection__section">
      <h2>{{ t('gamepadSettings.device') }}</h2>
      <div class="controller-connection__group">
        <ControllerDeviceList :snapshot="snapshot" scope-id="controller.content" nav-node-base-id="controller.connection" />
        <SettingRow v-if="snapshot.backend === 'native'" id="controller.connection.rescan" scope-id="controller.content" :label="t('gamepadSettings.rescanDevices')" :busy="rescanning" @click="rescanDevices">
          {{ rescanning ? t('gamepadSettings.rescanning') : '' }}
        </SettingRow>
      </div>
    </section>
    <section class="controller-connection__section" :aria-label="t('controllerPage.liveInput')">
      <h2>{{ t('controllerPage.liveInput') }}</h2>
      <div class="controller-connection__group">
        <SettingRow id="controller.connection.liveInput" scope-id="controller.content" :label="t('gamepadSettings.startLiveInput')" select @click="startLiveInput">
          {{ t('gamepadSettings.lockedExit') }}
        </SettingRow>
      </div>
    </section>
    <p v-if="snapshot.error" role="alert" class="controller-connection__error">
      {{ snapshot.error }}
    </p>
  </div>
</template>

<style scoped>
.controller-connection { display: grid; gap: var(--ui-settings-section-gap); width: 100%; max-width: var(--ui-settings-list-max-width); padding: var(--ui-settings-focus-safe) var(--ui-settings-side-padding) var(--ui-settings-focus-tail); }
.controller-connection__hero { display: grid; grid-template-columns: minmax(140px, .58fr) minmax(0, 1fr); align-items: center; gap: 24px; padding: 20px 24px; border: 1px solid var(--ui-border-subtle); border-radius: var(--ui-radius-panel); background: var(--ui-console-hero-bg); backdrop-filter: blur(16px); box-shadow: inset 0 1px 0 var(--ui-material-edge); }
.controller-connection__art { width: 100%; max-width: 220px; justify-self: center; filter: drop-shadow(0 12px 16px color-mix(in srgb, var(--neutral-0) 20%, transparent)); }
.controller-connection__identity { min-width: 0; }
.controller-connection__identity h2 { margin: 6px 0 16px; font-size: 18px; font-weight: var(--ui-font-weight-semibold); line-height: 1.3; overflow-wrap: anywhere; }
.controller-connection__status { display: flex; align-items: center; gap: 8px; color: var(--color-text-secondary); font-size: 12px; }
.controller-connection__status::before { content: ''; flex: 0 0 7px; width: 7px; height: 7px; border-radius: 50%; background: var(--color-text-tertiary); }
.controller-connection__status[data-connected='true']::before { background: var(--ui-status-positive); }
.controller-connection__details { display: grid; grid-template-columns: repeat(auto-fit, minmax(124px, 1fr)); gap: 8px; margin: 0; }
.controller-connection__details div { display: flex; flex-direction: column; gap: 4px; padding: 10px 12px; border-radius: var(--ui-radius-md); background: var(--ui-settings-choice-bg); min-width: 0; }
.controller-connection__details dt { color: var(--color-text-tertiary); font-size: 11px; line-height: 1.3; }
.controller-connection__details dd { margin: 0; color: var(--color-text-primary); font-size: 13px; font-weight: var(--ui-font-weight-medium); line-height: 1.35; font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
.controller-connection__section { display: grid; gap: 8px; min-width: 0; }
.controller-connection__section h2 { margin: 0; padding-inline: 4px; font-size: var(--ui-settings-section-title-size); font-weight: var(--ui-font-weight-semibold); letter-spacing: 0.03em; color: var(--color-text-secondary); }
.controller-connection__group { padding: 6px; border: 1px solid var(--ui-border-subtle); border-radius: var(--ui-radius-panel); background: var(--ui-material-glass); box-shadow: inset 0 1px 0 var(--ui-material-edge), var(--ui-shadow-low); }
.controller-connection__error { color: var(--color-danger); font-size: 13px; }
@media(max-width:1000px) { .controller-connection__hero { gap: 16px; padding: 18px; grid-template-columns: 140px minmax(0,1fr); } }
@media(max-width:700px) { .controller-connection__hero { grid-template-columns: minmax(0,1fr); } .controller-connection__art { width: 170px; } }
</style>
