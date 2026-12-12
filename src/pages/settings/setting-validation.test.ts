import { CONFIG_FIELD_DEFINITIONS } from '@shared/config/domain-definition'
import { describe, expect, it } from 'vitest'
import { getConfigFieldValue, getSectionsForPage, getSettingEffect, isSettingFieldVisible } from './setting-page-schema'
import { validateCustomTurn, validateSettingNumber } from './setting-validation'

describe('settings numeric contract', () => {
  it.each(['', ' ', '\n'])('rejects empty input %j', value => expect(validateSettingNumber(value)).toBe('required'))
  it.each(['NaN', 'Infinity', 'x'])('rejects non-finite input %s', value => expect(validateSettingNumber(value)).toBe('number'))
  it('validates range and steps against the Rust audio bitrate limit', () => {
    const input = CONFIG_FIELD_DEFINITIONS.audio_bitrate.input
    expect(input?.max).toBe(200)
    expect(validateSettingNumber('200', input)).toBeNull()
    expect(validateSettingNumber('201', input)).toBe('range')
    expect(validateSettingNumber('-1', input)).toBe('range')
    expect(validateSettingNumber('1.5', input)).toBe('step')
    expect(validateSettingNumber('0.3', { min: 0.1, step: 0.1 })).toBeNull()
  })
})

describe('custom TURN configuration', () => {
  const draft = { server_url: 'turn:relay.example.com:3478', server_username: 'user', server_credential: 'secret' }
  it.each(['server_url', 'server_username', 'server_credential'])('requires %s', key => expect(validateCustomTurn({ ...draft, [key]: ' ' })).toBe('incomplete'))
  it.each(['turn:relay.example.com:3478', 'turns:relay.example.com:5349?transport=tcp', 'turn:[2001:db8::1]:3478?transport=udp'])('accepts %s', server_url => expect(validateCustomTurn({ ...draft, server_url })).toBeNull())
  it.each(['https://relay.example.com', 'turn://relay.example.com', 'turn:relay.example.com/', 'turn:relay example.com', 'turn:', 'turn:user:secret@relay.example.com', 'turn:relay.example.com/path', 'turn:relay.example.com?transport=http', 'turn:relay.example.com#token'])('rejects %s', server_url => expect(validateCustomTurn({ ...draft, server_url })).toBe('url'))
})

describe('settings organization and effect', () => {
  it('shows manual bitrate only when its own mode is Custom and frame generation sub-options only when enabled', () => {
    const groups = { streaming: { xhome_bitrate_mode: 'Auto', xcloud_bitrate_mode: 'Custom', audio_bitrate_mode: 'Auto', frame_generation_enabled: false } }
    expect(isSettingFieldVisible(groups, 'xhome_bitrate')).toBe(false)
    expect(isSettingFieldVisible(groups, 'xcloud_bitrate')).toBe(true)
    expect(isSettingFieldVisible(groups, 'audio_bitrate')).toBe(false)
    expect(isSettingFieldVisible(groups, 'resolution')).toBe(true)
    expect(isSettingFieldVisible(groups, 'prevent_resolution_drops')).toBe(true)
    expect(isSettingFieldVisible(groups, 'frame_generation_preset')).toBe(false)
    expect(isSettingFieldVisible(groups, 'frame_generation_resolution')).toBe(false)
    const fgEnabled = { streaming: { ...groups.streaming, frame_generation_enabled: true } }
    expect(isSettingFieldVisible(fgEnabled, 'frame_generation_preset')).toBe(true)
    expect(isSettingFieldVisible(fgEnabled, 'frame_generation_resolution')).toBe(true)
  })
  it('flattens picture enhancement and frame generation in streamingExperience without compatibility fallback', () => {
    const streamingSections = getSectionsForPage('streamingExperience')
    expect(streamingSections.map(section => section.key)).toEqual(['resolution', 'pictureEnhancement', 'frameGeneration', 'sound', 'advanced'])
    expect(streamingSections.find(section => section.key === 'resolution')?.items).toContainEqual({ kind: 'field', fieldKey: 'prevent_resolution_drops' })
    expect(streamingSections.find(section => section.key === 'pictureEnhancement')?.items).toEqual([
      { kind: 'field', fieldKey: 'super_resolution_experimental' },
      { kind: 'field', fieldKey: 'picture_sharpening' },
      { kind: 'field', fieldKey: 'picture_color_style' },
      { kind: 'field', fieldKey: 'picture_debanding' },
    ])
    expect(streamingSections.find(section => section.key === 'frameGeneration')?.items).toEqual([
      { kind: 'field', fieldKey: 'frame_generation_enabled' },
      { kind: 'field', fieldKey: 'frame_generation_preset' },
      { kind: 'field', fieldKey: 'frame_generation_resolution' },
    ])
    const allStreamingFields = streamingSections.flatMap(section => section.items)
    expect(allStreamingFields).not.toContainEqual({ kind: 'field', fieldKey: 'render_compatibility_mode' })
    expect(allStreamingFields).not.toContainEqual({ kind: 'field', fieldKey: 'display_options' })
    const groups = { streaming: { render_compatibility_mode: false, display_options: { sharpness: 1, saturation: 105, contrast: 105, brightness: 100, debanding: true } } }
    expect(getConfigFieldValue(groups, 'picture_sharpening')).toBe('soft')
    expect(getConfigFieldValue(groups, 'picture_color_style')).toBe('clear')
    expect(getConfigFieldValue(groups, 'picture_debanding')).toBe(true)
  })
  it('reports authorization, connection, launch, and immediate setting effects', () => {
    expect(getSettingEffect('fullscreen')).toBe('nextLaunch')
    expect(getSettingEffect('resolution')).toBe('nextConnection')
    expect(getSettingEffect('picture_sharpening')).toBe('nextConnection')
    expect(getSettingEffect('picture_color_style')).toBe('nextConnection')
    expect(getSettingEffect('picture_debanding')).toBe('nextConnection')
    expect(getSettingEffect('force_region_ip')).toBe('nextAuthorization')
    expect(getSettingEffect('xcloud_region_name')).toBe('nextConnection')
    expect(getSettingEffect('theme')).toBe('instant')
    expect(getSettingEffect('runtime_trace_mode')).toBe('instant')
    expect(getSectionsForPage('general').flatMap(section => section.items)).not.toContainEqual({ kind: 'field', fieldKey: 'background_keepalive' })
    expect(getSectionsForPage('connectionHost').at(-1)?.items).toContainEqual({ kind: 'action', actionId: 'customTurn' })
  })
})
