---
name: xbx-ios-design
description: XBXRC iOS / iPadOS SwiftUI design system, layout hierarchy, single-loading governance, and UX contract. Use when creating, refining, or reviewing iOS/iPadOS views, themes, controls, loading/error states, or streaming/touch overlays in iosapp/XBXRC.
version: 1.0.0
allowed-tools: [ReadFile, ApplyPatch, Glob, rg]
---

# XBXRC iOS / iPadOS Design System

A touch-first + external-gamepad-ready native SwiftUI / UIKit design system for the XBXRC iOS & iPadOS client (`iosapp/XBXRC`), aligned with PC `xbx-design` cross-platform principles while honoring Apple HIG, Dynamic Type, safe areas, and real Rust/WebRTC capability boundaries.

**Stack:** SwiftUI + UIKit (native `UINavigationController` pop gesture, CoreAnimation `TouchLayoutSurface`, Metal rendering) + UniFFI Rust domain contracts.

**Source of truth:**
- Tokens & Shell: `iosapp/XBXRC/App/AppRootView.swift` (`AppThemePalette`, `AppThemeBackground`, `AppNavigationShell`)
- Navigation, Surfaces & Settings Controls: `iosapp/XBXRC/Shared/Components/AdaptiveSectionNavigation.swift`
- Information Pages, Filters & Metrics: `iosapp/XBXRC/Shared/Components/AppInformationPage.swift`
- Single-Loading & Failure Recovery: `iosapp/XBXRC/Shared/Components/AppSectionRequestState.swift` (`AppSectionRequestState`, `AppGroupedRequestState`)
- Shared Image Caching: `iosapp/XBXRC/Shared/Components/CircularCardCarousel.swift` (`RemoteImageLoader`, `SharedRemoteImage`, `CloudGameRemoteImage`)
- Automated Contract Gate: `iosapp/XBXRCTests/UIDesignContractTests.swift`

---

## 1. CORE PRINCIPLES

1. **Single Token & WCAG AA Truth.** Always consume `AppThemePalette.*`, `AppLayoutPolicy.*`, `AppContentControlMetrics.*`, and `appFont(_:weight:)`. Keep `AppThemePalette.brand` (`#007738`) strictly for solid primary CTA/active fills paired with `AppThemePalette.onBrand` (`#FFFFFF`, 5.68:1 AA), and use `AppThemePalette.brandAccent` (Dark `#2BC24A` / Light `#006E38`, >= 5.2:1 AA) for text, icons, tab underlines, checkmarks, and progress bars. Never scatter raw `.red` / `.orange` / `.green` or legacy mint/forest hexes (`#202E27`, `#415D4E`, `#344A3F`, `#95E8B1`).
2. **Play Xbox DNA × iOS Native Fusion.** Pair PC obsidian/cool-white glass surfaces (`#07090B` / `#F8F9FB` canvas, `#17191B` glass cards, dual-pole aurora heroes, `AppBrandGameCard` immersive covers, neutral selection surfaces) with native iOS ergonomics (brand-fused floating capsule tab bar with bottom accent bar & controller-connected dot, native swipe-back, pull-to-refresh, context menus, Dynamic Type, and iOS touch layouts).
3. **Single Loading Owner & Zero Layout Shift (CLS).** Full cold loads (no snapshot yet) must render geometry-matched skeletons (`AppMediaGridSkeleton`, `AppAlbumGridSkeleton`, `AppListRowsSkeleton`, `AppMetricGridSkeleton`, `AppTextBlockSkeleton`, `HostListLoadingView`, `GameLibraryLoadingView`, `ProfileIdentitySkeleton`) in the exact content slot. Incremental refreshes (when `hasSnapshot == true`) **never** insert inline `"正在更新…"` rows into scroll flow — they stay in-place via native pull-to-refresh, toolbar `AppRefreshButton` (`44×44` slot), or bottom `AppLoadMoreButton`. Multi-source failures preserve per-source retry via `AppGroupedRequestState`. Small cover cards (`CloudGameRemoteImage`) never render spinning `ProgressView` overlays.
4. **Real Capability & Truthful Affordance.** Never expose dead/unconsumed toggles (such as fake software volume controls on iOS). Always surface real device/network facts (`wirelessWarning`, `outOfHomeWarning`, `readinessDescription`, entitlement/wait time) where users make play decisions, and provide an in-place recovery action when the primary CTA is unavailable.
5. **Clear Action Hierarchy & Control Roles.**
   - Primary CTA (e.g., Play / Start Remote Play / Login) uses filled `AppThemePalette.brand` (`#007738`) background + `AppThemePalette.onBrand` (`#FFFFFF`) foreground; secondary text/icon highlights use `AppThemePalette.brandAccent`.
   - Navigation rows (`AppSettingsNavigationLink`) must show a trailing chevron; external links (`AppSettingsExternalLink`) show an external arrow; destructive actions (`role: .destructive`) render in `AppThemePalette.danger`.
   - Modal sheets (`presentation: .modal`) display a close (`xmark`) button — never a leftward back chevron.
   - Preview/editor "Back" exits without silently mutating persistent state; "Save" explicitly persists.
6. **Continuous Canvas & Native Navigation Geometry.** Status bar, navigation bar, sidebars, and scroll views share `AppThemeBackground` / `AppPageBackdrop`. Preserve the verified 5-tab root header alignment (`28pt` Xbox mark in `40pt` slot + `12pt` gap) and floating capsule geometry (`24pt` inset, `560pt` max width, `88pt` scroll clearance).
7. **Shared Caching, Accessibility & 100% i18n.** All remote images go through `SharedRemoteImage` / `CloudGameRemoteImage` (never bare `AsyncImage`). Minimum hit target is `44×44pt`. Respect Dynamic Type, `accessibilityReduceMotion`, and `accessibilityReduceTransparency`. Every user-facing string must have both `zh` and `en` entries in `Localizable.xcstrings` and format via `appLocalizedString` / `appLocalizedFormat`.
---

## 2. ANTI-PATTERNS (REJECT IN REVIEW)

- ❌ Stacking 2+ `AppSectionRequestState` spinners vertically in the same viewport — aggregate with `AppGroupedRequestState`
- ❌ Inserting inline `"正在更新…"` rows above existing content snapshots during incremental refresh (causes vertical layout shift)
- ❌ Using bare text `"正在载入…"` rows instead of geometry-matched skeletons for full cold list/grid/detail loads
- ❌ Rendering `ProgressView()` inside every grid/shelf cover card — use clean static gradient/icon placeholder
- ❌ Using `.foregroundStyle(.white)` on `AppThemePalette.brand` or `.borderedProminent` without `onBrand`
- ❌ Hardcoding `.red` / `.orange` / `.green` / `.primary` / `.secondary` instead of `AppThemePalette.*`
- ❌ Using bare `AsyncImage` in scrolling grids, lists, avatars, or detail previews
- ❌ Putting a back chevron (`<`) on a `.sheet` / modal toolbar instead of `xmark`
- ❌ Making a "Back" button silently save data without user confirmation
- ❌ Hiding critical streaming exit/power-off controls inside a clipped scroll rail with `.scrollIndicators(.hidden)`
- ❌ Rendering skeleton loaders whose geometry contradicts the real loaded screen
- ❌ Exposing settings toggles that have zero runtime UI/engine consumers
- ❌ Hardcoding Chinese/English interpolated strings outside `Localizable.xcstrings`

---

## 3. WORKFLOW

1. Inspect `references/tokens.md`, `references/components.md`, and `references/layout-loading-ux.md` before writing or modifying views.
2. Verify single-loading ownership when a screen fetches >1 data source.
3. Confirm both Light & Dark contrast (`>= 4.5:1` for text), narrow (`< 360pt`), iPad wide (`>= 900pt`), and Accessibility Dynamic Type layouts.
4. Keep `Localizable.xcstrings` bilingual (`zh` + `en`) with zero missing keys.
5. Run `UIDesignContractTests`, affected XCTest suites, and `iosapp/scripts/check-streaming-session-boundary.sh`.

---

## 4. REFERENCE FILES

- **`references/tokens.md`** — Verified iOS color palette, WCAG AA contrast matrix, typography scale, spacing, radii, and surface recipes.
- **`references/components.md`** — Canonical SwiftUI/UIKit components (`AppGroupedRequestState`, `AppSettings*`, `AppPageToolbar`, `SharedRemoteImage`, `StreamingControlsOverlay`, `TouchLayoutWorkspace`).
- **`references/layout-loading-ux.md`** — Multi-loading governance rules, per-screen information hierarchy, PC/iOS parity boundaries, and streaming/touch UX contracts.
