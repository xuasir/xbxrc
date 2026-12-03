# iOS 品牌视觉体系彻底融合与 PC 页面要素功能对齐 Report

## Summary

已完成 RFC [2026-12-03-ios-pc-brand-feature-alignment.md](../rfcs/2026-12-03-ios-pc-brand-feature-alignment.md) 中的全部 **M1–M7** 里程碑。iOS 端已彻底去除旧版墨绿/薄荷绿的“模型模板感”，与 PC 端 **Play Xbox / XBXRC 品牌视觉体系**深度融合，同时保留悬浮胶囊底栏、原生返回手势、触控布局库与 App 图标等 iOS 专属体验，并在真实 Rust UniFFI 数据合同边界内补齐全部核心页面要素与实用功能。

## Delivered Changes

- **M1 — 品牌设计令牌、画布材质、登录页与融合悬浮导航壳层**
  - [AppRootView.swift](../../iosapp/XBXRC/App/AppRootView.swift)：更新 `AppThemePaletteHex` / `AppThemePalette`（Dark `#07090B` / Light `#F8F9FB`、炭黑 `#17191B`、冷灰描边与顶部高光边），将 `brand`（主 CTA 实底 `#007738` + `onBrand: #FFFFFF`，5.68:1 AA）与 `brandAccent`（文本/图标/下划线/进度条强调，Dark `#2BC24A` / Light `#006E38`，≥ 5.2:1 AA）语义解耦；同步更新 `LaunchBackground` 色彩资源与 PC 同款顶部森林绿 + 绿蓝双极克制环境光。
  - 方案 A 品牌融合版悬浮胶囊底栏：升级为 Play Xbox 炭黑/纯白高透磨砂胶囊 + 顶部高光渐变描边 + 中性选中高亮块 + 底部居中 `16×2.5pt` `brandAccent` 微光指示条 + 控制器入口右上角 `6pt` `success` 实体手柄在线绿点；支持 `MobileStartupPage` 启动默认页面恢复。
  - [AdaptiveSectionNavigation.swift](../../iosapp/XBXRC/Shared/Components/AdaptiveSectionNavigation.swift) & [AppInformationPage.swift](../../iosapp/XBXRC/Shared/Components/AppInformationPage.swift)：升级 `appSurface` 为炭黑/纯白通透玻璃材质，新增 PC `--ui-console-hero-bg` 同款 `appBrandHeroSurface` 对角绿蓝极光表面、中性 `AppSelectionBackdrop`、`AppSettingEffect` 生效时机微标签、`AppEyebrow` 与沉浸式 `AppBrandGameCard`（满铺封面 + 深黑渐隐叠层 + 角标 + 可选 `3pt` 成就进度条）。
  - [XboxLoginView.swift](../../iosapp/XBXRC/Features/Authentication/XboxLoginView.swift)：对齐 PC `Login.vue`，新增右上角快捷语言/外观切换按钮、品牌极光背衬徽标排版与失败态「导出诊断日志」按钮。
- **M2 — 主机页与已安装游戏页对齐**
  - [HostListView.swift](../../iosapp/XBXRC/Features/Hosts/HostListView.swift) & [HostInstalledGamesView.swift](../../iosapp/XBXRC/Features/Hosts/HostInstalledGamesView.swift)：接入 `recentHomeHostID` 上次使用主机记忆与标注；主机 Hero 升级为 PC 标志性对角绿蓝极光玻璃卡；能力与存储双事实卡统一中性冷灰徽章、告警横幅与 `brandAccent` 存储进度条；多主机切换卡改为中性选中高亮；已安装游戏页升级极光头部、更新时间与 `AppBrandGameCard`。
- **M3 — 云游戏首页、浏览筛选与详情页对齐**
  - [CloudFavoritesStore.swift](../../iosapp/XBXRC/Shared/State/CloudFavoritesStore.swift)、[LibraryComponents.swift](../../iosapp/XBXRC/Features/Library/LibraryComponents.swift)、[GameLibraryView.swift](../../iosapp/XBXRC/Features/Library/GameLibraryView.swift)、[CloudLibraryBrowserView.swift](../../iosapp/XBXRC/Features/Library/CloudLibraryBrowserView.swift)、[GameDetailView.swift](../../iosapp/XBXRC/Features/Library/GameDetailView.swift)：新增「热门排行 / 即将离库」排序与键鼠（`mouseKeyboard`）输入筛选；首页补齐账户/浏览目录状态副文、顶部刷新、「继续游玩上次云游戏」快捷按钮（`recentCloudProductID`）与货架计数胶囊；货架与浏览卡升级为 `AppBrandGameCard`；详情页升级 Eyebrow + 完整手柄/触控/键鼠输入标签，并将语言支持重构为按首选游戏语言/应用语言优先排序的紧凑 4 行可折叠表格（`CloudLanguageSupportSorter`）。
- **M4 — 我的（方案 A）、好友、成就、统计与个人游戏详情对齐**
  - [PersonalPages.swift](../../iosapp/XBXRC/Features/Profile/PersonalPages.swift)、[PersonalGameViews.swift](../../iosapp/XBXRC/Features/Profile/PersonalGameViews.swift)、[AchievementComparisonView.swift](../../iosapp/XBXRC/Features/Achievements/AchievementComparisonView.swift)、[XboxAlbumView.swift](../../iosapp/XBXRC/Features/Profile/XboxAlbumView.swift)：保留方案 A「我的」首页结构并将个人身份 Hero 升级为 `appBrandHeroSurface`；好友页补齐「共 X 位好友 · Y 位在线」摘要；成就页补齐个人成就点数与带底部 `3pt` 进度条的 `AppBrandGameCard`；统计页补齐名次排行列表（`PersonalPlaytimeRankRow`）、已知时长口径与独立「全成就游戏」区块；个人游戏详情升级品牌玻璃 Hero 卡（含成就进度条与命中云目录时的「在云游戏中查看」直达入口）。
- **M5 — 设置页与控制器页对齐**
  - [SettingsRootView.swift](../../iosapp/XBXRC/Features/Settings/SettingsRootView.swift)、[MobilePreferences.swift](../../iosapp/XBXRC/Features/Settings/MobilePreferences.swift)、[SettingsView.swift](../../iosapp/XBXRC/Features/Settings/SettingsView.swift)、[ControllerView.swift](../../iosapp/XBXRC/Features/Controllers/ControllerView.swift)、[MobileControllerTools.swift](../../iosapp/XBXRC/Features/Settings/MobileControllerTools.swift) 及触控布局视图：新增跨组本地设置检索（`SettingsSearchCatalog`）与空态提示、统一生效时机微标签（立即/下次连接/下次授权/下次启动）、默认折叠「高级编码与码率」和「高级连接（中继服务器配置）」、新增真实可消费的「启动默认页面」设置；全面将强调色切换至 `brandAccent`。
- **M6 — 串流覆盖层品牌化对齐**
  - [StreamingControlsOverlay.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingControlsOverlay.swift) & [StreamingTouchLayoutPickerPanel.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingTouchLayoutPickerPanel.swift)：浮层底色切换为 PC 炭黑通透玻璃 + `10pt` 利落圆角，激活操作项采用 Xbox Brand Green `#007738` 实底与亮绿微边，保留全部安全区、自动隐藏与横屏危险区置底契约。
- **M7 — 双语词条、设计规范与自动化门禁**
  - [Localizable.xcstrings](../../iosapp/XBXRC/Resources/Localizable.xcstrings)：补全 58 条新增/缺失英文词条，实现全仓中英 100% 覆盖（共 1260 条）。
  - 同步更新 `.agents/skills/xbx-ios-design/` 规范文档（`SKILL.md`、`references/tokens.md`、`references/layout-loading-ux.md`）。
  - [UIDesignContractTests.swift](../../iosapp/XBXRCTests/UIDesignContractTests.swift)：升级新色板 20/20 WCAG AA 对比度门禁，新增启动页解析、云目录热门/离库排序与键鼠筛选、语言支持表排序、设置跨组搜索 4 组自动化单元测试。

## Verification

- **静态审计**：全仓扫描旧墨绿/军绿硬编码（`#202E27`、`#415D4E`、`#344A3F`、`#95E8B1` 等）结果 **0 命中**；全仓 `AppThemePalette.brand` 仅余 8 处，全部严格用于实底 CTA / 激活按钮配纯白前景。
- **Simulator Debug 编译 & 核心测试**：`xcodebuild test` + `test-without-building` 定向核心 14/14 全部通过（`UIDesignContractTests` 11/11、`StreamingControlsStateTests.testStreamingPanelsRenderPhoneTabletAndEnglishLayouts`、`CapabilityMigrationTests.testHostOverviewRendersAtPhoneWindowTabletAndAccessibilitySizes`、`CapabilityMigrationTests.testMobilePreferencesPersistAndProjectServerIndependentlyFromAuthorization`），另 `CapabilityMigrationTests.testInformationPagesRenderAtPhoneTabletAndAccessibilitySizes` 全页面双语无障碍渲染通过（全量扫描 184 通过；4 项非 UI 底层认证/输入测试属既有问题，与本次 UI 变更无关）。
- **iPhoneOS Release 真机编译**：`xcodebuild build -configuration Release -destination 'generic/platform=iOS'` **BUILD SUCCEEDED**（0 错误，含 Store Validation）。
- **边界与格式门禁**：`iosapp/scripts/check-streaming-session-boundary.sh` PASS；`git diff --check` 0 异常。
- **临时产物清理**：已清理本轮 `$PI_SCRATCH_DIR` 下的 `dd-brand-parity`、`dd-device-release` 及测试日志，工作区零临时残留。

## Remaining User Validation

- 实机（iPhone / iPad）深浅色模式与中英文切换下的整体品牌视觉观感、悬浮胶囊底栏与串流浮层手感验收。

## Post-Screenshot Global Audit & Polish

根据实机 4 张截图反馈完成全局共性审查与统一治理：
1. **统一通顶沉浸式详情/身份范式**：移除 `PersonalGameDetailView` 与 `PersonalIdentityHero` 覆盖在通顶艺术背景上的白卡套娃，与 `GameDetailView` 视觉范式保持一致；`AppMetricGrid` 最小列宽提升至 `156pt` 并为 `AppMetric` 增加单行缩放及 `.numeric` 紧凑日期格式，根治中文日期单字孤行换行。
2. **底部悬浮控件呼吸间距**：`AlbumMediaDetailView` 与 `CloudScreenshotPreview` 底部翻页胶囊增加 `navigationInset + 16pt` 间距，`GameDetailView` 底部游玩条增加 `navigationInset + 12pt` 间距；悬浮导航选中图标微抬 `2pt` 避免与底部微光指示条粘连。
3. **截图浏览去弹窗化**：`GameDetailView` 截图预览由 `.sheet` 模态弹窗改为原生 `.navigationDestination` 全屏推入沉浸看图，对齐相册大图的 `< N / M >` 胶囊翻页与缩放体验。
4. **全局去报纸感与去重复堆砌**：重构 `HostListView` 回归通透大画幅硬件主角视觉，精简至“主机名 + 状态型号 + 主次操作”，常态不再立“已开启”能力卡片，仅在能力关闭/离线或无线/跨网告警时呈现提醒，存储信息单源化；同步清理 `HostInstalledGamesView` 与 `GameLibraryView` 顶部的冗余状态/时间眉题及设置页常规项的 `立即生效` 标签框。
- 复验：Simulator Debug + iPhoneOS Release 均 0 错误编译，`UIDesignContractTests`（11/11）、`CapabilityMigrationTests` 主机渲染、`StreamingControlsStateTests` 面板渲染全部通过；临时产物 `1.2G → 0B` 清理归零。
