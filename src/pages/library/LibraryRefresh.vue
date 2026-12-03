<script setup lang="ts">
import { useI18n } from 'vue-i18n'
import RefreshIcon from '@/components/common/RefreshIcon.vue'
import { Focusable } from '@/navigation/core/vue'

defineProps<{ id: string, busy?: boolean }>()
defineEmits<{ refresh: [] }>()
const { t } = useI18n()
</script>

<template>
  <Focusable :id="id" as="button" type="button" class="library-refresh" :class="{ 'library-refresh--busy': busy }" :aria-label="t('library.refresh')" :title="t('library.refresh')" :aria-busy="busy" :busy="busy" @click="$emit('refresh')">
    <RefreshIcon :spinning="busy" />
  </Focusable>
</template>

<style scoped>
.library-refresh { display:grid; place-items:center; flex:0 0 36px; width:36px; height:36px; padding:8px; border:1px solid transparent; border-radius:var(--ui-radius-md); background:transparent; color:var(--color-text-primary); cursor:pointer; }
.library-refresh:disabled { opacity:.5; cursor:default; }
.library-refresh:hover:enabled { background:var(--ui-material-hover); }
.library-refresh[data-focused='true'] { color:var(--ui-focus-text); background:var(--ui-material-hover); box-shadow:var(--shadow-xbox-focus); }
</style>
