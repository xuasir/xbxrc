import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

const ROOT = resolve(__dirname, '../..')

function readText(relativePath: string): string {
  return readFileSync(resolve(ROOT, relativePath), 'utf8')
}

function flattenKeys(node: unknown, prefix = ''): string[] {
  if (!node || typeof node !== 'object' || Array.isArray(node))
    return []
  return Object.entries(node as Record<string, unknown>).flatMap(([key, value]) => {
    const next = prefix ? `${prefix}.${key}` : key
    return value && typeof value === 'object' && !Array.isArray(value)
      ? flattenKeys(value, next)
      : [next]
  })
}

describe('pC 端 UI 设计体系与多语言合同', () => {
  it('tauri 默认窗口尺寸进入 standard 桌面密度并具备最小尺寸保护', () => {
    const config = JSON.parse(readText('src-tauri/tauri.conf.json'))
    const mainWindow = config.app.windows[0]
    expect(mainWindow.width).toBeGreaterThanOrEqual(1280)
    expect(mainWindow.height).toBeGreaterThanOrEqual(800)
    expect(mainWindow.minWidth).toBeGreaterThanOrEqual(960)
    expect(mainWindow.minHeight).toBeGreaterThanOrEqual(640)
  })

  it('design Token 无未定义变量引用，且浅色模式不再由 tokens.css 反向覆写', () => {
    const tokensCss = readText('src/styles/tokens.css')
    const foundationScss = readText('src/styles/_theme-foundation.scss')
    const semanticScss = readText('src/styles/_theme-semantic.scss')
    const aliasScss = readText('src/styles/token-alias.scss')
    const combined = `${tokensCss}\n${semanticScss}\n${aliasScss}`

    const definedVars = new Set(Array.from(combined.matchAll(/(--[a-z0-9-]+)\s*:/gi), m => m[1]))
    const referencedInTokens = Array.from(tokensCss.matchAll(/var\((--[a-z0-9-]+)/gi), m => m[1])
    const missingInTokens = referencedInTokens.filter(name => !definedVars.has(name))
    expect(missingInTokens).toEqual([])

    expect(tokensCss).not.toContain(':root[data-theme=\'light\']')
    expect(tokensCss).toContain('--brand-primary: #007738;')

    // 按钮大号高度 >= 中号高度；body-xl >= body-lg
    const btnMd = Number(aliasScss.match(/--btn-height-md:\s*(\d+)px/)?.[1])
    const btnLg = Number(aliasScss.match(/--btn-height-lg:\s*(\d+)px/)?.[1])
    expect(btnLg).toBeGreaterThanOrEqual(btnMd)

    const bodyLg = Number(foundationScss.match(/\$ui-text-body-lg:\s*(\d+)px/)?.[1])
    const bodyXl = Number(foundationScss.match(/\$ui-text-body-xl:\s*(\d+)px/)?.[1])
    expect(bodyXl).toBeGreaterThanOrEqual(bodyLg)

    // 暗色默认 :root 补齐遮罩与浮层阴影
    const darkRootBlock = semanticScss.slice(0, semanticScss.indexOf(':root[data-ui-density='))
    expect(darkRootBlock).toContain('--ui-scrim-bg:')
    expect(darkRootBlock).toContain('--ui-shadow-overlay:')
  })

  it('中英文多语言键集合完全一致，且核心模板不再含硬编码中文', () => {
    const zh = JSON.parse(readText('src/i18n/locales/zh.json'))
    const en = JSON.parse(readText('src/i18n/locales/en.json'))
    const zhKeys = new Set(flattenKeys(zh))
    const enKeys = new Set(flattenKeys(en))

    expect([...zhKeys].filter(k => !enKeys.has(k))).toEqual([])
    expect([...enKeys].filter(k => !zhKeys.has(k))).toEqual([])
    expect(zh.xcloudPage.searchPlaceholder).not.toContain('人员')

    const auditedTemplates = [
      'src/pages/Home.vue',
      'src/pages/My.vue',
      'src/pages/ConsoleLibrary.vue',
      'src/pages/GameDetail.vue',
      'src/pages/FriendDetail.vue',
      'src/pages/library/AccountPanel.vue',
      'src/pages/library/GameHistoryPanel.vue',
      'src/pages/library/AchievementsPanel.vue',
      'src/pages/library/AlbumPanel.vue',
      'src/pages/library/AlbumVideoPlayer.vue',
      'src/pages/library/LibraryBack.vue',
      'src/pages/library/LibraryRefresh.vue',
    ]

    for (const file of auditedTemplates) {
      const source = readText(file)
      const template = source.match(/<template>([\s\S]*)<\/template>/)?.[1] ?? ''
      const withoutComments = template.replace(/<!--[\s\S]*?-->/g, '')
      expect(withoutComments, `${file} 模板存在硬编码中文`).not.toMatch(/[\u4E00-\u9FA5]/)
    }
  })

  it('pC 串流页亮色模式遵循主题表面与前景对比合同', () => {
    const baseCss = readText('src/styles/base.css')
    const semanticScss = readText('src/styles/_theme-semantic.scss')
    const streamVue = readText('src/pages/Stream.vue')
    const streamChromeCss = readText('src/components/stream/stream-menu-chrome.css')
    const streamTextSheet = readText('src/components/stream/StreamTextSheet.vue')
    const streamMic = readText('src/components/stream/StreamMicrophoneStatus.vue')
    const streamBadge = readText('src/components/stream/StreamBadgeRow.vue')
    const streamNoticeBar = readText('src/components/stream/StreamDiagnosticNoticeBar.vue')

    // 串流透明窗体必须在浅色模式下覆盖浅色表面，避免黑底黑字。
    expect(baseCss).toContain(':root[data-theme=\'light\'] body.stream-ui-window')
    expect(baseCss).toContain(':root[data-theme=\'light\'] #app.stream-ui-window')

    // 浅色沉浸式加载遮罩使用浅色画布而非纯黑 neutral-0。
    const lightRootBlock = semanticScss.slice(semanticScss.indexOf(':root[data-theme=\'light\']'))
    expect(lightRootBlock).toContain('--ui-overlay-immersive-bg: color-mix(in srgb, var(--ui-page-bg)')
    expect(lightRootBlock).not.toContain('--ui-overlay-immersive-bg: color-mix(in srgb, var(--neutral-0)')

    // 串流页及弹层不残留未生效的硬编码 data-theme="dark"。
    expect(streamVue).not.toContain('data-theme="dark"')

    // 角标按钮具备独立底面，避免浅色深色图标落入暗视频画面隐身。
    expect(streamChromeCss).not.toMatch(/\.stream-page__chrome\s*\{[^}]*background:\s*transparent/)

    // 文本输入弹层主按钮需声明 on-primary 前景，避免浅色下绿底黑字。
    expect(streamTextSheet).toMatch(/\.stream-text-sheet__action--primary\s*\{[^}]*color:\s*var\(--brand-on-primary\)/)

    // 浮层胶囊/信息条统一消费 surface-overlay 而非深色 scrim-bg。
    expect(streamMic).not.toContain('background: var(--ui-scrim-bg)')
    expect(streamBadge).not.toContain('background: var(--ui-scrim-bg)')
    expect(streamNoticeBar).not.toContain('background: var(--ui-scrim-bg)')
  })
})
