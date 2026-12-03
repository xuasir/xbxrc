# XBXRC iOS Design System — Components

Canonical reusable SwiftUI & UIKit building blocks in `iosapp/XBXRC/`. Always prefer these over ad-hoc native controls.

---

## 1. REQUEST STATE & SINGLE-LOADING GOVERNANCE

### `AppGroupedRequestState` (`Shared/Components/AppSectionRequestState.swift`)
Use whenever a page or section fetches **2 or more** concurrent data sources.
- Accepts `[AppRequestSourceItem]` (`id`, `title`, `status`, `identifier`, `silentLoading`, `showsAuthenticationFailure`, `action`).
- **Cold full-load rule:** When a screen/section has no snapshot yet, render a matching skeleton (`SkeletonPulse.swift`) in the exact target slot and pass `silentLoading: true` so no extra text spinner stacks above the skeleton.
- **Incremental refresh rule (zero layout shift):** When `status.hasSnapshot == true`, both `AppGroupedRequestState` and `AppSectionRequestState` emit **zero** inline loading rows. Pull-to-refresh is owned by native `.refreshable`, manual refresh by toolbar `AppRefreshButton`, pagination by bottom `AppLoadMoreButton`, and background refresh stays silent.
- **Failure rule:** Renders each failed source independently with its own `section-error-<id>` / `section-retry-<id>` whole-row tappable recovery control (≥ `44pt` tall) so partial failures never block healthy content.
- **Success rule:** Collapses to zero height (`EmptyView`).

### Reusable Geometry-Matched Skeletons (`Shared/Components/SkeletonPulse.swift`)
- `AppMediaGridSkeleton`: 1:1 cover grid (`CloudLibraryBrowserView`, `HostInstalledGamesView`, `GameHistoryView`, `FriendDetailView`)
- `AppAlbumGridSkeleton`: 240×160 media grid (`XboxAlbumView`)
- `AppListRowsSkeleton`: Card row list (`FriendsView`, `AchievementComparisonView`, `SavedTouchLayoutsView`, `OfficialTouchLayoutsView`)
- `AppMetricGridSkeleton`: Metric summary grid (`GameHistoryView`, `PersonalGameDetailView.statistics`)
- `AppTextBlockSkeleton`: Description / personal record paragraph block (`GameDetailView`, `PersonalGameDetailView.overview`)
### `AppRefreshButton` (`Shared/Components/AppInformationPage.swift`)
Standard `44×44pt` toolbar refresh button. Automatically coordinates with `appIsPullRefreshing` to prevent duplicate spinners and double-triggers. Never hand-roll toolbar refresh buttons.

---

## 2. TOOLBARS, NAVIGATION & MODALS

### `.appPageToolbar(...)` (`Shared/Components/AdaptiveSectionNavigation.swift`)
Unified transparent navigation header sharing full-window `AppPageBackdrop`:
- `showsBrand: true` — Root tabs (`28pt` Xbox mark in `40pt` slot + `12pt` gap + page title).
- `showsBack: true, presentation: .navigation` — Pushed subpages (back chevron + native `UINavigationController` interactive pop gesture).
- `showsBack: true, presentation: .modal` — Sheets/modals (`xmark` close icon with `"关闭"` accessibility label; skips pop gesture installer).
- Dynamic title width adapts to `pageWidth` instead of capping aggressively at `160pt` when trailing space is available.

### `AdaptiveSectionNavigation` (`Shared/Components/AdaptiveSectionNavigation.swift`)
Unified narrow-stack / wide-sidebar (`>= 900pt`) container used by Settings, Controller, and Profile/My. Keeps one `NavigationStack` and preserves selection across resize.

---

## 3. SETTINGS & FORM CONTROLS

Inside `AppSettingsForm`:
- **`AppSettingsPicker`**: Menu picker with inline options, `44pt` hit area, current value + downward chevron, haptic/audio feedback.
- **`AppSettingsToggle`**: Full-row `44pt` tappable switch (`0.82` scaled native switch with `accessibilityRepresentation`).
- **`AppSettingsNavigationLink`**: Pushed subpage link with **trailing chevron** (`AppIconView(.chevron, size: 14)`) distinguishing navigation from in-place actions.
- **`AppSettingsExternalLink`**: External Safari link with **trailing `arrow.up.right`** indicator.
- **`AppSettingsActionButton`**: In-place action row. When `role == .destructive`, automatically styles foreground in `AppThemePalette.danger`.
- **`AppSettingsFact` / `AppFactGroup` / `AppMetricGrid`**: Read-only facts and tabular-digit metrics (`132pt` adaptive grid, collapsing to 1 column under Accessibility Dynamic Type).
- **`.appSettingsHint(_:identifier:)`**: Attaches `AppInlineHint` (`4pt` below the row, `12pt` horizontal alignment).

---

## 4. SEARCH, FILTERS & MEDIA

- **`AppContentSearch`**: Full-width capsule search bar (`44pt` hit target, clear button). Supports `initiallyExpanded: Bool` (set `true` on dedicated Search pages) and pairs with `.scrollDismissesKeyboard(.interactively)` on all searchable scroll views.
- **`AppSegmentedFilter` / `AppInformationPicker` / `AppContentCapsuleButtonStyle`**: Share `AppContentControlMetrics` (`appFilterTrackSurface`, `44pt` hit target, `2pt` inner selection pill inset, `ViewThatFits` horizontal scroll fallback).
- **`SharedRemoteImage` / `CloudGameRemoteImage` (`Shared/Components/CircularCardCarousel.swift`)**: Backed by `RemoteImageLoader` (`NSCache` + `URLCache` + in-flight coalescing + runtime trace). `CloudGameRemoteImage` uses a clean static brand gradient + subtle controller glyph placeholder (no per-card `ProgressView` spinner).

---

## 5. STREAMING & TOUCH OVERLAYS

- **`StreamingControlsOverlay`**: Left operation rail (`stream-operations-rail`) and right diagnostic rail (`stream-diagnostics-rail`) using `appSurface(radius: 14, prominent: true, forceDark: true)`.
  - Adapts rail height to available safe-area height (never hard-clips operation rail to `height * 0.5` hiding exit buttons).
  - Separates routine controls from destructive exit/power-off actions with a hairline divider and `AppThemePalette.danger` tint; pins exit section reachable at the bottom.
  - Shows subtle scroll indicator if overflow occurs and displays a one-time dismissible gesture discovery hint on first play.
- **`TouchLayoutWorkspace`**: Fullscreen dark touch editor/preview shell. Respects keyboard safe area when settings panel is open; separates **Back/Close** (exit with discard confirmation if dirty) from **Save** (explicit persist).
