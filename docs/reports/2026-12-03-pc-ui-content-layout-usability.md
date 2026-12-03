# PC 端内容排布与用户易用性综合优化 Report

> 说明：本 Report 总结 `2026-12-03-pc-ui-content-layout-usability` 工程交付与自动化验证结果；所有改动均严格落在现有 Xbox API / Browser Gamepad API 与前端运行态真实能力边界内。

## Summary

- Related RFC: [`docs/rfcs/2026-12-03-pc-ui-content-layout-usability.md`](../rfcs/2026-12-03-pc-ui-content-layout-usability.md)
- 完成 7 项高感知、零新 API 的内容排布与用户易用性优化，并补齐中英文多语言键与自动化用例。

## Delivered

1. **控制器页校准真实能力边界（`ControllerConnectionSection.vue`）**：移除 Browser Gamepad API 无法获取、永远写死为 `unknown` 的“连接方式”和“电池电量”两行字段。
2. **串流菜单实时状态与危险区隔离（`StreamActionSheet.vue`、`Stream.vue`）**：
   - `StreamActionItem` 新增可选 `value`（右侧状态徽标）与 `dividerBefore`（危险操作组分隔线）。
   - `Stream.vue` 注入真实运行态值：画面引擎/状态、音量百分比、麦克风开/关、性能条与浏览器诊断开/关、诊断录制状态，并将关机/断开退出组与常规操作清晰分隔。
3. **云游戏大厅与详情升级（`catalog-index.ts`、`CloudCatalogCard.vue`、`CloudCatalogWindow.vue`、`XCloud.vue`、`CloudGameDetail.vue`）**：
   - 排序弹窗补齐索引现成的 `popular`（热门优先）与 `leaving`（即将离库优先）。
   - 新增基于真实 `supportedInputTypes` 的“键鼠支持”纯前端筛选切换，卡片角标补齐“即将离库 / 支持键鼠”，`CloudGameDetail` 右侧输入提示卡按真实 `supportedInputTypes` 动态渲染。
   - 顶部工具栏重排为“标题/状态 + 继续游玩 + 刷新”与“搜索（含内联清空）+ 分类 + 排序 + 键鼠 + 内联重置”清晰两层，激活态高亮；补充卡片 `pointerenter`/`pointerleave` 触发防抖排队预估；清理 `.xcloud-page__selection*` 死样式。
4. **主机主页释放真实运行事实（`Home.vue`、`ConsoleStatusCard.vue`）**：
   - Hero 下方新增主机运行状态事实卡，消费 `consoleStreamingEnabled`、`remoteManagementEnabled`、`wirelessWarning`、`outOfHomeWarning`、`storageDevices` 剩余容量进度条与 `HostsSnapshot.updatedAt`。
   - 主机不可串流时主操作旁提供“重新检测状态”按钮，避免主行动区出现唯一禁用死点。
   - `ConsoleStatusCard` 增加电源状态圆点并恢复精简描述展示。
5. **个人中心与详情交互升级（`AlbumPanel.vue`、`GameDetail.vue`、`AccountPanel.vue`、`GameHistoryPanel.vue`、`ConsoleLibrary.vue`、`library.scss`）**：
   - `AlbumPanel` 预览弹窗支持上一项/下一项切换、序号计数及键盘 `ArrowLeft`/`ArrowRight` + 手柄 `LB`/`RB` 连续翻页。
   - `GameDetail` 头部升级为玻璃身份卡 + 成就完成进度条，并在 `productId` 命中本地 `useCloudCatalog()` 时提供“在云游戏中查看”直达按钮（零额外请求）。
   - `AccountPanel` 补齐好友在线状态圆点与在线人数摘要；`GameHistoryPanel` 成就卡片补充细进度条；好友/历史/主机库搜索框补齐一键清空。
6. **设置页查找与层级减负（`setting-page-schema.ts`、`Setting.vue`）**：
   - 为 `streamingExperience` 的 `advanced`（编码器与 6 项码率）启用现成 `collapsible: true`。
   - 面板顶部新增跨 4 组本地关键词实时过滤框与一键清空按钮。
7. **多语言与回归护栏（`zh.json`、`en.json`、`catalog-index.test.ts`）**：补齐全部中英文键并新增热门/离库排序与键鼠筛选单测。

## Validation

- `pnpm test:navigation-coverage`：通过（77 Vue 文件、232 处交互位、158 处 Focusable、0 违规）。
- 定向单测（10 文件 65 项，含 `ui-design-contract.test.ts` 与扩展的 `catalog-index.test.ts`）：100% 通过。
- 18 个修改文件 `eslint --fix`：0 错误、0 警告。
- `pnpm build`：462 模块生产构建成功。
- `pnpm typecheck`：全仓 0 错误通过。
- 临时产物：零产生。

## Follow-up

- 实机复核以下交互与排布效果：
  1. `Home` 单主机/多主机时的远程能力、网络告警/存储条与离线重检流；
  2. `XCloud` 两层工具栏、键鼠筛选、热门/离库排序及鼠标悬停排队预估；
  3. `AlbumPanel` 连续翻页、`GameDetail` 玻璃身份卡与云游戏直达、好友在线圆点、成就进度条；
  4. `StreamActionSheet` 右侧状态徽标与分隔线、`Setting` 本地关键词跨组过滤与高级码率折叠。

## 实机体验反馈迭代（5 项定向优化）

1. **移除云游戏键鼠过滤（`XCloud.vue`、`CloudCatalogCard.vue`、`catalog-index.ts`、`catalog-index.test.ts`）**：移除云游戏大厅的键鼠筛选按钮、筛选状态、卡片键鼠徽标及索引过滤参数，保留热门/离库排序与两层工具栏。
2. **统一全应用刷新图标（`RefreshIcon.vue`、`Home.vue`、`XCloud.vue`、`CloudGameDetail.vue`、`LibraryRefresh.vue`）**：抽离共享 `RefreshIcon.vue`（单弧线顺时针旋转图标，内置加载旋转与减弱动效降级），替换全应用 4 处旧双箭头刷新图标。
3. **修复截图与视频预览弹窗先塌陷再加载（`AlbumPanel.vue`、`AlbumVideoPlayer.vue`、`CloudGameDetail.vue`、`RemoteImage.vue`、`SettingModalShell.vue`）**：建立固定高度 16:9 预览舞台（`min(56dvh, 520px)` / `min(58dvh, 560px)`），相册截图在高清图解码期间保留缩略图底层占位并平滑淡入，`RemoteImage` 支持 `eager` 立即加载，弹窗打开与翻页尺寸不再塌陷跳动。
4. **统一 `preferred_game_language` 至全量游戏查询链路**：
   - Rust `crates/xbox-webapi`：`TitleHubApi`、`SmartglassApi`、`MediaApi`、`PeopleApi`、`UserPresenceApi` 全部支持 `.with_accept_language(...)`。
   - Rust `src-tauri/src/mods/data`：`catalog_scope_for` 优先读取 `preferred_game_language`（为空时再回退应用 `locale`），统一驱动云游戏目录/详情、主机已安装游戏库（含本地化名称补全）、游玩历史、游戏详情、成就、好友/在线状态和相册查询，并天然保持缓存按语言隔离。
   - 前端：新增 `src/app/game-language.ts` 与启动/设置页联动，修改 `preferred_game_language` 后同步清空个人库/详情/云游戏目录缓存，`AchievementsPanel` 与 `CloudGameDetail` 统一消费同一有效语言。
5. **高信息密度页面去“报纸感”重塑（`_theme-semantic.scss`、`setting-layout.css`、`setting-row.css`、`SettingRow.vue`、`SettingToggleRow.vue`、`Setting.vue`、`SettingSectionList.vue`、`SettingAppUpdateSection.vue`、`SettingDiagnosticsSection.vue`、`Controller.vue`、`ControllerConnectionSection.vue`、`GameDetail.vue`、`CloudGameDetail.vue`、`library.scss`）**：
   - 设置与控制器页统一 840px 最大阅读宽度、分组玻璃容器、24px 组间距 / 4px 组内行距、13px 分组眉标、`effect` 胶囊并入标题行、描述限宽 `58ch`。
   - 控制器规格 `<dl>` 升级为自适应微型状态瓦片网格。
   - 游戏详情 `overview` 拆分为独立指标瓦片卡 + 限宽 `68ch` 简介卡；云游戏详情限宽 1180px 居中，左栏主模块卡片化、右侧属性卡双列网格化、语言表支持态绿点高亮。

### 本轮验证结果

- `cargo fmt && cargo test -p xbox-webapi`：84 passed / 0 failed。
- `cargo test --manifest-path src-tauri/Cargo.toml mods::data`：73 passed / 0 failed。
- `pnpm vitest run`（6 文件 50 用例，含新增 `game-language.test.ts`、`ui-design-contract.test.ts`、`catalog-index.test.ts`、`library.test.ts`、`album-video-player.test.ts`、`navigation-controls.test.ts`）：50 passed / 0 failed。
- `pnpm test:navigation-coverage`：78 Vue 文件、231 处交互位、157 处 Focusable、0 违规。
- 本次修改前端文件 `eslint --fix`：0 错误、0 警告。
- `pnpm typecheck`：0 错误。
- `pnpm build`：466 模块构建成功。

## 全量骨架屏与增量刷新治理（防内容跳动）

- **全局骨架屏基元（`src/styles/base.css`、`src/pages/library/library.scss`）**：新增主题自适应与 `prefers-reduced-motion` 兼容的 `.ui-skeleton` / `.ui-skeleton-line` / `.ui-skeleton--circle` / `.ui-skeleton--pill` 基元类，并统一 `.library-toolbar > .library-refresh { margin-left: auto; }` 确保所有面板的增量刷新图标严格对齐在标题行最右侧。
- **全量 Loading 改为 1:1 结构骨架屏**：覆盖 `Home.vue`（Hero + 运行事实卡骨架）、`XCloud.vue`（工具栏 + 筛选栏 + 12 卡网格骨架）、`CloudGameDetail.vue`（Hero + 左右双栏卡片骨架与简介行骨架）、`Setting.vue`（移除全屏毛玻璃遮罩，改为 3 组限宽分组卡片骨架）、`ConsoleLibrary.vue`（存储条 + 8 卡网格骨架）、`AccountPanel.vue`（资料卡 + 5 行好友骨架）、`GameHistoryPanel.vue`（列表行 / 8 卡网格骨架）、`AchievementsPanel.vue`（6 行成就骨架）、`AlbumPanel.vue`（6 张 16:9 媒体卡骨架）、`GameDetail.vue` 与 `FriendDetail.vue`（头部身份/资料卡骨架）。
- **彻底消除内容呈现后插删刷新条造成的跳动**：删除 `CloudGameDetail.vue` 顶部 `v-if="loading"` 刷新提示条，消除 `AlbumPanel.vue` / `AchievementsPanel.vue` 已有内容刷新时冒出的状态文字行、`GameHistoryPanel.vue` 动态增删的“查询中”文案以及 `XCloud.vue` 副标题刷新文案切换；全部增量刷新统一由标题行右侧 `RefreshIcon` 原地转圈表达。
- **规范同步**：将本项 Loading 治理准则写入 `.agents/skills/xbx-design/references/components.md`。
