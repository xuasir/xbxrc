<script setup lang="ts">
withDefaults(defineProps<{ spinning?: boolean }>(), { spinning: false })
</script>

<template>
  <svg
    class="refresh-icon"
    :class="{ 'refresh-icon--spinning': spinning }"
    viewBox="0 0 24 24"
    fill="none"
    stroke="currentColor"
    stroke-width="1.85"
    stroke-linecap="round"
    stroke-linejoin="round"
    aria-hidden="true"
  >
    <path d="M21 12a9 9 0 1 1-2.64-6.36L21 8" />
    <path d="M21 3v5h-5" />
  </svg>
</template>

<style scoped>
.refresh-icon {
  display: block;
  width: 18px;
  height: 18px;
}

.refresh-icon--spinning {
  animation: refresh-icon-spin 900ms linear infinite;
}

@keyframes refresh-icon-spin {
  to {
    transform: rotate(360deg);
  }
}

@media (prefers-reduced-motion: reduce) {
  .refresh-icon--spinning {
    animation: none;
  }
}
</style>
