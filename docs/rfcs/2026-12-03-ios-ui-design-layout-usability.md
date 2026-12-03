# iOS 端 UI 设计体系、单页加载治理与内容可用性综合优化 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。

## Status

- Completion: 已完成
- Current State: completed
- Owner: main-window
- Last Updated: 2026-12-03

## Background

在完成 PC 端 UI 设计体系治理（`2026-12-03-pc-ui-design-ux-refinement`）与内容排布/可用性优化（`2026-12-03-pc-ui-content-layout-usability`）后，对 iOS 端（`iosapp/XBXRC`）全量页面、设计令牌、交互链路与本地化进行了综合代码审查。结合 PC 端已验证的跨端设计准则与真实能力边界，发现 iOS 端存在四类核心系统性问题：

### 1. 单页面出现多个并发 Loading（Multi-Loading 爆炸）

根本原因：`AppSectionRequestState` 为每个底层微服务/数据子源独立渲染一行 `ProgressView + "正在载入…"`，缺乏页面/分组级加载主轴聚合；同时 `CloudGameRemoteImage` 在每张小封面加载态上也叠放独立 `ProgressView()`，导致单屏并发出现 2–12 个转圈。

| 页面 | 当前同时可能出现的 Loading 源 | 并发上限 | 根因与治理方向 |
| :--- | :--- | :---: | :--- |
| **我的（`ProfileView`）** | `identity` / `presence` / `friends` / `social` 4 个来源行 + `libraryOverview` 概况加载/骨架 | **5 个** | 首屏身份骨架后，`presence`/`friends`/`social` 属于辅助信息，加载中应静默或聚合为单行，仅失败时露出可重试行 |
| **安装游戏（`HostInstalledGamesView`）** | `installed-status` + `installed-storage`（上半区）+ `installed-games` + `installed-artwork`（下半区） | **4 个** | 主机状态/存储归并为一个聚合请求状态；封面补齐（`artwork`）本身有图片占位，加载中完全静默，仅失败可重试 |
| **个人游戏详情（`PersonalGameDetailView`）** | `overview` 连挂 `游戏资料` / `游戏记录` / `游玩时长` 3 行；`statistics` 连挂 `游玩时长` / `游戏记录` 2 行；`achievements` 好友对比连挂 2 行 | **3 个** | 按 Tab 内分组聚合为单一 `AppGroupedRequestState`，同一时刻至多展示 1 条加载提示；失败按源精确可重试 |
| **云游戏详情（`GameDetailView`）** | `我的游戏记录` + `游玩时长` + `游戏资料` + 封面/背景内转圈 | **3+ 个** | `personalSection` 聚合为单加载态，游戏资料独立分组但不与封面占位转圈叠加 |
| **云游戏浏览（`CloudLibraryBrowserView`）** | `云游戏目录` + `游戏图片与资料` + 栏目源（如 `热门游戏`）+ 底部空态 `"正在载入云游戏"` | **3+1 个** | 聚合为单条状态；`isBusy` 时不再叠出冲突空态文字 |
| **云游戏发现（`GameLibraryView`）** | 4 个货架各自挂 `CloudSourceRequestStateView` + 8–12 张封面卡各自 `ProgressView()` | **4+12 个** | 货架非空快照后台更新静默、封面占位移除 `ProgressView()` 改为静态平滑渐显 |
| **Xbox 相册（`XboxAlbumView`）** | `全部` 筛选下 `截图` + `游戏片段` 2 行并发；详情页顶栏刷新 + 中央载入 + 底部处理最多 3 个 | **2–3 个** | 列表按 `AppGroupedRequestState` 聚合；详情页单主态反馈，避免顶/中/底三处同时转圈 |

### 2. 信息层级失衡与能力边界错配（结合 PC 规范与真实能力）

1. **主次动作倒置与信息缺失（主机页 `HostListView`）**：
   - 主操作“开始游玩”与次级操作“开机/关机”、“安装游戏”采用完全相同的灰色轮廓图标+小字（`textSecondary`），缺少主按钮视觉锚点；
   - `XboxHostSummary` 已提供真实的 `wirelessWarning`、`outOfHomeWarning` 与 `readinessDescription`，但视觉层完全未呈现；主机不可串流时按钮静默置灰，用户不知原因且无“重新检测状态”快捷入口（对照 PC 端 `Home.vue` 能力校准）；
   - `HostInstalledGamesView` 机型匹配 `contains("series s")` 未去空格，遇到 `"XboxSeriesS"` 误显示 Series X 图。
2. **云游戏与详情的信息主次、命名与视口冲突**：
   - 骨架屏（`GameLibraryLoadingView`、`HostListLoadingView`）与现行真实页面结构严重脱节，加载后产生剧烈布局跳变（CLS）；
   - 栏目命名分裂（“新入库” vs “新增游戏”、“全部云游戏” vs “全部游戏”）；
   - 详情页将“触控布局入口”强排在“关于游戏/游戏截图”之前；简介折叠按 `count > 140` 硬切未区分中英文；
   - `GameDetailView` 底部播放条叠在常驻底栏上方显臃肿（收紧为紧凑单行播放条减少垂直占用）；`PersonalGameDetailView` 固定大封面头部+Tab 挤压小屏滚动区超过 430pt，需收紧常态头部高度并保留稳定身份区。
3. **设置与控制器的假开关、重复项与角色模糊**：
   - `SettingsRootView` 暴露了“显示音量控制”（`enableAudioControl`），写入 `StreamingRuntime.enablesAudioControl` 后在串流 UI **零消费**（iOS 底层仅支持静音切换，音量依赖系统硬件键），属于空转假开关，需从设置 UI 移除（保留模型字段以保旧配置反序列化兼容）；
   - `AppearanceSettingsView` 重复放置“应用外观” Picker 且 hint 写死“跟随系统外观”，应用图标选择未提供真实配色图标预览；
   - `AppSettingsNavigationLink` 缺右侧 chevron、`AppSettingsExternalLink` 缺外链箭头、`AppSettingsActionButton(.destructive)` 缺危险警示色；
   - `MobilePictureSettingsView` 在串流内混用原生 `Picker` 与自研 `AppSettingsPicker`。
4. **串流与触控布局的关键可用性缺陷**：
   - 横屏时 `StreamingControlsOverlay` 左侧操作轨限高 `height * 0.5`（约 190pt）且隐藏滚动条，9 个纯图标按钮使底部“结束串流 / 关闭主机”不可见，且无危险区隔离与首次手势轻提示；
   - `OfficialTouchLayoutPreviewView` / `SavedTouchLayoutPreviewView` 点击左上角返回箭头直接静默保存布局，与“返回/退出”心智冲突。

### 3. UI 设计要素、对比度合规与工程债务

- **WCAG 2.1 对比度缺陷**：
  - `HostStreamButton` 与 `StreamingPlayerView` 重连按钮在暗色模式下出现“白字/白图标 + `#95E8B1` 品牌底”（对比度仅 **1.45:1**）；
  - `AppThemePalette` 缺失 `success / warning / danger / info` 语义令牌，浅色模式散落 `.orange`（**2.09:1**）、`.red`（**3.37:1**）不达标；
  - 浅色模式 `brand`（`#008746`）在 `filterTrack`（`#E0E8E5`）上对比度仅 **3.70:1**、在 `canvas` 上为 **4.38:1**，微调浅色品牌深绿（如 `#006E38`）即可同时满足 PC 品牌绿调性（`#007738`）与全表面 `>= 4.5:1` WCAG AA 标准。
- **工程债务**：8 处 `AsyncImage` 绕过 `RemoteImageLoader` 共享缓存；7 个零引用遗留视图组件堆积；`Localizable.xcstrings` 存在 50 条含中文词条缺少英文翻译且 `LibraryPresentation` 硬编码中文副标题；手柄设置页非录入态高频 8ms/16ms 空转轮询。

### 4. 移动端规范沉淀缺失

PC 端已有结构化 `.agents/skills/xbx-design/` 作为 AI 与工程师的单一规范真源，但移动端规范仅停留在叙事型 `iosapp/DESIGN.md`，尚未形成可复用、含反模式门禁（单页单加载、对比度、能力边界、SwiftUI/UIKit 组件模式）的独立 Skill。

## Goal

1. **沉淀移动端设计规范 Skill**：创建 `.agents/skills/xbx-ios-design/`（含 `SKILL.md` 及 `references/tokens.md`、`references/components.md`、`references/layout-loading-ux.md`）作为唯一规范真源，融合 PC `xbx-design` 跨端准则与 iOS 原生 HIG / 既定合同，并收敛删除旧的 `iosapp/DESIGN.md`。
2. **根治单页多 Loading**：引入 `AppGroupedRequestState` 与“单页单加载主轴 / 辅助源静默加载 / 封面占位无转圈”准则，全量治理 7 大并发加载页面。
3. **全面校准信息层级与真实能力边界**：修复对比度、主 CTA 权重、主机告警与重检、云游戏排布/命名/搜索/截图、个人与相册交互、串流双轨横屏可用性与危险区、触控预览返回/保存解耦、假开关收敛与设置角色清晰化。
4. **守住既有合同与自动化门禁**：补齐 50 条英文词条与 `LibraryPresentation` 本地化，清理 7 个死视图并迁移 8 处 `AsyncImage` 至 `SharedRemoteImage`，新增 iOS UI 设计合同单元测试（对比度、分组加载聚合、本地化覆盖、模型能力），确保全量测试与真机/模拟器编译通过。

## Scope

- **In scope**:
  - `.agents/skills/xbx-ios-design/`（新建移动端设计规范 Skill）并收敛移除 `iosapp/DESIGN.md`（同步更新 `iosapp/README.md` 入口）
  - `iosapp/XBXRC/App/AppRootView.swift`（色板语义令牌、浅色品牌对比度校准）
  - `iosapp/XBXRC/Shared/Components/`（`AppSectionRequestState.swift` 聚合加载、`AppInformationPage.swift`、`AdaptiveSectionNavigation.swift`、`CircularCardCarousel.swift` 去封面转圈与清理死组件、`OrbitCardCarousel.swift` 清理）
  - `iosapp/XBXRC/Features/Hosts/`（`HostListView.swift`、`HostInstalledGamesView.swift`）
  - `iosapp/XBXRC/Features/Library/`（`GameLibraryView.swift`、`CloudLibraryBrowserView.swift`、`GameDetailView.swift`、`LibraryComponents.swift`、`LibraryPresentation.swift`）
  - `iosapp/XBXRC/Features/Profile/` & `Achievements/`（`ProfileView.swift`、`PersonalPages.swift`、`PersonalGameViews.swift`、`XboxAlbumView.swift`、`AchievementComparisonView.swift`、`AchievementsView.swift`）
  - `iosapp/XBXRC/Features/Controllers/` & `Settings/` & `TouchControls/`（`ControllerView.swift`、`SettingsRootView.swift`、`SettingsView.swift`、`MobileSettingsControls.swift`、`MobileControllerTools.swift`、`MobileTurnSettingsView.swift`、`OfficialTouchLayoutPreviewView.swift`、`SavedTouchLayoutsView.swift`、`TouchLayoutSettingsViews.swift`）
  - `iosapp/XBXRC/Platform/Streaming/`（`StreamingPlayerView.swift`、`StreamingControlsOverlay.swift`、`StreamingTouchQuickSwitch.swift`、`StreamingDiagnosticsView.swift`）
  - `iosapp/XBXRC/Resources/Localizable.xcstrings`
  - `iosapp/XBXRCTests/`（新增 `UIDesignContractTests.swift` 及必要单测适配）与 `iosapp/XBXRCUITests/`（触控预览分离返回/保存对应断言适配）
- **Out of scope**:
  - Rust FFI 协议、WebRTC 传输/渲染管线、PC Vue/Tauri 代码变更
  - 破坏既有 `PCPageInteractionTests` 已验证的 5 根页顶栏/底部胶囊精确几何合同

## Plan

1. **M0 — 移动端设计规范 Skill 与文档对齐**：创建 `.agents/skills/xbx-ios-design/`（`SKILL.md` + 3 份参考手册），收敛删除 `iosapp/DESIGN.md` 并更新 `iosapp/README.md` 入口。
2. **M1 — 色彩对比度、语义令牌、公共组件角色与死代码清理**：
   - 在 `AppThemePalette` 校准浅色 `brand`（`#006E38`）并新增深浅色均达 WCAG AA 的 `success / warning / danger / info` 令牌；
   - 修复 `HostStreamButton` 与 `StreamingPlayerView` 重连按钮的 `onBrand` 前景；
   - 为 `AppSettingsNavigationLink` 补 chevron、`AppSettingsExternalLink` 补外链图标、`AppSettingsActionButton(.destructive)` 补 `danger` 前景色；
   - `appPageToolbar` 支持 Modal 关闭模式（`presentation: .modal` 显示 `xmark` 关闭图标），适配 `AchievementComparisonView` 与 `CloudScreenshotPreview`；扩大详情长标题可用宽度；
   - `HostListView` / `HostInstalledGamesView` 复用 `AppRefreshButton`；
   - 删除 7 个零引用遗留视图组件（保留 `SharedRemoteImage` / `CloudGameRemoteImage` / `RemoteImageLoader` 与 `XboxPresentation` / `GameAchievementsView` 等活跃定义）。
3. **M2 — 单页多 Loading 根治与共享图片缓存统一**：
   - 新增 `AppGroupedRequestState` 与 `AppRequestSourceItem`（含 `showsLoadingWhenEmpty` / `silentLoading` 策略），保证同一页面/语义区最多只展示 1 个加载指示器，失败时逐源精确可重试；
   - 全量改造 7 大页面（`ProfileView`、`HostInstalledGamesView`、`PersonalGameDetailView`、`GameDetailView`、`CloudLibraryBrowserView`、`GameLibraryView`、`XboxAlbumView` + `AchievementComparisonView`）；
   - `CloudGameRemoteImage` 移除卡片内 `ProgressView()` 改为干净渐变占位与图标；
   - 重写 `GameLibraryLoadingView` 与 `HostListLoadingView` 骨架屏，严格对齐真实页面结构；
   - 将 8 处原生 `AsyncImage` 统一迁移至 `SharedRemoteImage`，并补齐 `LibraryPosterCard` 的 `onSuccess` 回写。
4. **M3 — 信息层级与核心业务页面排布重塑**：
   - **主机页**：将“开始游玩”升级为主操作实色品牌按钮（`brand` + `onBrand`），次级动作“开机/关机”与“安装游戏”采用独立胶囊/表面次级样式；展示真实 `wirelessWarning` / `outOfHomeWarning` 提示标签及不可串流时的 `readinessDescription` + “重新检测状态”快捷按钮；修复 `HostInstalledGamesView` 的 Series S 匹配及 `HostSwitcherItem` 动态高度；
   - **云游戏与详情**：统一“新入库 / 全部云游戏”命名；过滤无内容且无失败的空货架；搜索专用页自动展开并聚焦 `AppContentSearch`；全站搜索列表页补 `.scrollDismissesKeyboard(.interactively)`；详情页调整内容顺序为“身份区 → 关于游戏与截图 → 发行信息与特性 → 我的游戏记录 → 触控布局”，将菜单图标 `.sliders` 修正为 `ellipsis`，收紧底部悬浮播放条高度；截图预览支持左右翻页 + 双指缩放；
   - **我的与相册**：`ProfileView` 在宽屏 `>= 900pt` 补齐 `AdaptiveSectionNavigation` 风格侧栏一致体验（或保持根页身份+宽屏双列），增加顶部刷新入口，把退出登录移至底部独立破坏性行避免占右上角主位；`PersonalGameDetailView` 压缩固定头部高度并支持紧凑展示释放滚动空间；`AlbumMediaDetailView` 取消单选项分享 `Menu` 直接触发下载分享并支持相邻媒体上一项/下一项切换；`XboxLoginView` 补充产品副标题定位。
5. **M4 — 串流、触控、控制器与设置闭环**：
## Validation

- [x] 新增 `UIDesignContractTests`（WCAG 2.1 AA 20/20 组合对比度、单页分组加载聚合、1156 条词条中英零缺失、主机能力/告警合同、栏目命名一致）全部编译并通过真实断言验证
- [x] 全量 Swift 6 严格模式编译类型检查通过：`XBXRC`（iOS Simulator arm64 Debug 0 错 + iPhoneOS arm64 Device Release 含 MetalFX 0 错）、全量 23 文件 `XBXRCTests`（0 错）、全量 4 文件 `XBXRCUITests`（0 错）
- [x] `project.pbxproj` `plutil -lint` 通过；串流会话边界核验 0 违规；0 处裸 `AsyncImage`；0 处遗留死视图
- [x] `.agents/skills/xbx-ios-design/` 4 份规范文档自检通过，已收敛删除 `iosapp/DESIGN.md` 并更新 `iosapp/README.md` 入口
- [x] `git diff --check` 零问题，会话临时目录 `$PI_SCRATCH_DIR` 清理 132.1 MiB（归零）

## Risks

- **真机与实机账号验收边界**：真实 Xbox 账号并发拉取、深浅色与辅助大字号实机排版、iPhone 横屏串流操作轨手感与触控预览保存流需由用户在实机验收。
- **Xcode GUI 首次构建拉取 WebRTC**：若本地未预置 `SourcePackages`，首次 Xcode 构建需按 `iosapp/README.md` 执行 `./iosapp/scripts/resolve-libwebrtc.sh`。

## Progress

- [x] M0: RFC 落盘与任务登记；创建 `.agents/skills/xbx-ios-design` 规范 Skill 并收敛删除 `iosapp/DESIGN.md`
- [x] M1: 色彩对比度、语义令牌、公共组件角色与 7 个死视图清理
- [x] M2: 单页多 Loading 根治（`AppGroupedRequestState` + 静默辅助源 + 封面占位去转圈 + 骨架屏校准）与 8 处 `AsyncImage` 缓存统一
- [x] M3: 信息层级与核心页面内容排布重塑（主机/云游戏/详情/我的/相册/成就对比）
- [x] M4: 串流双轨横屏可用性与危险区固定置底、移除假开关、触控预览返回/保存解耦、设置页重复项与图标预览修复、手柄降频轮询
- [x] M5: 补齐 66 条中英词条（含 50 条历史缺口 + 本轮新增）与 `LibraryPresentation` 本地化、新增 `UIDesignContractTests`、完成全量双端编译与合同验证
- [x] M6（追加收口）: 全量冷加载等几何骨架屏覆盖全部 9 类二级/详情页（`SkeletonPulse.swift` 5 组积木）+ `hasSnapshot == true` 禁止增量刷新插行零跳动，同步固化至 `xbx-ios-design` Skill 与 `UIDesignContractTests`

## Execution Notes

- Date: 2026-12-03 | Status: completed
- Update: 完成 M0–M5 全量交付、`.agents/skills/xbx-ios-design` 规范 Skill 建设、66 条中英词条补齐与四大 Swift 6 目标零错误编译验证，产出最终 Report 并清理 132.1 MiB 临时缓存。
- Decision: 保留 `PrimaryNavigation` 既有根页/底栏几何合同与 `MobilePreferences.enableAudioControl` 持久化向后兼容；全量 7 大并发加载页面接入 `AppGroupedRequestState`；`OfficialTouchLayoutPreviewView`/`SavedTouchLayoutPreviewView` 正式解耦返回与保存。
- Risk/Blocker: 无工程阻塞；真机实测与模拟 UI 截图复核待用户验收。
- Update (Round 2): 追加完成全量 9 类二级列表/详情页等几何冷加载骨架屏补齐与 `hasSnapshot == true` 禁止增量刷新正文插行治理；Swift 6 四目标复验 0 错误、零跳动运行时断言 4/4 PASS、临时清理 132.9 MiB 归零。
