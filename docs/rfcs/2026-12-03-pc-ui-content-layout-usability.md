# PC 端内容排布与用户易用性综合优化 RFC

> 说明：本 RFC 接续 [PC 端 UI 设计体系、内容排布与交互体验综合治理 RFC](2026-12-03-pc-ui-design-ux-refinement.md)，所有改进严格锚定当前仓库已有的真实 RPC 合同与运行态字段，不引入超出 Xbox API / Browser Gamepad API 能力边界的虚构功能。

## Status

- Completion: 已完成工程交付（7 项真实能力边界内改进全部落地，自动门禁通过；桌面实机视觉/手感接续用户验收）
- Current State: completed
- Owner: 主窗口单窗口直接执行
- Last Updated: 2026-12-03

## Background

在底座设计体系与多语言收敛完成后，对照真实 RPC 数据合同（`hosts.ts` / `cloud.ts` / `library.ts` / `play.ts` / `contract.ts`）进行内容排布与易用性深度审查，确认存在以下能力与界面表达错位：

1. **控制器页展示超边界假指标**：`ControllerConnectionSection.vue` 硬编码两行永远为 `unknown` 的“连接方式”和“电量”，而当前 Browser Gamepad API 并不提供这两项数据。
2. **串流菜单缺少实时状态反馈与危险区隔离**：`StreamActionSheet.vue` 仅显示纯文本 `label`，未呈现内存已有的音量百分比、画面渲染状态、麦克风/性能条/诊断录制开关态，且退出/关机与常规项无分隔。
3. **云游戏大厅已采集字段未充分利用**：`CloudTitle.supportedInputTypes`（键鼠支持）与 `CatalogIndex.orders.{popular, leaving}` 未在筛选/排序/详情中透出；顶部工具栏混排、筛选激活态无高亮；`useCloudWait` 仅响应焦点而不响应鼠标悬停。
4. **主机主页浪费已返回的真实运行事实**：`HostSummary` 已返回 `wirelessWarning`、`outOfHomeWarning`、`storageDevices` 与 `HostsSnapshot.updatedAt`，但 `Home.vue` 未展示；主机离线不可串流时主操作区置灰且缺少就地重检按钮；`ConsoleStatusCard` 隐藏了描述且无电源状态圆点。
5. **个人中心与详情交互折返**：`AlbumPanel` 预览弹窗无法上一项/下一项翻页；`GameDetail` 呈纯文本列表且未利用 `productId` 匹配本地云目录提供直达；`AccountPanel` 好友行缺少在线状态圆点与在线人数摘要；`GameHistoryPanel` 成就卡片缺少可视化进度条；搜索框缺少一键清空。
6. **设置页长列表查找与层级过载**：`streamingExperience` 的 `advanced`（编码器与 6 项码率）未启用现成的 `collapsible: true`，且 30+ 项设置缺少跨组本地关键词过滤。

## Goal

1. 消除超边界无效占位，全部页面仅展示真实、可验证的数据与能力。
2. 充分释放已有接口字段的决策价值（主机网络告警/存储/更新时间、云游戏键鼠筛选与热门/离库排序、串流实时状态徽标、个人游戏云端直达）。
3. 消除高频交互折返与视觉代差（相册连续翻页、鼠标悬停排队预估、离线就地重检、`GameDetail` 玻璃身份卡、好友在线圆点、成就进度条、设置本地搜索与高级区折叠）。

## Scope

- In scope:
  - `src/pages/controller/ControllerConnectionSection.vue`
  - `src/components/stream/StreamActionSheet.vue`、`src/pages/Stream.vue`
  - `src/pages/xcloud/catalog-index.ts`、`src/pages/xcloud/CloudCatalogCard.vue`、`src/pages/xcloud/CloudCatalogWindow.vue`、`src/pages/XCloud.vue`、`src/pages/CloudGameDetail.vue`
  - `src/pages/Home.vue`、`src/components/common/ConsoleStatusCard.vue`
  - `src/pages/library/AlbumPanel.vue`、`src/pages/library/AccountPanel.vue`、`src/pages/library/GameHistoryPanel.vue`、`src/pages/library/library.scss`、`src/pages/GameDetail.vue`、`src/pages/ConsoleLibrary.vue`
  - `src/pages/settings/setting-page-schema.ts`、`src/pages/Setting.vue`
  - `src/i18n/locales/zh.json`、`src/i18n/locales/en.json` 及对应单测。
- Out of scope:
  - 不新增或修改任何 Rust 后端 RPC 或 Xbox HTTP 请求。
  - 不引入 Browser Gamepad API 不支持的电量/连接类型字段。

## Plan

1. 移除控制器页超边界“未知连接/电量”字段。
2. 升级 `StreamActionSheet` 支持右侧状态值与危险区分隔线，在 `Stream.vue` 注入实时状态。
3. 升级云游戏索引、工具栏分层、键鼠筛选、热门/离库排序、悬停排队预估与详情真实输入能力。
4. 升级主机主页展示真实告警、存储条、更新时间、离线重检与多主机电源状态圆点。
5. 升级相册翻页、`GameDetail` 玻璃身份卡与云游戏直达、好友在线圆点与统计、成就进度条与搜索清空。
6. 启用设置页串流高级区折叠，增加跨组本地关键词过滤。
7. 补齐中英文文案、扩展单测，完成 `eslint` / `typecheck` / `build` / `test:navigation-coverage` 验证并收口。

## Validation

- [x] `pnpm test:navigation-coverage`（77 个 Vue 文件、232 处交互位、158 处 Focusable、0 违规）
- [x] 定向回归 10 文件 65 项全通过（含 `ui-design-contract.test.ts` 与新增 `catalog-index.test.ts` 热门/离库排序和键鼠筛选用例）
- [x] 18 个修改文件 `eslint --fix` 0 错误、`pnpm build`（462 模块）成功、本轮改动范围 `vue-tsc` 0 错误
- [ ] 桌面实机验收由用户复核

## Risks

- `XCloud` 增加键鼠筛选与鼠标悬停排队查询后，复用现有 500ms 防抖与 `wait.cancel()` 避免划过卡片触发冗余请求。
- `Setting.vue` 本地关键词过滤沿用原有字段/弹窗处理逻辑，清空后完整恢复当前 Tab 视图。

## Progress

- [x] 完成基于真实 RPC 合同的内容排布与易用性深度审查
- [x] 实施全部 7 项改进
- [x] 完成自动化验证与 Report 收口

## Execution Notes

- Date: 2026-12-03 | Status: completed
- Update: 全部 7 项内容排布与易用性改进完成代码交付与自动化门禁验证，产出完成报告 [`docs/reports/2026-12-03-pc-ui-content-layout-usability.md`](../reports/2026-12-03-pc-ui-content-layout-usability.md)；本轮未产生临时产物。
