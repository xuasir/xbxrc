import { describe, expect, it } from 'vitest'
import zh from '../../i18n/locales/zh.json'
import { renderStateLabel } from './render-state'

function t(key: string): string {
  return key.split('.').reduce<any>((value, part) => value[part], zh)
}

describe('原生呈现状态标签', () => {
  it('shows actual native effects, source-only state and unbound preparation', () => {
    expect(renderStateLabel({ engine: null, superResolution: false, pending: true }, t)).toBe('准备中')
    expect(renderStateLabel({ engine: 'passthrough', superResolution: true, sharpening: 'soft', pending: false }, t)).toBe('SR · 锐化柔和')
    expect(renderStateLabel({ engine: 'passthrough', superResolution: false, pending: false }, t)).toBe('原画')
  })
  it.each([['performance', '渲染掉帧'], ['unsupported', '设备限制'], ['failed', '渲染异常']] as const)('shows native fallback reason %s', (reason, label) => {
    expect(renderStateLabel({ engine: 'compatibility', superResolution: false, pending: false, fallbackReason: reason }, t)).toBe(`渲染降级已开启 · ${label}`)
  })
})
