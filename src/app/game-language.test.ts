import { describe, expect, it } from 'vitest'
import { gameLanguageEpoch, getPreferredGameLanguage, resolveEffectiveGameLanguage, syncPreferredGameLanguage } from './game-language'

describe('game language resolution contract', () => {
  it('prefers explicit preferred_game_language over application locale', () => {
    expect(resolveEffectiveGameLanguage('zh-CN', 'en')).toBe('zh-CN')
    expect(resolveEffectiveGameLanguage('zh-TW', 'en')).toBe('zh-TW')
    expect(resolveEffectiveGameLanguage('ja-JP', 'zh')).toBe('ja-JP')
    expect(resolveEffectiveGameLanguage('en-GB', 'zh-CN')).toBe('en-GB')
    expect(resolveEffectiveGameLanguage(' zh_CN ', 'en')).toBe('zh-CN')
  })

  it('falls back to application locale when preferred_game_language is empty', () => {
    expect(resolveEffectiveGameLanguage('', 'zh')).toBe('zh-CN')
    expect(resolveEffectiveGameLanguage('', 'zh-CN')).toBe('zh-CN')
    expect(resolveEffectiveGameLanguage('', 'zh-TW')).toBe('zh-TW')
    expect(resolveEffectiveGameLanguage('', 'zh_HK')).toBe('zh-TW')
    expect(resolveEffectiveGameLanguage('', 'en')).toBe('en-US')
    expect(resolveEffectiveGameLanguage('', '')).toBe('en-US')
  })

  it('tracks reactive epoch changes when preferred_game_language changes', () => {
    syncPreferredGameLanguage('')
    const before = gameLanguageEpoch.value
    expect(syncPreferredGameLanguage('ja-JP')).toBe(true)
    expect(getPreferredGameLanguage()).toBe('ja-JP')
    expect(gameLanguageEpoch.value).toBe(before + 1)
    expect(syncPreferredGameLanguage('ja-JP')).toBe(false)
    expect(gameLanguageEpoch.value).toBe(before + 1)
    syncPreferredGameLanguage('')
  })
})
