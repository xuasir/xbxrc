<script setup lang="ts">
import { inputController } from '@shared/gamepad/runtime'
import { onBeforeUnmount, onMounted, watch } from 'vue'
import xboxLogoIcon from '@/assets/nav/xbox-logo.svg'
import { navigationEngine } from '@/navigation/core'
import { Focusable } from '@/navigation/core/vue'
import { createXboxButtonPress } from './xbox-button-press'

const props = defineProps<{ id: string, label: string, disabled?: boolean }>()
const emit = defineEmits<{ shortPress: [], longPress: [], engage: [] }>()
const press = createXboxButtonPress(() => emit('shortPress'), () => emit('longPress'))
let source: 'pointer' | 'navigation' | 'keyboard' | null = null
let suppressClick = false
let pointerId: number | null = null
let disposeInput: (() => void) | undefined
function cancel() {
  press.cancel()
  source = null
  pointerId = null
}
function start(next: typeof source) {
  if (props.disabled || source)
    return
  suppressClick = true
  source = next
  emit('engage')
  press.start()
}
function pointerDown(event: PointerEvent) {
  if (event.button !== 0 || props.disabled || source)
    return
  event.preventDefault()
  const button = event.currentTarget as HTMLElement
  navigationEngine.focusElement(button, false)
  button.setPointerCapture(event.pointerId)
  pointerId = event.pointerId
  start('pointer')
}
function pointerUp(event: PointerEvent) {
  if (source === 'pointer' && pointerId === event.pointerId) {
    press.release()
    cancel()
  }
}
function navigationAction(event: Event) {
  event.preventDefault()
  start('navigation')
}
function keyDown(event: KeyboardEvent) {
  if (event.key === ' ' || event.key === 'Enter') {
    event.preventDefault()
    if (!event.repeat)
      start('keyboard')
  }
}
function keyUp(event: KeyboardEvent) {
  if (source === 'keyboard' && (event.key === ' ' || event.key === 'Enter')) {
    event.preventDefault()
    press.release()
    cancel()
  }
}
function click() {
  if (!suppressClick && !props.disabled)
    emit('shortPress')
  suppressClick = false
}
function consumeCompletedClick(event: MouseEvent) {
  if (!suppressClick)
    return
  // 松开已输出按键；在 Focusable 接收 click 前消费浏览器补发事件，保持串流焦点交接。
  suppressClick = false
  event.preventDefault()
  event.stopImmediatePropagation()
}
watch(() => props.disabled, disabled => disabled && cancel())
onMounted(() => {
  disposeInput = inputController.subscribe((snapshot) => {
    if (source !== 'navigation')
      return
    if (snapshot.owner !== 'ui' || snapshot.exclusiveCapture) {
      cancel()
    }
    else if (snapshot.uiState.buttons.south <= 0.5) {
      press.release()
      cancel()
    }
  })
})
onBeforeUnmount(() => {
  cancel()
  disposeInput?.()
})
</script>

<template>
  <Focusable :id="id" as="button" type="button" class="stream-page__chrome stream-xbox-button" :disabled="disabled" :aria-label="label" :title="label" @pointerdown="pointerDown" @pointerup="pointerUp" @pointercancel="cancel" @lostpointercapture="cancel" @blur="cancel" @keydown="keyDown" @keyup="keyUp" @nav-action="navigationAction" @click.capture="consumeCompletedClick" @click="click">
    <img class="stream-xbox-button__icon" :src="xboxLogoIcon" alt="" aria-hidden="true">
  </Focusable>
</template>

<style scoped>
.stream-xbox-button { display: inline-flex; align-items: center; justify-content: center; border-radius: var(--ui-radius-pill); cursor: pointer; touch-action: none; user-select: none; }
.stream-xbox-button__icon { width: var(--ui-size-icon-lg); height: var(--ui-size-icon-lg); filter: var(--ui-nav-icon-filter); pointer-events: none; }
</style>
