# iOS 品牌视觉体系彻底融合与 PC 页面要素功能对齐 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。

## Status

- Completion: 已完成（工程交付与自动验证通过，实机视觉待用户验收）
- Current State: completed
- Owner: main-window
- Last Updated: 2026-12-03

## Confirmed Decisions（已与用户确认）

1. **底部一级导航形态（方案 A — 品牌融合版悬浮胶囊）**：保留 iOS 原生手势友好的悬浮胶囊形态，彻底摒弃旧版泛绿厚雾质感，改用 Play Xbox 深邃炭黑/纯白磨砂玻璃 + 顶部玻璃高光边 + 极克制 Xbox 绿蓝微反射 + 中性选中块 + 底部微品牌光条 + 控制器连接绿点。
2. **「我的」页面结构（方案 A）**：保留移动端「我的」首页（品牌玻璃身份 Hero + 游戏与成就概况 + 好友/成就/游玩统计/Xbox 相册 4 入口 + 底部退出登录），在各子页与个人游戏详情页补齐全部 PC 要素与交互。
3. **品牌融合总原则**：iOS 风格**彻底品牌化**（消灭“模型味 / 抹茶绿卡片 / 通用 SwiftUI 表单感”），与 PC 端共享统一的 **Play Xbox / XBXRC 品牌识别基因**，同时在原生交互形态上（悬浮胶囊底栏、原生边缘侧滑返回、下拉刷新、长按菜单、安全区避让、触屏布局与 App 图标）做自然优雅的 iOS 场景融合，不机械照搬桌面端布局。

## Background

- 对比 PC 端真源（`src/styles/_theme-foundation.scss`、`_theme-semantic.scss`、`AppShellLayout.vue`、`Home.vue`、`XCloud.vue`、`CloudGameDetail.vue`、`GameCard.vue`、`My.vue`、`Setting.vue`、`StreamActionSheet.vue`）与 iOS 当前实现（`AppRootView.swift`、`AdaptiveSectionNavigation.swift`、`AppInformationPage.swift`、`LibraryComponents.swift` 等），现阶段 iOS 仍带有明显“AI 模型生成 / 墨绿模板风”的根因有 5 点：
  1. **色板偏绿发灰**：PC 深色画布为深邃黑曜石 `#07090B`、炭黑玻璃表面 `#17191B → #060709`、浅色冷白灰 `#F8F9FB`；iOS 当前却是发灰的墨绿画布 `#202E27`、军绿面板 `#415D4E`、绿灰筛选槽 `#31433B / #607568`、薄荷白 `#F6FAF8`。
  2. **品牌主按钮失真**：PC 深浅模式主 CTA 统一采用正宗 **Xbox Brand Green `#007738` + 纯白字 `#FFFFFF`**（对比度 `5.68:1`，稳健满足 WCAG AA）；iOS 因把 CTA 实底与文字强调绑定到同一 `brand` 令牌，暗色被迫退化成粉嫩荧光薄荷绿 `#95E8B1` 配深字，丢失品牌沉稳感。
  3. **泛绿雾选中态与大面积雾状环境光**：iOS 选中态、标签、底栏、串流面板（`#344A3F`）与启动屏（`#202E27`）普遍叠加绿雾，缺乏 PC 端“黑曜石冷峻基底 + 克制顶部森林绿/青蓝双极微光 + 中性白阶选中态 + 精准品牌绿点睛”的高级感。
  4. **卡片与排版仍偏通用表单/列表感**：iOS 云游戏/成就卡片采用“方图+下方两行白字”的通用列表模板，缺少 PC `GameCard` 的标志性沉浸式封面渐隐叠层与角标气质；主机 Hero 缺少 PC 标志性对角绿蓝极光玻璃卡与 Eyebrow 排版韵律；设置与筛选槽圆润厚重。
  5. **页面要素与功能滞后于 PC 近期演进**：登录、主机、云游戏、我的/详情、控制器与设置均存在与 PC 端不一致的功能缺口（详见 Scope）。

## Goal

- 建立双端同源的 **XBXRC 品牌视觉体系（PC Play Xbox DNA × iOS Native Fusion）**，让用户打开 iOS 端的第一眼即能感受到与 PC 端一致的品牌沉稳感与精工质感，同时保持一流的 iOS 原生触控流畅度。
- 在真实 Rust UniFFI / 数据合同能力边界内，逐页对齐 PC 端核心页面要素与实用功能，且零回退现有单加载治理（CLS=0）、WCAG 2.1 AA 对比度、双语完整度与 iOS 专属能力。

## Design System Specification（彻底品牌化 × iOS 融合规格）

### 1. 品牌色彩令牌（`AppThemePalette` 语义解耦）

| 语义令牌 | Dark（对齐 PC） | Light（对齐 PC） | 角色与对比度说明 |
| :--- | :---: | :---: | :--- |
| `canvas` | `#07090B` | `#F8F9FB` | 全局画布基色（对齐 PC `$color-slate-950` / `$color-slate-50`）；`LaunchBackground` 暗色同步更新为 `#07090B` |
| `brand` | `#007738` | `#007738` | **主 CTA 实底专用**（开始游玩 / 登录 Xbox / 确认主操作），按压态 `#008746` |
| `onBrand` | `#FFFFFF` | `#FFFFFF` | `brand` 实底上的前景文字与图标（对比度 **5.68:1** ≥ 4.5:1） |
| `brandAccent` | `#2BC24A` | `#006E38` | **文本/图标/下划线/进度条/勾选强调**（对齐 PC `--brand-accent`；对 `canvas` **8.63:1 / 6.07:1**，对 `filterTrack` **7.36:1 / 5.20:1**） |
| `textPrimary` | `#FFFFFF` | `#202329` | 主标题、正文、核心数值（**19.9:1 / 15.1:1**） |
| `textSecondary` | `#B9BEC6` | `#525963` | 副标题、描述、时间戳、辅助说明（对齐 PC `$ui-page-text-soft-*`；**10.6:1 / 6.7:1**） |
| `icon` | `#D7DBE0` | `#525963` | 导航常态图标与行首图标（对齐 PC `--ui-icon-text`） |
| `panel` | `#17191B` | `#FFFFFF` | 实底回退面板（`reduceTransparency`）与浮层基准色（对齐 PC `$color-slate-820`） |
| `filterTrack` | `#16191D` | `#E8ECF0` | 筛选/搜索/分段控件底槽（纯中性冷灰，彻底去绿） |
| `filterSelection` | `#2B3038` | `#FFFFFF` | 分段控件激活块（中性微亮阶，彻底去绿） |
| `border` | `#9B9EA4` 17% | `#0F172A` 8% | 细腻冷灰描边（对齐 PC `--ui-border-subtle`） |
| `surfaceEdge` | `#FFFFFF` 6% | `#FFFFFF` 80% | 面板顶部 `1pt` 玻璃高光边（对齐 PC `--ui-material-edge`） |
| `ambientPrimary` | `#566A57` | `#566A57` | 顶部居中克制森林绿环境光（Dark 36% / Light 8%，不再全屏泛白绿） |
| `ambientBrand` / `ambientCyan` | `#008746` / `#007DB5` | `#008746` / `#007DB5` | 左右双极极淡微光（Dark 8% & 7% / Light 5% & 4%，对齐 PC `AppShellLayout.vue`） |
| `success` / `warning` / `danger` / `info` | `#73D9B2` / `#FDB900` / `#FF6B6B` / `#52AAFF` | `#006E38` / `#9A5B00` / `#C62828` / `#005A9E` | 语义状态色（全 8 组对画布均 **≥ 5.15:1** WCAG AA） |

### 2. 材质与几何体系（Play Xbox Glass × Apple HIG）

- **标准品牌玻璃表面（`appSurface`）**：
  - Dark：对角炭黑微透渐变 `#17191B 68% → #090B0E 48%` + `1pt` `border` 描边 + 顶部 `1pt` `surfaceEdge` 高光细线 + 克制阴影（`black 24% r:12 y:6`）；`reduceTransparency` 时使用实色 `#17191B`。
  - Light：通透纯白渐变 `white 96% → white 92%` + `1pt` `border` + 轻微阴影（`black 5% r:8 y:3`）。
- **品牌极光 Hero 表面（`appBrandHeroSurface`，主机 Hero / 重点展示卡专属）**：
  - 在标准玻璃表面内叠加 PC `--ui-console-hero-bg` 同款极克制双极极光：左上角径向光 `#6FDC94 8%` + 右下角径向光 `#006EA5 8%`（浅色降至 `6% / 5%`），`10pt` 利落圆角，一眼识别 XBXRC 品牌基因。
- **中性选中态（`AppSelectionBackdrop`）**：
  - 去除旧版 `brand.opacity(0.16)` 绿雾，收敛为中性微亮表面（Dark `white 10%` + `1pt white 12%` 细边；Light `black 6%` 或纯白浮卡 + 细边）。
- **锐利克制圆角尺度**：
  - 小按钮/设置行/输入槽：`6pt`；常规卡片/游戏封面：`8pt`；Hero 大卡/浮层/弹窗：`10pt`；仅**悬浮导航底栏、分段槽、状态徽标**保留 iOS 融合胶囊形态。
- **通顶背景暗角（`AppArtworkBackdrop`）**：
  - 渐变落底由旧版墨绿改为新 `canvas`（`#07090B` / `#F8F9FB`），顶部与底部叠加 PC `--ui-media-hero-shade` 同款戏剧化暗角渐隐，保证白色媒体文字高可读。

### 3. iOS 专属场景的优雅品牌融合规范

- **悬浮胶囊底栏（方案 A 融合）**：
  - 几何延续已验证的 `24pt` 左右/底部安全区留白、`560pt` 最大宽、`88pt` 滚动避让与 `48pt` 触控高度；
  - 外框材质升级为 **Play Xbox 炭黑/纯白高透磨砂胶囊**（Dark：`.ultraThinMaterial` + `#0C0E12 72%` 叠底 + 顶部 `1pt` 微高光边 + 极淡绿蓝双极边框辉光；Light：`.ultraThinMaterial` + `white 78%` + 细冷灰描边）；
  - 内部激活态：中性高亮胶囊底（`AppSelectionBackdrop`）+ 图标高亮 + 底部居中一条 `14×2.5pt` 的 `brandAccent` 微光指示条，形成“克制中见 Xbox 绿”的点睛效果；
  - 控制器 tab 右上角叠加 `5pt` `success` 在线绿点（实体手柄连接时自动点亮，对齐 PC `TopNavBar`）。
- **沉浸式品牌游戏封面卡（`AppBrandGameCard`）**：
  - 融合 PC `GameCard.vue` 的标志性美学与 iOS 触控习惯：封面图满铺 `8pt` 圆角容器 + `1pt` 细微描边 + 底部深黑平滑渐隐叠层（承载元信息与 1–2 行标题，避免图文割裂的模板列表感）+ 左上角精简徽章（如“已置顶”/“官方触控”）+ 右上角收藏星标状态；
  - 成就游戏卡底部贴合 `3pt` 品牌绿进度条；严格保持小卡零 `ProgressView` 转圈，保留 iOS 按压缩放反馈与长按快捷菜单。
- **排版与信息韵律**：
  - 重点页面引入 PC 标志性的 **Eyebrow 微字距引导行**（如 `远程游玩 · Xbox Series X`、`XBOX 云游戏`、`串流控制`）+ 紧字距粗体标题 + `.monospacedDigit()` 等宽数字；
  - 严格保留现有 Dynamic Type、`appUsesCompactTypography`（`< 360pt`）、iPad `>= 900pt` 宽屏分栏与 `44×44pt` 最小触控热区。

## Scope

- In scope:
  - **M1 — 品牌设计令牌、画布材质、登录页与融合悬浮导航壳层**
    - `AppRootView.swift`、`AdaptiveSectionNavigation.swift`、`AppInformationPage.swift`、`LaunchBackground` 色彩资源、`XboxLoginView.swift`、`MobilePreferences.swift`。
    - 落地完整新色板（`brand` / `brandAccent` 解耦）、PC 同款双极微光画布、炭黑/纯白玻璃表面与 `appBrandHeroSurface`、中性选中态、品牌化悬浮胶囊底栏（含底部微光条与手柄在线绿点）、启动默认页面偏好（主机 / 云游戏 / 上次访问）。
    - 登录页对齐 PC `Login.vue`：顶部右上角快捷**语言切换 / 外观切换**按钮、PC 品牌徽标与状态引导文案、登录失败态结构化提示与**导出诊断日志**按钮（复用 `IOSRuntimeTrace` 导出）。
  - **M2 — 主机页与已安装游戏页对齐**
    - `HostListView.swift`、`HostInstalledGamesView.swift`、`MobilePreferences.swift`（新增 `recentHomeHostID` 记忆）。
    - 选中主机升级为 PC 标志性 **Brand Hero 卡片**（Eyebrow `远程游玩 · 型号 · 上次使用`、主机名、状态点、描述、Xbox 绿主 CTA「开始游玩 / 唤醒并游玩」、次操作「安装游戏 / 电源 / 离线重检」、主机透明主图），并展示**上次更新时间**。
    - 拆分独立双事实卡：**能力与网络告警卡**（远程游玩 / 远程唤醒状态徽章 + 无线网络 / 跨网告警横幅）+ **存储空间卡**（逐盘可用容量 + 品牌绿进度条）。
    - 多主机切换区对齐 PC `ConsoleStatusCard` 风格（标题 + 数量提示 + 中性选中卡片）。
    - 安装游戏页补齐更新时间、逐盘进度条卡、搜索清空与品牌游戏卡。
  - **M3 — 云游戏首页、浏览筛选与详情页对齐**
    - `GameLibraryView.swift`、`CloudLibraryBrowserView.swift`、`GameDetailView.swift`、`LibraryComponents.swift`、`LibraryPresentation.swift`、`MobilePreferences.swift`（新增 `recentCloudProductID / recentCloudName` 记忆）。
    - 首页补齐目录状态/更新时间副文、顶部刷新入口、**「继续游玩上次云游戏」快捷按钮**、**快速栏目跳转条**（最近游玩 / 收藏 / 新入库 / 热门游戏 / 即将离库 / 全部云游戏）、货架数量标注及 `AppBrandGameCard` 沉浸式封面卡。
    - 浏览页补齐**「热门 / 即将离库」排序**、**输入方式筛选（全部 / 官方触控 / 键鼠）**与一键**「清除筛选」**。
    - 详情页升级为 PC 风格**沉浸式 Hero**（宽幅封面暗角渐隐 + Eyebrow「Xbox 云游戏」+ 标题 + 发行商 + 分类/分级 Chip + 醒目 Xbox 绿「开始游玩」CTA + 准入/排队等待状态与重试；保留滚动后吸底游玩条）、补齐手柄/键鼠/官方触控完整输入标签、**语言支持改用紧凑表格（按用户语言优先排序 + 默认折叠前 4 项可展开全部）**；保留游戏触控布局入口与全屏缩放翻页预览。
  - **M4 — 我的（方案 A）、好友、成就、统计与个人游戏详情对齐**
    - `ProfileView.swift`、`PersonalPages.swift`、`PersonalGameViews.swift`、`XboxAlbumView.swift`。
    - 「我的」首页保留方案 A 结构，身份 Hero 升级为品牌玻璃身份卡，概况与 4 入口统一至新玻璃材质。
    - 好友页补齐**「共 X 位好友 · Y 位在线」统计摘要**、搜索清空与 PC 玻璃行。
    - 成就/游戏历史页补齐个人成就点数摘要，游戏卡升级为带**成就进度条**的沉浸式封面卡。
    - 游玩统计页补齐**排名编号列表视图**（名次 + 封面 + 最近游玩 + 全成就标 + 右侧时长）与独立**「全成就游戏」区块**，顶部对齐 3 指标卡（已记录总时长含已知数口径 / 已载入游戏 / 全成就游戏）。
    - 个人游戏详情页升级为 PC 风格玻璃 Hero 卡（含成就进度条与主机串流入口），命中云目录 `productID` 时补齐**「在云游戏中查看」直达入口**。
    - 相册页统一品牌卡片与控件材质，保留直达分享与前后翻页。
  - **M5 — 设置页与控制器页对齐**
    - `ControllerView.swift`、`MobileControllerTools.swift`、`SettingsRootView.swift`、`SettingsView.swift`、`MobileSettingsControls.swift`、`MobilePreferences.swift`。
    - 设置页补齐：**跨组本地搜索过滤与清空**、统一**生效时机微标签**（立即生效 / 下次连接 / 下次授权 / 下次启动）、**高级画质与码率**及**高级连接（自定义 TURN）**默认折叠、新增真实可消费的**「启动默认页面」**设置；表单行卡全面切至 PC 炭黑/纯白玻璃材质，去除 SwiftUI 默认表单感。
    - 控制器页统一品牌玻璃卡片与图示材质，同步手柄在线状态至底栏绿点，完整保留触屏手柄与官方/社区布局能力。
  - **M6 — 串流覆盖层品牌化对齐**
    - `StreamingControlsOverlay.swift`、`StreamingDiagnosticsView.swift`、`StreamingTouchLayoutPickerPanel.swift`。
    - 快捷按钮、双栏控制栏、画面调节半屏、诊断面板与布局选择浮层材质统一为 PC 炭黑通透玻璃 `#121417` + 细冷灰描边 + Xbox 绿激活态 + 清晰危险操作分隔线，保留全部安全区、自动隐藏、双指呼出与横屏危险区置底契约。
  - **M7 — 双语词条、设计规范文档与自动化门禁**
    - 更新 `iosapp/XBXRC/Resources/Localizable.xcstrings`（100% 中英覆盖）；
    - 同步更新 `.agents/skills/xbx-ios-design/` 全部 4 份文档，固化新版品牌体系与 iOS 融合规则；
    - 升级 `UIDesignContractTests.swift` 与新增逻辑单测，完成编译、测试、边界检查与临时产物清理。
- Out of scope:
  - 不修改 PC 端代码与 Rust 公共传输/信令/媒体核心逻辑；
  - 不暴露无运行期消费者的假开关（继续隐藏 `enableAudioControl`）；
  - 不变更串流热路径执行域、WebRTC 或 Metal 渲染管线；
  - 不删减 iOS 专属的触控布局系统、官方/社区布局或 App 图标功能。

## Plan

1. **M1 — 品牌设计令牌、画布材质、登录页与融合悬浮导航壳层**
   - 更新 `AppThemePalette`、`AppThemeBackground`、`AppSurfaceModifier`、`AppSelectionBackdrop`、`AppArtworkBackdrop`、`LaunchBackground`。
   - 升级融合版 `PrimaryNavigation`（悬浮胶囊品牌材质 + 微光指示条 + 手柄在线绿点）及启动默认页恢复。
   - 升级 `XboxLoginView`（右上角快捷语言/主题切换 + 品牌排版 + 诊断导出）。
2. **M2 — 主机页与已安装游戏页对齐**
   - 落地 `recentHome` 持久化、PC 品牌极光 Hero 卡、更新时间、双事实卡（能力告警 + 逐盘存储进度条）、多主机卡片与安装游戏页升级。
3. **M3 — 云游戏首页、浏览筛选与详情页对齐**
   - 落地 `AppBrandGameCard`、`recentCloud` 快捷继续游玩、首页状态副文与快捷栏目条、浏览页热门/离库排序与键鼠输入筛选及清除、详情页沉浸式 Hero + 完整输入标签 + 可折叠语言表。
4. **M4 — 我的、好友、成就、统计与个人游戏详情对齐**
   - 升级「我的」首页身份卡材质，补齐好友在线统计摘要、成就进度条、统计排行列表与全成就区、个人游戏详情玻璃 Hero 与云游戏直达入口，统一相册质感。
5. **M5 — 设置页与控制器页对齐**
   - 落地设置跨组搜索、生效时机微标签、高级项默认折叠、启动默认页设置，统一设置与控制器页面玻璃材质。
6. **M6 — 串流覆盖层品牌化对齐**
   - 统一串流快捷入口、双栏控制栏、画面调节、诊断与布局选择浮层材质与状态色。
## Validation

- [x] `UIDesignContractTests` 全量通过（11/11）：新色板 Dark/Light 全组合（`onBrand/brand`、`brandAccent/canvas`、`brandAccent/filterTrack`、`textPrimary/canvas`、`textSecondary/canvas`、`textPrimary/filterSelection` 及 4 语义色）全部满足 WCAG 2.1 AA（≥ 4.5:1）；`Localizable.xcstrings` 100% 中英双语零缺失（1260 条）；单加载治理零回退。
- [x] 新增单元测试通过：云游戏热门/离库排序与输入方式筛选、最近主机/云游戏与启动默认页持久化、设置跨组搜索过滤、语言表优先排序与折叠逻辑。
- [x] 全局静态审计：零残余旧墨绿/军绿硬编码（`#202E27`、`#415D4E`、`#344A3F`、`#95E8B1` 等 0 命中），保留全部既有 `accessibilityIdentifier`。
- [x] iOS Simulator Debug 构建、核心渲染/合同测试（14/14）及信息页全尺寸渲染通过；iPhoneOS Release 编译通过；`iosapp/scripts/check-streaming-session-boundary.sh` 与 `git diff --check` 通过。
- [x] 归档最终报告 [Report](../reports/2026-12-03-ios-pc-brand-feature-alignment.md)，本轮临时产物全部清理归零。

## Risks

- **旧视图中 `brand.opacity(...)` 泛绿残留与暗底对比度风险**：已全仓审计清零，仅余 8 处实底 CTA 使用 `brand` 配 `onBrand`。
- **沉浸式封面卡在极端封面图/大字号下的可读性**：已通过深黑三段渐隐叠层与 2 行截断保障可读性，建议实机在不同封面图下复核观感。
- **悬浮胶囊底栏与底部滚动避让**：沿用 `88pt` 避让与 `24pt` 安全区留白，已在手机/iPad 渲染测试通过。

## Progress

- [x] M1: 品牌设计令牌、画布材质、登录页与融合悬浮导航壳层
- [x] M2: 主机页与已安装游戏页对齐
- [x] M3: 云游戏首页、浏览筛选与详情页对齐
- [x] M4: 我的、好友、成就、统计与个人游戏详情对齐
- [x] M5: 设置页与控制器页对齐
- [x] M6: 串流覆盖层品牌化对齐
- [x] M7: 双语词条、设计规范文档与自动化门禁

## Execution Notes

- Date: 2026-12-03 | Status: completed
- Update: 完成 M1–M7 全部工程实施、双语词条补全（+58 条）、`xbx-ios-design` 规范更新与自动化验收；Simulator/iPhoneOS Release 0 错误编译，核心 14/14 用例与会话边界检查通过，产出最终 Report 并清空临时产物。
- Decision: 按用户确认的方案 A（品牌融合悬浮胶囊底栏 + 我的首页结构）完整落地，工程状态转入实机待验。
- Risk/Blocker: 无工程阻塞；真机深浅色视觉与串流浮层手感待用户实机验收。
