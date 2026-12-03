# iOS 端 UI 设计体系、单页加载治理与内容可用性综合优化 Report

> 说明：本 Report 总结 `2026-12-03-ios-ui-design-layout-usability` 工程交付、规范 Skill 沉淀与自动化验证结果；所有改动均严格锚定 iOS 真实能力边界、Apple HIG 与 PC `xbx-design` 跨端准则。

## Summary

- Related RFC: [`docs/rfcs/2026-12-03-ios-ui-design-layout-usability.md`](/Users/guo.xu/Documents/code/games/xbxrc/docs/rfcs/2026-12-03-ios-ui-design-layout-usability.md)
- 完成移动端设计规范 Skill（[`.agents/skills/xbx-ios-design/SKILL.md`](/Users/guo.xu/Documents/code/games/xbxrc/.agents/skills/xbx-ios-design/SKILL.md)）建设、收敛删除旧的 `iosapp/DESIGN.md`（同步更新 `iosapp/README.md` 入口），以及覆盖 **色彩对比度、单页多 Loading 治理与零跳动骨架屏、信息层级与能力边界、串流与触控可用性、图片缓存、死代码清理与中英国际化** 的 M0–M6 全量改造。

## Delivered

1. **移动端设计规范 Skill 与跨端体系对齐（M0）**：
   - 新建 `.agents/skills/xbx-ios-design/`（`SKILL.md` + `references/tokens.md`、`references/components.md`、`references/layout-loading-ux.md`），系统沉淀 Single Loading Owner、WCAG 2.1 AA 对比度矩阵、组件角色规范、真实能力边界与 PC↔iOS 跨端对齐表；收敛删除旧的 `iosapp/DESIGN.md` 并更新 `iosapp/README.md` 指向新 Skill。
2. **色彩对比度修复、语义令牌与组件角色清晰化（M1）**：
   - `AppThemePalette` / `AppThemePaletteHex` 校准浅色品牌绿为 `#006E38`（全表面 ≥ 5.12:1），补齐深浅色均 ≥ 4.5:1 的 `success / warning / danger / info` 语义色板；
   - 修复 `HostStreamButton` 与 `StreamingPlayerView` 重连按钮暗色模式白字撞薄荷绿（`1.45:1` → `9.76:1`）；
   - `AppSettingsNavigationLink` 补右侧 chevron、`AppSettingsExternalLink` 补外链箭头、`AppSettingsActionButton(.destructive)` 补 `danger` 警示色；`appPageToolbar` 支持 `.modal` 模式显示 `xmark` 关闭图标（适配成就详情与游戏截图 Sheet）并放宽长标题宽度；
   - 清理全部 7 个零引用历史死视图（含删除 `OrbitCardCarousel.swift` 并同步 `project.pbxproj`）。
3. **根治单页多 Loading 与共享图片缓存统一（M2）**：
   - 在 `AppSectionRequestState.swift` 新增 `AppGroupedRequestPlanner`、`AppGroupedRequestState` 与 `silentLoading` 能力，保证同页面/同语义区至多渲染 1 条加载提示，同时保留每个失败来源的独立整行可重试入口；
   - 全量治理 7 大并发加载页面（`ProfileView`、`HostInstalledGamesView`、`PersonalGameDetailView`、`GameDetailView`、`CloudLibraryBrowserView`、`GameLibraryView`、`XboxAlbumView` 及 `AchievementComparisonView`）；
   - `CloudGameRemoteImage` 取消小封面内转圈 `ProgressView()` 改为静态渐变占位；重写 `GameLibraryLoadingView`（3 组方形货架）与 `HostListLoadingView`（左图右文）严格对齐真实页面消除 CLS；
   - **追加收口（全量等几何骨架 + 增量零跳动 CLS 治理）**：在 `SkeletonPulse.swift` 沉淀 `AppMediaGridSkeleton`、`AppAlbumGridSkeleton`、`AppListRowsSkeleton`、`AppMetricGridSkeleton`、`AppTextBlockSkeleton` 5 个与真实组件同几何的复用骨架，全面覆盖云游戏浏览、安装游戏、好友列表/详情、游玩历史/统计、个人游戏详情、云游戏详情、成就列表/对比、Xbox 相册与已保存/官方触控布局页；`AppSectionRequestState` 与 `AppGroupedRequestPlanner` 在 `hasSnapshot == true` 时一律禁止向正文流插入 `正在更新…` 行，彻底消除顶栏刷新与后台同步导致的整页上下跳动，并同步固化至 `.agents/skills/xbx-ios-design/` 与 `UIDesignContractTests`。
   - 全量 8 处原生 `AsyncImage` 迁移至 `SharedRemoteImage`（当前全仓 0 处裸 `AsyncImage`），`LibraryPosterCard` 补齐 `preferredImageURL` 与 `onSuccess` 回写。
4. **信息层级与核心页面内容排布重塑（M3）**：
   - **主机与安装游戏**：将“开始游玩”升级为高权重实色品牌主 CTA，次级动作统一为独立表面按钮；露出真实 `wirelessWarning` / `outOfHomeWarning` 提醒及不可串流时的 `readinessDescription` + “重新检测”快捷入口；复用 `AppRefreshButton`；修复 `ConsoleSeriesS` 匹配与 `HostSwitcherItem` 动态高度；
   - **云游戏与详情**：统一“新入库 / 全部云游戏”命名，过滤无内容且无失败的空货架；货架补齐长按收藏/置顶菜单；搜索页自动展开聚焦，全站可搜列表补 `.scrollDismissesKeyboard(.interactively)`；详情页重排为“身份 → 关于游戏 → 截图 → 发行信息与特性 → 我的游戏记录 → 触控布局”，溢出菜单修正为 `ellipsis`，收紧底部播放条，截图预览升级为支持左右翻页与双指/双击缩放的 Modal；
   - **我的、个人详情与相册**：`ProfileView` 增补顶部 `AppRefreshButton`、iPad 宽屏双列排布并将“退出登录”移至底部独立危险行；好友行增补在线状态圆点；`PersonalGameDetailView` 收紧固定头部高度释放约 80pt 滚动空间；`AlbumMediaDetailView` 取消单选项菜单直达分享并支持上一项/下一项连续切换；`XboxLoginView` 补充品牌副标题定位。
5. **串流、触控、控制器与设置闭环（M4）**：
   - **串流控制层**：取消 `StreamingControlsOverlay` 操作轨 `height * 0.5` 硬裁切，按安全区自适应展开并将“结束串流 / 关闭主机”以分隔线 + `danger` 色固定在底端不被滚走；首次串流增加一次性 3.5 秒轻手势引导；`MobilePictureSettingsView` 统一使用 `AppSettingsPicker`；
   - **触控布局预览与编辑**：`OfficialTouchLayoutPreviewView` 与 `SavedTouchLayoutPreviewView` 正式解耦左上角返回（仅退出/变更确认）与右上角显式保存，同步更新 `SavedOfficialTouchLayoutInteractionTests.swift` 5 处保存断言；`TouchLayoutWorkspace` 在展开设置面板时恢复键盘避让；
   - **设置与控制器**：移除零消费空转开关“显示音量控制”（保留 `MobilePreferences.enableAudioControl` 字段向后兼容）；清理 `AppearanceSettingsView` 重复外观 Picker 并绘制 3 款真实配色图标预览；TURN 模板复制增补状态反馈；手柄设置页无手柄连接时降频至 250ms 轮询并统一恢复默认映射行样式与按键徽标。
6. **国际化补全与自动化设计合同门禁（M5）**：
   - 补齐 `Localizable.xcstrings` 共 66 条英文翻译（清零全部 50 条历史中文缺口 + 本轮新增文案），升级 `LibraryPresentation.metadata` 与 `StreamingTouchQuickSwitch` 按应用 locale 本地化；
   - 新增 [`UIDesignContractTests.swift`](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/UIDesignContractTests.swift) 登记进 `XBXRCTests` 测试目标。

## Changes

- 规范与文档：`.agents/skills/xbx-ios-design/`（4 文件）、删除 `iosapp/DESIGN.md`、更新 `iosapp/README.md`、`docs/rfcs/2026-12-03-ios-ui-design-layout-usability.md`、`docs/reports/2026-12-03-ios-ui-design-layout-usability.md`、`docs/project-task.md`
- 公共壳层与组件：`AppRootView.swift`、`AdaptiveSectionNavigation.swift`、`AppInformationPage.swift`、`AppSectionRequestState.swift`、`CircularCardCarousel.swift`、删除 `OrbitCardCarousel.swift`
- 业务视图与资源：`XboxLoginView.swift`、`HostListView.swift`、`HostInstalledGamesView.swift`、`GameLibraryView.swift`、`CloudLibraryBrowserView.swift`、`GameDetailView.swift`、`LibraryComponents.swift`、`LibraryPresentation.swift`、`ProfileView.swift`、`PersonalPages.swift`、`PersonalGameViews.swift`、`XboxAlbumView.swift`、`AchievementsView.swift`、`AchievementComparisonView.swift`、`ControllerView.swift`、`SettingsRootView.swift`、`SettingsView.swift`、`MobileSettingsControls.swift`、`MobileControllerTools.swift`、`MobileTurnSettingsView.swift`、`OfficialTouchLayoutPreviewView.swift`、`SavedTouchLayoutsView.swift`、`TouchLayoutSettingsViews.swift`、`StreamingPlayerView.swift`、`StreamingControlsOverlay.swift`、`StreamingTouchQuickSwitch.swift`、`Localizable.xcstrings`
- 工程与测试：`XBXRC.xcodeproj/project.pbxproj`、`UIDesignContractTests.swift`、`SavedOfficialTouchLayoutInteractionTests.swift`

## Validation

- **Swift 6 四目标严格类型检查全量 0 错误**：
  - `XBXRC`（`arm64-apple-ios26.0-simulator` Debug）：`EXIT=0`
  - `XBXRC`（`arm64-apple-ios26.0` Device Release，含 MetalFX 分支）：`EXIT=0`
  - `XBXRCTests`（全部 23 个测试文件含新增 `UIDesignContractTests.swift`）：`EXIT=0`
  - `XBXRCUITests`（全部 4 个 UI 测试文件）：`EXIT=0`
- **自动化合同与工程校验全通过**：
  - `plutil -lint iosapp/XBXRC.xcodeproj/project.pbxproj`：`OK`
  - WCAG 2.1 AA 对比度门禁：暗色/浅色 20/20 核心令牌组合全部 `>= 4.5:1`
  - `AppGroupedRequestPlanner` 零跳动（`hasSnapshot == true` 抑制正文插行、冷加载单提示、失败逐源保留）与 `XboxHostSummary` Swift 运行时断言：全部 `PASS`
  - `Localizable.xcstrings`：1156 条键，0 条含中文键缺失英文翻译
  - 全仓代码核查：0 处裸 `AsyncImage`、0 处遗留死视图、0 处串流会话边界违规、`xbx-ios-design` 4/4 文档齐全、`git diff --check` 0 问题
- **临时产物清理**：
  - 会话临时目录 `$PI_SCRATCH_DIR` 两轮（含临时 WebRTC 解压缓存、DerivedData、swiftmodule 与日志）均已全部清理归零（本轮 `136,100 KB -> 0 KB`，释放约 `132.9 MiB`），磁盘可用 `69 GiB`。

## Risks

- 模拟器内完整 `xcodebuild test` 运行与真机实测（真实 Xbox 账号并发拉取、实体蓝牙手柄、真实 xCloud/xHome 横屏串流控制轨与触控预览保存流）尚未在实机运行，待用户实机/Xcode 验收。

## Follow-up

- 在真机 / Xcode 中复核：
  1. 深浅色模式与大字号下主机页主 CTA、无线/跨网警告及离线“重新检测”流；
  2. “我的”、安装游戏、云游戏浏览与个人游戏详情并发加载时的单 Loading 体验与局部失败重试；
  3. 云游戏详情内容排布、截图缩放翻页、相册直达分享与上一项/下一项切换；
  4. iPhone 横屏串流操作轨危险区固定置底与一次性手势提示，以及触控布局预览“返回不保存 / 保存显式落盘”。

## Round 2：页面交互流程、内容排布与易用性全量收口（P0 + P1 + P2）

- **P0 交互缺陷与高危防误触（6 项全收口）**：
  1. `HostListView`：主机 Hero 与长按切换菜单「关机」接入 `.confirmationDialog` 二次确认；将电源指令执行态与 `host.canStartRemotePlay` 解耦，执行期间显示「正在开机…/正在关机…」加载态且不再闪现「重新检测」与未就绪提示。
  2. `PersonalGameViews`（`PersonalGameDetailView`）：查看好友游戏详情（`targetID != nil`）时隐藏 `.album` 页签并在初始化时兜底归位，消除好友页展示本人相册的上下文错乱。
  3. `AchievementComparisonView`：已加载但本人未游玩该游戏时不再永久显示“状态待载入”而准确呈现“未游玩”；「待解锁」筛选将 `row.own == nil` 视为待解锁并明确筛选说明与解锁时间 `locale`。
  4. `XboxAlbumView`：切换 `AlbumFilter` 或 `gameOptions` 变化时自动校准并复位悬空的 `gameFilter`，消除下拉标签显示“全部游戏”实际按已失效游戏过滤的错位。
  5. `PersonalGameViews`（`GameHistoryView`）：将默认排序移至 `init` 初始化，移除 `.task` 中的强制覆盖，保留用户切换 Tab 后的排序偏好。
  6. `GameLibraryView` & `CloudLibraryBrowserView` & `AppInformationPage`：未登录时隐藏云游戏顶栏「收藏/搜索」入口；侧边栏路由增加 `.id(route)` 隔离局部搜索与筛选态；`AppContentSearch` 补齐 `initiallyExpanded` 变更同步与聚焦失焦收口。
- **P1 内容排布与操作效率（8 项全收口）**：
  - `SettingsRootView`（`ConnectionSettingsView`）：移除整页 `.disabled(isApplying)` 锁滚动，为「授权地区」增加未应用变更提示与按需启用，「刷新可用服务器」补齐加载与结果反馈并将状态消息内联到顶部操作区。
  - `GameDetailView`：无个人记录事实且无 `xboxTitleID` 时隐藏空「我的游戏记录」区；顶栏收藏星标补齐品牌色选中态与 `44×44` 点击区；排队状态补齐加载与失败文案；语言支持按当前应用语言优先并折叠其余语言。
  - `PersonalGameViews`（`PersonalGameDetailView`）：非安装且无简介游戏在「概览」展示紧凑「游玩概况」指标卡与明确无简介说明，消除大面积空白。
  - `ControllerView`：为摇杆与震动通道补充显式 `AppSegmentedFilter` 与示意图双向联动，并补充手柄不支持所选震动通道时的明确提示；`ControllerTouchSettingsView` 统一使用 `AppSettingsNavigationLink`。
  - `StreamingTouchLayoutPickerPanel`：先过滤再渲染「最近使用/此游戏常用」分组头，补充搜索清除按钮、无匹配空态、交互式收起键盘与安全区居中避让。
  - `StreamingControlsOverlay`：默认自动收起延长至 8 秒，滚动轨道重置计时器，静音/画面比例/性能指标等图标操作补充本地化 Toast 确认。
  - `HostListView`：窄屏次要动作行使用 `ViewThatFits` 自适应换行，避免 3 按钮同排文字截断。
  - `HostInstalledGamesView` / `CloudLibraryBrowserView` / `GameHistoryView` / `FriendsView` / `AchievementComparisonView` / `XboxAlbumView`：统一补齐就地「重置筛选 / 查看全部媒体」出口、`CloudLibraryBrowserView` & `XboxAlbumView` 顶栏刷新按钮，以及收藏页上移/下移自动切回默认排序即时生效。
- **P2 易用性打磨（5 项全收口）**：
  - `AlbumMediaDetailView` 补齐双指缩放、双击放大与未缩放态左右滑动翻页手势；`GeneralSettingsView` 双关闭反馈时禁用试听并提示原因；`DiagnosticsSettingsView` 补齐导出进行中文案并将 1Hz 轮询收敛为仅录制进行中触发；`FriendDetailView` 「最近游玩」超 5 款时在区块头提供「查看全部」直达入口。
- **Round 2 复验结果**：
  - 新增 33 条英文翻译写入 `Localizable.xcstrings`（JSON 合法、本轮 diff 缺失键 `0`）；
  - Swift 6 四目标严格类型检查全量 `PASS`（Simulator Debug 127 files、Device Release 127 files、XBXRCTests 19 files、XBXRCUITests 4 files，均 0 error）；
  - `plutil -lint project.pbxproj`、`git diff --check -- iosapp/`、0 裸 `AsyncImage` 全部通过，无新增临时产物。

## Round 3：PC ↔ iOS 页面要素对齐（主机、云游戏、详情与我的/好友页）

- **主机页（对齐 PC `Home.vue`）** — `HostListView.swift`：
  - Hero 区增加「远程游玩 · 型号」Eyebrow、常驻就绪说明、同步时间（`更新于 HH:mm`）与待机可唤醒动态主 CTA 文案（「唤醒并游玩」/「开始游玩」，保留 `PCPageInteractionTests` 既有无障碍标签契约）。
  - 新增独立双事实卡片区 `HostFactsSection`（宽屏 2 列并排、窄屏纵向堆叠）：**远程能力与网络**（带绿/黄/灰圆点的「主机串流」「远程唤醒」状态胶囊 + 无线/跨网提醒）与 **存储空间**（逐设备展示名称、可用/总容量及进度条）。
  - 多主机切换区补齐「切换主机 · 共 N 台」区块头，每张切换卡补齐 1 行就绪说明；冷加载骨架屏同步补齐双事实卡片占位，保持零 CLS。
- **云游戏首页与详情页（对齐 PC `XCloud.vue` & `CloudGameDetail.vue`）** — `GameLibraryView.swift`、`GameDetailView.swift`：
  - 云游戏首页顶部补齐目录概况条（`共 N 款云游戏 · 更新于 HH:mm`）与横向栏目快捷跳转胶囊（`ScrollViewReader` 平滑滚动直达各货架）。
  - 云游戏详情页头部补齐分类与分级胶囊，排队时间失败态补齐内联「重试」按钮，截图区块头补齐总数并在缩略图右下角增加全屏放大角标，「我的游戏记录」拆分为「成就与游玩统计」「Xbox 相册」双直达入口。
- **我的与好友页（对齐 PC `AccountPanel.vue`）** — `ProfileView.swift`、`PersonalPages.swift`：
  - 「我的」页概况标题旁补充同步时间（`更新于 HH:mm`）；「好友」页区块头补充总人数与在线人数汇总（`共 N 位 · M 位在线`）。
- **复验**：新增 13 条英文翻译写入 `Localizable.xcstrings`（缺失键 `0`、JSON 合法），Swift 6 四目标严格类型检查全量 `PASS`（0 error），`git diff --check -- iosapp/` 通过。
