# XBXRC iOS Design System — Layout, Loading & UX Rules

Cross-platform parity guidelines combining PC `xbx-design` / `2026-12-03-pc-ui-content-layout-usability` with iOS/iPadOS ergonomics and real capability boundaries.

---

## 1. MULTI-LOADING GOVERNANCE (SINGLE LOADING OWNER)

| Scenario | Required Pattern | Forbidden Pattern |
| :--- | :--- | :--- |
| Full cold load (root or subpage, no snapshot yet) | Geometry-matched skeleton in exact target slot (`HostListLoadingView`, `GameLibraryLoadingView`, `ProfileIdentitySkeleton`, `AppMediaGridSkeleton`, `AppAlbumGridSkeleton`, `AppListRowsSkeleton`, `AppMetricGridSkeleton`, `AppTextBlockSkeleton`) with `silentLoading: true` on request state | Bare `"正在载入…"` text line that collapses then expands content, or mismatched skeleton causing CLS |
| Incremental refresh (existing snapshot via pull / toolbar / background) | Zero inline rows inserted into content flow (`hasSnapshot == true` suppresses inline loading); native pull indicator or `44×44` `AppRefreshButton` owns feedback in-place | Inserting `"正在更新…"` row above content and pushing the page down/up |
| Incremental pagination (load more) | Bottom `AppLoadMoreButton` switches in-place to loading state without shifting existing rows | Top-of-page spinner or replacing loaded list with skeleton |
| Multi-source concurrent failure | `AppGroupedRequestState` surfaces each failed source with independent whole-row retry while keeping healthy content visible | Swallowing partial failures or stacking 2+ spinners |
| Media grids & shelves | `SharedRemoteImage` / `CloudGameRemoteImage` static placeholder + smooth fade-in | Spinning `ProgressView()` inside every tile |

---

## 2. PER-SCREEN INFORMATION HIERARCHY & CAPABILITY CALIBRATION

### Hosts (`HostListView` & `HostInstalledGamesView`)
- **Primary CTA:** `"开始游玩"` is a prominent filled `AppThemePalette.brand` + `AppThemePalette.onBrand` button (visually dominant over secondary Power and Installed Games controls).
- **Real Capability Facts:** Surface `wirelessWarning`, `outOfHomeWarning` (in `AppThemePalette.warning`), and `readinessDescription` whenever `canStartRemotePlay == false`, paired with a `"重新检测状态"` recovery button.
- **Model Matching:** Normalize console type by stripping whitespace and lowercasing before matching `"seriess"`.
- **Dynamic Type:** `HostSwitcherItem` uses `minHeight: 64` (never fixed `height: 64`) so accessibility font sizes never clip.

### Cloud Library & Detail (`GameLibraryView`, `CloudLibraryBrowserView`, `GameDetailView`)
- **Consistent Naming:** Shelf headers and pushed browser titles match verbatim (`最近游玩`, `新入库`, `收藏`, `热门游戏`, `即将离库`, `全部云游戏`).
- **No Empty Ghost Shelves:** Hide shelves that have 0 games and no active error.
- **Search UX:** Opening Search (`CloudLibraryPage.search`) auto-expands and focuses `AppContentSearch`. All searchable lists attach `.scrollDismissesKeyboard(.interactively)`.
- **Detail Reading Order:** Identity Hero → About Game (description + screenshots) → Release Info & Features → My Game Record → Touch Layouts Link → Language & Accessibility.
- **Screenshot Preview:** Modal sheet with `xmark` close (`presentation: .modal`), horizontal swipe paging across all screenshots, page counter, and pinch-to-zoom.
- **Toolbar Menu Semantics:** Use `ellipsis` icon (not `.sliders`) for overflow game actions.

### My / Profile, Friends, Achievements & Album (`ProfileView`, `PersonalGameViews`, `XboxAlbumView`)
- **Wide-Screen Parity (`>= 900pt`):** `ProfileView` adapts cleanly to wide windows alongside Cloud, Controller, and Settings; includes toolbar refresh (`AppRefreshButton`).
- **Destructive Sign-Out Placement:** Keep sign-out out of the top-right primary toolbar slot — place it as a dedicated destructive row at the bottom of My (with confirmation dialog) while keeping `accessibilityIdentifier("my-sign-out")`.
- **Viewport Budget (`PersonalGameDetailView`):** Compact the fixed identity header so scrolling content (achievements/album/stats) retains generous vertical space on portrait iPhones.
- **Album Direct Share & Paging:** Top-right share button invokes download/share directly (no single-item `Menu`). Media detail supports previous/next item navigation across the filtered album list.

### Controllers, Touch Layouts & Settings (`ControllerView`, `SettingsRootView`, `TouchLayout*`)
- **Zero Fake Toggles:** Do not expose controls lacking runtime consumers (e.g., iOS has no software volume slider — `enableAudioControl` stays persisted for backward compatibility only and is hidden from Settings UI).
- **No Duplicate Settings:** Keep Appearance mode in General Settings only; the App Icon subpage shows icon color previews without repeating the Appearance picker.
- **Explicit Save vs Back:** Touch layout preview/editor Back buttons exit (with discard prompt if modified); only the explicit Save button persists changes.
- **Power-Conscious Polling:** Controller test/mapping/shortcut polling throttles when no physical controller is connected (`250ms` idle vs active polling when connected).

---

## 3. CROSS-PLATFORM PARITY CHECKLIST (PC `xbx-design` ↔ iOS `xbx-ios-design`)

| Dimension | PC (`xbx-design`) | iOS (`xbx-ios-design`) |
| :--- | :--- | :--- |
| Canvas & Glass | `#07090B` / `#F8F9FB`, `#17191B` obsidian glass | Identical `#07090B` / `#F8F9FB`, `#17191B` obsidian glass + `LaunchBackground` sync |
| Brand Primary / Accent | `#007738` + `#FFFFFF` / `#2BC24A` | Identical `brand` `#007738` + `onBrand` `#FFFFFF` / `brandAccent` Dark `#2BC24A` · Light `#006E38` |
| Positive / Warning / Danger | `#73d9b2` / `#fdb900` / `#ff5252` | Dark `#73D9B2` / `#FDB900` / `#FF6B6B`; Light `#006E38` / `#9A5B00` / `#C62828` |
| Radii & Fusion | `4 / 6 / 8 / 10px` | `6pt` rows / `8pt` cards / `10pt` heroes & overlays; iOS-fused floating capsule tab bar |
| Host Hero & Facts | Dual-pole aurora hero, recent memory, capability pills, storage bars | Identical aurora hero, `recentHomeHostID`, dual facts cards, storage bars |
| Cloud Catalog & Detail | Resume recent, popular/leaving sort, M&K filter, collapsible language table | Identical resume recent, `CloudCatalogFilterEngine`, `AppBrandGameCard`, 4-row collapsible language table |
| My / Profile & Settings | Friends online summary, stats ranking + completed list, cloud link, settings search/effect/collapse/startup page | Identical feature parity on iOS Plan A Profile shell & `SettingsSearchCatalog` |
| Stream Menu Safety | Obsidian overlay, active state, divider before danger group | Obsidian overlay, `#007738` active highlight, fixed bottom danger group with divider |
| i18n Contract | 100% `zh.json` / `en.json` parity test | 100% `Localizable.xcstrings` `zh`/`en` parity test (`UIDesignContractTests`) |
