# PC 端 UI 设计体系、内容排布与交互体验综合治理 Report

> 说明：本 Report 总结 `2026-12-03-pc-ui-design-ux-refinement` 工程交付与自动化验证结果；桌面实机视觉与交互手感按仓库约定交由用户手动验收。

## Summary

- Related RFC: [`docs/rfcs/2026-12-03-pc-ui-design-ux-refinement.md`](../rfcs/2026-12-03-pc-ui-design-ux-refinement.md)
- 按用户确认的决策（保持原生 `Visible` 标题栏、登录页补充品牌与快捷切换、按 `M1 → M2 → M3 → M4` 连续推进），完成了桌面窗口约束、Design Token 单一真源收敛、全量 `Home/My/Library` i18n 补齐、排版/浮层/缓存修复、云游戏排布与双模态键鼠手柄交互加固，以及启动防闪烁与遗留空壳清理。

## Delivered

- **M1（窗口尺寸、Token 真源与全量 i18n）**：
  - `src-tauri/tauri.conf.json` 默认窗口调整为 `1280×800` 并新增 `minWidth: 960` / `minHeight: 640`，避免 PC 首屏直接落入 `narrow` 密度。
  - `tokens.css` 补齐缺失的 `--font-size-*` / `--font-weight-*`、统一品牌绿为 `#007738` / `#008746`、移除与 `token-alias.scss` 冲突的 `:root[data-theme='light']` 覆盖；`_theme-foundation.scss` 修正间距阶梯重复与 `$ui-text-body-xl < $ui-text-body-lg`；`token-alias.scss` 修正 `--btn-height-lg`（`48px >= 44px`）并补全浅色差异项；`_theme-semantic.scss` 补齐暗色 `:root` 缺失的 `--ui-scrim-bg` / `--ui-shadow-overlay`，抬升 `compact`/`narrow` 过小字号，并抽离媒体卡片与手柄四色语义 Token。
  - 清理 `GameCard.vue`、`CloudGameDetail.vue`、`GamepadMappingDiagram.vue`、`GamepadDiagramEditor.vue`、`ControllerConnectionSection.vue` 中的硬编码色值。
  - 将 `Home.vue`、`My.vue`、`ConsoleLibrary.vue`、`GameDetail.vue`、`FriendDetail.vue`、`src/pages/library/*` 全面接入 `useI18n()` / `i18n.global.t`，在 `zh.json` / `en.json` 补齐对应键并修正云游戏搜索占位文案（移除“人员”误导）。
- **M2（排版语义、串流浮层、用户菜单与缓存收敛）**：
  - `SettingSidebar.vue` 标题由 `<h1>` 调整为 `role="heading" aria-level="2"`，消除双 `<h1>`；`XCloud.vue` 主标题改为 `<h1>` 并为 `prefs.error` 增加错误提示样式；统一 `Home`/`XCloud`/`CloudGameDetail`/`library.scss` 标题字重与可读字号底线（`CloudGameDetail` 同步采用 `--ui-material-glass`、标准圆角刻度、`--color-danger` 错误条与 `useShellPageHints`）。
  - `StreamActionSheet.vue` 合并重复 `<style scoped>`、修复 `.stream-action-sheet__hint` 16px 对齐错位、补齐鼠标 `:hover` 状态并调和字重。
  - `UserProfileMenu.vue` 退出登录时用 `18×18px` 内联旋转圈替换 `32px` `BrandedLoading`，消除按钮高度抖动。
  - `src/router/index.ts` 与 `src/App.vue` 收敛 `<KeepAlive :max="6">` 边界，对动态参数详情页显式禁用无限缓存，同时保留一级页面及串流往返缓存合同。
- **M3（桌面排布、双模态交互与 A11y）**：
  - `XCloud.vue` 优化顶部工具栏密度并为 `700–959px` 增加 `3` 列中间档；`GameCard.vue` 默认弱化未激活右上角快捷按钮以减少封面遮挡（hover/focus/已收藏/忙碌时完整呈现且不破坏几何导航节点）。
  - `src/styles/base.css` 恢复桌面细窄半透明滚动条（复用 `--ui-scrollbar-thumb` / `--ui-scrollbar-thumb-hover`），保留横向轨道与串流窗体隐藏。
  - `ShellActionHints.vue` 追踪活跃输入源（键鼠 vs 手柄/键盘导航），纯键鼠且无锁定/错误时自动进入紧凑弱化态，错误态则转为可见提示。
  - `AppShellLayout.vue` 与 `TopNavBar.vue` 在任意模态弹层打开时对顶栏与主内容区统一施加 `inert`。
- **M4（启动体验、动效交互细节与代码卫生）**：
  - `src/main.ts` 在挂载前以 `250ms` 超时窗口同步读取 `locale`/`theme` 并移除 `App.vue` 重复配置请求，减少首屏 FOUC。
  - `src/app/page-motion.ts` 补齐 `'cloud-game': 1` 详情深度；`CloudGameDetail.vue` 截图预览弹窗支持键盘 `ArrowLeft`/`ArrowRight` 与手柄 `LB`/`RB` 切换。
  - `Login.vue` 补充居中的 XBXRC 品牌 Logo/名称，以及右上角语言（中/EN）与深/浅主题快捷切换（同步持久化至配置）。
  - 删除已清空为 `no-op` 的 `SpatialNavGlobalHotkeys.vue`、`useSpatialNavKeyboardShortcuts.ts`、`useSpatialNavRuntimeBehavior.ts` 及其无效引用。
  - 评估 `SettingInputControl.vue` 后确认其键盘模拟 `readonly` 行为受既有导航单测（`navigation-controls.test.ts`）明确保护，予以保留。

## Changes

- 桌面壳层：`src-tauri/tauri.conf.json`
- 样式与 Token：`src/styles/tokens.css`、`src/styles/_theme-foundation.scss`、`src/styles/_theme-semantic.scss`、`src/styles/token-alias.scss`、`src/styles/base.css`、`src/styles/ui-design-contract.test.ts`
- 启动、路由与动效：`src/main.ts`、`src/App.vue`、`src/App.test.ts`、`src/router/index.ts`、`src/app/page-motion.ts`、`src/app/page-motion.test.ts`
- 壳层与通用组件：`src/components/layout/AppShellLayout.vue`、`src/components/layout/ShellActionHints.vue`、`src/components/navigation/TopNavBar.vue`、`src/components/navigation/UserProfileMenu.vue`、`src/components/common/GameCard.vue`、`src/components/stream/StreamActionSheet.vue`、`src/components/settings/GamepadMappingDiagram.vue`、`src/components/settings/GamepadDiagramEditor.vue`
- 业务页面：`src/pages/Login.vue`、`src/pages/Home.vue`、`src/pages/XCloud.vue`、`src/pages/CloudGameDetail.vue`、`src/pages/My.vue`、`src/pages/ConsoleLibrary.vue`、`src/pages/GameDetail.vue`、`src/pages/FriendDetail.vue`、`src/pages/controller/ControllerConnectionSection.vue`、`src/pages/settings/SettingSidebar.vue`、`src/pages/library/*`
- 多语言：`src/i18n/locales/zh.json`、`src/i18n/locales/en.json`
- Design Skill：`.agents/skills/xbx-design/SKILL.md` 及 `references/{tokens,components,platform-mapping}.md`（升级至 `v3.0.0`）
- 删除废弃空壳：`src/components/navigation/SpatialNavGlobalHotkeys.vue`、`src/composables/useSpatialNavKeyboardShortcuts.ts`、`src/composables/useSpatialNavRuntimeBehavior.ts`

## Validation

- `pnpm test:navigation-coverage`：通过（77 个 Vue 文件、222 处交互位、148 处 Focusable、0 违规）。
- 定向回归测试（11 文件 72 项，含新增 `src/styles/ui-design-contract.test.ts`）：100% 通过。
- 全量 `pnpm test`：136/138 文件、1176/1178 项通过；2 项失败（`src/streaming/runtime/production-trace-budget.test.ts`、`src/player/app/input/InputDelivery.test.ts`）均为仓库已有并行在途 `runtime_trace` 改动所致，与本次 UI 变更无关。
- `eslint --fix`（本次修改的全部 36 个 TS/Vue 文件）：0 错误、0 警告。
- `pnpm build`（Vite 生产构建）：通过。
- `pnpm typecheck`：本次修改范围内 0 错误（仅余仓库并行未提交 `src/streaming/runtime/browser-runtime.test.ts:238` 一处既有类型报错）。
- 临时产物检查：本轮零临时产物生成。

## Risks

- 浅色模式消除 `tokens.css` 反向覆写后，焦点环与部分表面层次完全回归 `--ui-*` 语义体系，需在实机浅色主题下复核各页面对比度与视觉层次。
- 恢复桌面细滚动条后，需在 macOS / Windows 实机窗口缩放与 `XCloud` 虚拟网格中确认滚动条不与流动焦点环裁切冲突。

## Follow-up

- 请在桌面实机中手动验收：
  1. `1280×800` 默认启动及缩放至 `960×640` 时的布局密度、滚动条手感与云游戏 `6/5/4/3/2` 列过渡；
  2. 登录页品牌视觉与语言/主题快捷切换，以及中/英文切换后 `Home`、`My`、`ConsoleLibrary`、`GameDetail`、`FriendDetail`、`CloudGameDetail` 的文案完整性；
  3. 键鼠与实体手柄交替操作时的底部键位提示切换、`GameCard` 悬浮按钮交互、`StreamActionSheet` 悬停反馈与模态弹层 `inert` 隔离。
