# PC 端 UI 设计体系、内容排布与交互体验综合治理 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。当前处于 RFC 规划阶段，待用户明确确认范围与决策后再启动代码实施。

## Status

- Completion: 已完成工程交付（M1–M4 全部落地，自动门禁通过；桌面实机视觉/手感接续用户验收）
- Current State: completed
- Owner: 主窗口单窗口直接执行
- Last Updated: 2026-12-03

## Background

对 PC 端前端（`src/` 下 88 个 Vue/CSS/SCSS 文件、空间导航与输入层、`src/i18n/` 及 `src-tauri/` 桌面窗口配置）完成综合静态审查后，确认当前应用已具备较完整的三栏/两栏桌面壳层、几何空间导航（`FocusScope` / `Focusable` / `FocusFlowLayer`）、轻流动动效治理（`UiMotionTransition`）与虚拟化目录能力，但在持续迭代中累积了以下结构性债务：

1. **Design Token 双轨分裂且存在语义倒挂与缺口**：
   - `src/styles/tokens.css` 与 `src/styles/_theme-foundation.scss` / `_theme-semantic.scss` / `token-alias.scss` 并存；`tokens.css` 中 `:root[data-theme='light']` 的选择器特指度高于 `token-alias.scss` 的 `:root`，导致深色与浅色模式消费路径分裂。
   - `tokens.css:75-92` 引用了未定义的 `--font-size-*` / `--font-weight-*`；`token-alias.scss:51-52` 中 `--btn-height-lg`（`36px`）小于 `--btn-height-md`（`44px`）；`_theme-foundation.scss:65-69, 92-93` 中间距刻度重复且 `$ui-text-body-xl`（`16px`）小于 `$ui-text-body-lg`（`18px`）；`_theme-semantic.scss` 暗色默认 `:root` 缺失 `--ui-scrim-bg` 与 `--ui-shadow-overlay`。
   - 全站出现三套品牌绿（`#107c10`、`#007738`、`#287a35`），且 `CloudGameDetail.vue`、`GameCard.vue` 等组件存在硬编码色值、非标圆角与 `10px/11px` 极小字号。
2. **默认窗口尺寸与桌面内容排布失衡**：
   - `src-tauri/tauri.conf.json:16-17` 初始窗口为 `800×600` 且无 `minWidth` / `minHeight`，Rust 侧未覆写尺寸，桌面端默认启动即落入 `narrow`（`<960px`）密度并触发 `max-height: 680px` 压缩。
   - 原生标题栏（`titleBarStyle: "Visible"`）叠加 `52px` 应用顶栏与 `48px` 底部手柄键位提示条，在紧凑高度下明显挤压正文区域；`XCloud` 头部 3 层工具区堆叠且 `<960px` 网格直接由 4 列跳崖至 2 列。
3. **跨页面排版、语义层级与 i18n 明显断层**：
   - 标题字号/字重跨页不统一（`20px/24px/28px`，`400/500/600/800`）；`SettingSidebar` 与右侧内容区同时使用 `<h1>`，而 `XCloud.vue` 主标题使用 `<p>`。
   - `My.vue`、`ConsoleLibrary.vue`、`GameDetail.vue`、`FriendDetail.vue`、`src/pages/library/*` 及 `Home.vue:215,232` 存在大量硬编码中文/英文；云游戏搜索占位文案误写为“搜索游戏、人员等”。
4. **双模态交互（键鼠 vs 手柄）、A11y 与缓存治理缺口**：
   - 全局隐藏原生滚动条（`base.css:65-74`），削弱键鼠用户对可滚动区域与位置的感知；纯键鼠态底部仍常驻手柄/映射键位提示条；`StreamActionSheet.vue` 缺少 `:hover` 反馈且 `.stream-action-sheet__hint` 左边距错位 `16px`。
   - `App.vue:142` 的 `<KeepAlive>` 无 `include` / `max` 限制，按 `currentRoute.path` 永久缓存动态详情实例（路由 `meta.keepAlive` 未被消费）。
   - 模态弹层打开时底层壳层与顶栏未完整 `inert`；`UserProfileMenu` 退出登录时 `BrandedLoading`（`32px`）替换 `18px` 图标引发按钮抖动；`page-motion.ts` 漏配 `cloud-game` 深度；启动阶段 `main.ts` 与 `App.vue` 重复读取主题配置并存在 FOUC 闪烁风险。

## Goal

围绕“统一视觉真源、舒展桌面排布、平衡键鼠与手柄体验、补齐工程与多语言底线”四个目标，分阶段完成 PC 端 UI 综合治理：

1. **单一、可校验的 Design Token 与排版规范**：消除双轨冲突、未定义变量、尺度倒挂和组件硬编码色值；确立桌面端最小可读字号底线（正文字号 ≥ `12px`，次要徽标 ≥ `11px`）与统一标题字阶/语义层级。
2. **合理的桌面窗口与高效率内容排布**：提升默认桌面窗口尺寸与最小尺寸约束，优化 `XCloud` 工具栏密度、网格响应列数与卡片操作显现方式，统一 `CloudGameDetail` 与 `StreamActionSheet` 的视觉与对齐规格。
3. **完善的键鼠/手柄双模态交互与可访问性**：恢复桌面端轻量化悬浮滚动条、按活跃输入源动态呈现底部提示条、修复模态 `inert` 范围、优化输入与预览交互细节。
4. **全量 i18n 覆盖与可控的视图缓存生命周期**：消除面向用户的硬编码文案，收敛 `<KeepAlive>` 缓存边界，消除启动重复配置请求与遗留空壳组件。

## Scope

### In scope

- **桌面窗口壳层配置**：
  - `src-tauri/tauri.conf.json`（默认宽高、最小宽高约束；标题栏融合方案作为可选项待确认）。
- **设计系统与全局样式**：
  - `src/styles/tokens.css`、`src/styles/_theme-foundation.scss`、`src/styles/_theme-semantic.scss`、`src/styles/token-alias.scss`、`src/styles/base.css`。
- **壳层、路由、动效与缓存**：
  - `src/main.ts`、`src/App.vue`、`src/app/page-motion.ts`、`src/app/ui-density.ts`、`src/components/layout/AppShellLayout.vue`、`src/components/layout/ShellActionHints.vue`、`src/components/navigation/TopNavBar.vue`、`src/components/navigation/UserProfileMenu.vue`、`src/components/navigation/SpatialNavGlobalHotkeys.vue`（清理遗留空壳）。
- **业务页面与通用组件**：
  - `src/pages/Home.vue`、`src/pages/XCloud.vue`、`src/pages/CloudGameDetail.vue`、`src/pages/My.vue`、`src/pages/ConsoleLibrary.vue`、`src/pages/GameDetail.vue`、`src/pages/FriendDetail.vue`、`src/pages/Login.vue`、`src/pages/Setting.vue`、`src/pages/Controller.vue`、`src/pages/Stream.vue`。
  - `src/pages/library/*`、`src/pages/settings/SettingSidebar.vue`、`src/components/common/GameCard.vue`、`src/components/common/ConsoleStatusCard.vue`、`src/components/common/BrandedLoading.vue`、`src/components/settings/SettingInputControl.vue`、`src/components/settings/SettingModalShell.vue`、`src/components/stream/StreamActionSheet.vue`。
- **多语言与静态校验护栏**：
  - `src/i18n/locales/zh.json`、`src/i18n/locales/en.json`；补充 Token/i18n/导航覆盖自动化回归测试。

### Out of scope

- 不改变 Tauri + Vue 3 + TypeScript + Rust 固定技术栈，不引入第三方重型 UI 组件库。
- 不修改 WebRTC 传输、媒体解码/渲染管线、串流恢复策略与 Rust 后端业务 RPC 协议。
- 不重构几何路径导航核心算法（仅调整焦点边界、快捷键绑定与 `inert` 配合）。
- iOS 客户端 UI 与独立 Native WIP 媒体开关不在本次 PC 端 UI 治理范围内。

## Decisions

1. **Token 真源收敛策略**：以 `--ui-*` 语义体系为唯一消费真源（或将仍被组件引用的 `--color-*` / `--brand-*` / `--space-*` / `--z-*` 在单一文件中按深浅主题对称映射），移除 `tokens.css` 中未定义变量引用及与 `token-alias.scss` 的特指度打架；品牌主绿统一为单一色阶。
2. **桌面窗口默认尺寸**：`src-tauri/tauri.conf.json` 默认窗口设为 `1280×800`，最小尺寸 `minWidth: 960, minHeight: 640`，保证常规桌面启动即进入 `standard` 密度，窄窗缩小时也有安全下限。
3. **标题栏形态（待确认）**：保持现有 `Visible` 原生标题栏（低风险、双平台一致），或在 macOS 上采用 `Overlay` 融合 `TopNavBar` 释放顶部空间——需在启动实施前确认。
4. **双模态底部提示与滚动条策略**：
   - 追踪最近活跃输入源（`pointer` / `keyboard` / `gamepad`）：手柄或空间键盘导航活跃时完整显示 `ShellActionHints`；纯键鼠操作时可收起或切换为极简桌面提示，释放纵向空间。
   - 放弃全局隐藏滚动条，改为仅在可滚动容器悬停或滚动时显示细窄半透明滚动条（复用 `--ui-scrollbar-thumb` / `--ui-scrollbar-thumb-hover`）。
5. **`<KeepAlive>` 缓存边界**：仅对 `route.meta.keepAlive === true` 的一级主页面启用 `<KeepAlive>`（配合 `:max` 上限），动态参数详情页不再按 `currentRoute.path` 无限驻留内存；`CloudGameDetail` 继续沿用已有单实例状态缓存。
6. **i18n 零硬编码基线**：`Home`、`My`、`ConsoleLibrary`、`GameDetail`、`FriendDetail` 及 `src/pages/library/*` 全部迁入 `zh.json` / `en.json`，并以单测校验中英文键 100% 对齐及模板无裸中文文案。

## Plan

采用四个低风险增量里程碑（每阶段可独立验证与回滚）：

### M1（P0）：底座收敛 — 窗口约束、Design Token 单一真源与全量 i18n

1. **窗口默认与最小尺寸**：更新 `src-tauri/tauri.conf.json` 为 `1280×800` + `minWidth: 960, minHeight: 640`，核验 `ui-density.ts` 断点衔接。
2. **Design Token 修复与去冲突**：
   - 清除 `tokens.css` 中未定义的 `--font-size-*` / `--font-weight-*`；修正 `--radius-*` 命名与实际值错位；
   - 修复 `--btn-height-lg < --btn-height-md`、`$ui-text-body-xl < $ui-text-body-lg`、间距刻度重复；
   - 补全暗色 `:root` 缺失的 `--ui-scrim-bg` / `--ui-shadow-overlay`；
   - 解决 `tokens.css` 亮色选择器覆盖 `token-alias.scss` 的冲突，统一全站品牌绿；
   - 清理 `CloudGameDetail.vue`、`GameCard.vue`、`GamepadMappingDiagram.vue` 中的硬编码色值。
3. **补齐多语言覆盖与文案纠偏**：
   - 将 `Home.vue`、`My.vue`、`ConsoleLibrary.vue`、`GameDetail.vue`、`FriendDetail.vue`、`src/pages/library/*` 全部接入 `useI18n()`，补齐 `zh.json` 与 `en.json`；
   - 修正 `xcloudPage.searchPlaceholder`（去掉“人员”误导）并补充中英文键一致性自动化测试。

### M2（P1）：排版规范、视觉一致性与视图缓存修复

1. **统一标题字阶与可读性底线**：
   - 修复 `SettingSidebar` 与右侧内容面板的“双 `<h1>`”问题（侧栏改为 `<h2>` 或 `<p role="heading">`），将 `XCloud.vue` 主标题改为 `<h1>`；
   - 统一一级页面标题、二级区块标题、正文与辅助信息字阶；
   - 抬升 `CloudGameDetail.vue` 与 `compact`/`narrow` 密度下低于 `11px` 的字号（消除 `8.12px`/`9px`/`10px` 不可读字号）；统一 `CloudGameDetail` 信息卡材质与错误提示条语义色；为 `XCloud` `prefs.error` 补充统一样式。
2. **串流浮层与菜单细节修复**：
   - 合并 `StreamActionSheet.vue` 重复 `<style scoped>`，修复 `.stream-action-sheet__hint` 16px 对齐错位；补充 `:hover` 反馈与关键开关项的状态标识；
   - 修复 `UserProfileMenu.vue` 退出登录时 `BrandedLoading` 尺寸撑高抖动问题（使用与 `18px` 图标匹配的轻量内联加载态）。
3. **收敛 `<KeepAlive>` 缓存边界**：
   - 在 `App.vue` 中真正消费 `route.meta.keepAlive` 并设置 `:max`，避免动态详情路径无限缓存，同时验证从串流返回来源页的既有连续性合同不退化。

### M3（P1）：桌面排布优化、双模态交互与可访问性

1. **云游戏目录排布优化**：
   - 精简 `XCloud.vue` 顶部工具栏层级，减少中窄屏换行高度；
   - 为 `XCloud` 网格增加 `3` 列中间档位（避免从 4 列断崖跳至 2 列）；
   - 优化 `GameCard.vue` 右上角播放/收藏按钮的默认显现策略（默认仅在 hover / focus / 已收藏态展示，减少封面遮挡），并确保手柄空间导航不误入小按钮。
2. **PC 键鼠交互与滚动体验**：
   - 恢复桌面端细窄半透明滚动条（消费 `--ui-scrollbar-thumb` / `--ui-scrollbar-thumb-hover`）；
   - 按活跃输入源动态控制 `ShellActionHints` 展示与文案，同时确保错误状态不因 `.shell-hints__status` 视觉隐藏而丢失可见反馈。
3. **可访问性补强**：
   - 任意模态弹层（`UserProfileMenu`、`SettingModalShell`、`authRecovery`）打开时，统一对底层 `.app-shell`（含 `TopNavBar` 与 `<main>`）应用 `inert`，防止原生 `Tab` 与屏幕阅读器穿透。

### M4（P2）：细节打磨与代码卫生

1. 合并 `src/main.ts` 与 `src/App.vue` 的启动主题/语言读取，尽量在首屏渲染前或最小延迟内同步，减少深浅色与语言 FOUC。
2. 在 `src/app/page-motion.ts` 的 `DETAIL_DEPTH` 补齐 `'cloud-game': 1`。
3. 为 `CloudGameDetail.vue` 截图预览弹层支持键盘左右方向键及手柄 `LB`/`RB` 切换。
4. 评估并优化 `SettingInputControl.vue` 在纯桌面键盘聚焦时的直接输入体验，兼顾手柄虚拟键盘入口。
5. 为 `Login.vue` 补充品牌标识与语言/主题快捷切换入口。
6. 清理已清空为 `no-op` 的 `SpatialNavGlobalHotkeys.vue` 及对应空 composables。

## Validation

- [x] **样式与 Token 校验**：新增 `src/styles/ui-design-contract.test.ts`，验证无未定义 CSS 变量引用、浅色模式不再由 `tokens.css` 覆写、`--btn-height-lg >= --btn-height-md`、`$ui-text-body-xl >= $ui-text-body-lg` 及暗色默认 `:root` 补齐遮罩/阴影。
- [x] **i18n 完整性校验**：验证 `zh.json` 与 `en.json` 键集合 100% 一致、修正云游戏搜索占位文案，12 个核心模板无裸硬编码中文；`library.test.ts` 与 `use-playtimes.test.ts` 补齐双语格式化断言。
- [x] **前端单元测试与静态门禁**：定向 11 文件 72 项全通过、77 Vue 文件 222 处导航覆盖 0 违规、36 修改文件 `eslint --fix` 0 错误、`vite build` 成功、`vue-tsc` 本轮范围 0 错误（仓库已有 1 条并行 `browser-runtime.test.ts` 类型报错与 2 条并行 trace 单测失败未触碰）。
- [x] **核心体验连续性回归**：`App.test.ts`、`stream-experience-ui.test.ts`、`use-auth-recovery.test.ts`、`catalog-window.test.ts`、`page-motion.test.ts`、`navigation-controls.test.ts`、`album-video-player.test.ts` 全部通过。
- [ ] **实机/桌面人工验收项（由用户复核）**：
  - `1280×800` 默认启动及拖拽缩放至 `960×640` 时的布局密度、滚动条手感与云游戏网格列数过渡；
  - 深色/浅色模式切换与中/英文切换在全部 5 个一级页 + 详情页 + 串流浮层 + 登录页的实际视觉效果；
  - 纯键鼠与实体手柄交替操作时的焦点环、底部键位提示动态切换与模态 `inert` 隔离。

## Risks

- **Token 收敛引发既有暗/亮色视觉微差**：由于原先亮色模式被 `tokens.css` 覆写，收敛单一真源后浅色模式下的部分边框/焦点环/按钮底色会与旧版略有差异；需在 M1 明确基准色值并在深浅两套主题下逐页核对。
- **`<KeepAlive>` 收敛影响详情页返回体验**：若动态详情页不再全量缓存，返回上级页或二次进入同一详情页的滚动位置需要由路由/页面状态恢复逻辑承接（如 `CloudGameDetail` 已有的 `detail-view-state.ts`），实施 M2 时需确保不破坏 [PC 首帧等待、退出返回与再次游玩 RFC](2026-12-02-pc-core-experience-continuity.md) 的连续性合同。
- **桌面滚动条与几何导航安全区重叠**：恢复可见滚动条后，需确认 `padding` 与 `--ui-focus-safe-inset` 仍为流动焦点环留足绘制空间，不被滚动条裁切。
- **`GameCard` 悬浮操作按钮与手柄导航兼容性**：如果仅 hover/focus 显示操作钮，需确保手柄方向导航路径仍稳定可控，不引发焦点丢失或跳转异常。

## Progress

- [x] 完成 PC 端 UI 静态综合审查（设计要素、产品排布、交互体验、i18n、A11y 与壳层配置）
- [x] 形成本 RFC 并登记至 `docs/project-task.md`
- [x] 与用户确认关键决策（保持 Visible 原生标题栏、Login 补充品牌与快捷切换、连续推进 M1→M4）并获得执行授权
- [x] M1：窗口尺寸约束、Design Token 收敛与全量 i18n
- [x] M2：排版/视觉统一、串流浮层与 `<KeepAlive>` 修复
- [x] M3：云游戏排布、双模态交互与 A11y 加固
- [x] M4：启动防闪烁、动效/交互细节打磨与遗留空壳清理

## Execution Notes

- Date: 2026-12-03 | Status: completed
- Update: 按用户确认连续完成 M1–M4 全部代码交付与自动化门禁验证，产出完成报告 [`docs/reports/2026-12-03-pc-ui-design-ux-refinement.md`](../reports/2026-12-03-pc-ui-design-ux-refinement.md)。
- Decision: `SettingInputControl.vue` 键盘模拟模式下维持 `readonly` 导航合同（由 `navigation-controls.test.ts` 明确保护），不破坏现有键盘导航体验；标题栏按确认维持 `Visible`。
- Risk/Blocker: 无工程阻塞；桌面实机视觉、双主题对比度、滚动条与键鼠/手柄交替手感待用户实机复核。本轮未产生临时产物。
