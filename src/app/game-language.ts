import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'

const preferredGameLanguage = ref('')
export const gameLanguageEpoch = ref(0)

function normalizePreferredGameLanguage(value: unknown): string {
  if (typeof value !== 'string')
    return ''
  const trimmed = value.trim().replaceAll('_', '-')
  if (!trimmed || trimmed.length > 35 || !/^[A-Z0-9-]+$/i.test(trimmed))
    return ''
  return trimmed
}

/**
 * 与 Rust `XcloudService::resolve_catalog_scope_for_preferences` 保持同构：
 * 优先使用 `preferred_game_language`，未设置时再跟随应用界面语言。
 */
export function resolveEffectiveGameLanguage(preferred: string, uiLocale: string): string {
  const normalizedPreferred = normalizePreferredGameLanguage(preferred)
  if (normalizedPreferred)
    return normalizedPreferred
  const lower = uiLocale.trim().replaceAll('_', '-').toLowerCase()
  if (lower.startsWith('zh-tw') || lower.startsWith('zh-hk') || lower.startsWith('zh-mo') || lower.startsWith('zh-hant'))
    return 'zh-TW'
  if (lower.startsWith('zh'))
    return 'zh-CN'
  return 'en-US'
}

export function getPreferredGameLanguage(): string {
  return preferredGameLanguage.value
}

export function syncPreferredGameLanguage(value: unknown): boolean {
  const next = normalizePreferredGameLanguage(value)
  if (next === preferredGameLanguage.value)
    return false
  preferredGameLanguage.value = next
  gameLanguageEpoch.value++
  return true
}

export function bumpGameLanguageEpoch(): void {
  gameLanguageEpoch.value++
}

export function useEffectiveGameLanguage() {
  const { locale } = useI18n()
  return computed(() => resolveEffectiveGameLanguage(preferredGameLanguage.value, String(locale.value ?? 'en')))
}
