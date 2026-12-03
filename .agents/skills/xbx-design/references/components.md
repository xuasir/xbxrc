# XBX Design System — Components

Live component patterns extracted from `src/components/` and `src/pages/`. Always read the source file before creating variants.

---

## 1. SHELL & NAVIGATION

### TopNavBar (`src/components/navigation/TopNavBar.vue`)
Two-region chrome rendered via `display: contents` inside the `AppShellLayout` CSS Grid:
- **Top header (`grid-row: 1`, `52px`, `data-tauri-drag-region`)**: Brand button (`XBXRC`), active page context breadcrumb, right-aligned round profile avatar.
- **Left vertical Dock (`grid-column: 1`, `72px`)**: Primary play group (`xhome`, `xcloud`) + personal/device group (`my`, `controller` with `5px` connected dot, `setting`).
- **Narrow (`<= 700px`)**: Dock transforms into a frosted bottom tab bar (`backdrop-filter: blur(24px) saturate(140%)`).
- **Inert support**: Accepts `inert` prop and binds it directly to `<header>` and `<nav>` whenever any overlay/modal is open.

### ShellActionHints (`src/components/layout/ShellActionHints.vue`)
Bottom footer hint bar (`grid-column: 2; grid-row: 3`):
- **Dual-mode awareness**: Tracks recent input modality (`pointer` vs `nav`) and `hasGamepad`. In quiet pointer mode (mouse active, no gamepad, no overlay/lock/error), enters `.shell-hints--quiet` (`min-height: 28px; opacity: 0.55`) to return vertical breathing room; switches back to full `48px` height immediately on gamepad or keyboard arrow/Tab/Escape input.
- **Status & error visibility**: Regular status stays visually hidden (`sr-only` with `role="status"`), while `error` state becomes visible inline in `--color-danger` (`role="alert"`).

### FocusFlowLayer (`src/components/navigation/FocusFlowLayer.vue`)
Teleported fixed layer (`z-index: calc(var(--z-toast) - 1)`) that glides a conic-gradient focus ring across focused nodes (`data-ui-focus-flow="true"` suppresses per-element `::before` while active).

### SettingSidebar (`src/pages/settings/SettingSidebar.vue`)
Shared left category sidebar for `Setting`, `Controller`, `My`, `GameDetail`, and `FriendDetail`:
- Sidebar title uses `<p class="setting-sidebar__title" role="heading" aria-level="2">` (`--ui-text-title-md`, semibold) so the right content pane owns the single page `<h1>`.
- Active tab shows `--ui-choice-selected-bg` + `3px` `--ui-status-positive` left indicator (switches to bottom indicator at `<= 600px`).

---

## 2. CARDS & CATALOG

### GameCard (`src/components/common/GameCard.vue`)
Square artwork tile (`var(--ui-game-card-size)`, `border-radius: var(--ui-game-card-radius)`):
- Bottom gradient title overlay (`--color-text-on-media`) + optional top-left badge (`--ui-media-badge-bg`) + optional top-right quick action circles (`play` / `favorite`, `32px`).
- **Overlay decluttering**: Quick action icons default to `opacity: 0` to keep cover art unobstructed, revealing (`opacity: 1`) on `:hover`, `:focus-within`, `:has([data-focused='true'])`, `.game-card__icon--active`, or `[aria-busy='true']` — keeping DOM hitboxes intact for spatial navigation.
- Uses `--ui-media-*` semantic tokens exclusively.

### ConsoleStatusCard (`src/components/common/ConsoleStatusCard.vue`)
Compact horizontal glass selector tile (`--ui-material-glass`, `--ui-radius-lg`, `min-height: 80px`) used below the Home hero when multiple consoles exist:
- Selected state (`aria-pressed="true"`): `--ui-choice-selected-bg` + `--ui-choice-selected-border`.
- Hover: `--ui-material-hover`. Focus: `box-shadow: var(--shadow-xbox-focus)`.

### HorizontalListRail (`src/components/common/HorizontalListRail.vue`)
Horizontal scroll rail (`overflow-x: auto`, `scroll-snap-type: x mandatory`, scrollbar hidden via `base.css`). Paired with `CloudCatalogWindow` for virtualized rendering in `XCloud.vue`.

---

## 3. SETTINGS & INPUT CONTROLS

### SettingRow / SettingToggleRow (`src/components/settings/SettingRow.vue`, `setting-row.css`)
- Full-width focusable rows (`min-height: 52px`, `border-radius: var(--ui-radius-md)`, `background: var(--ui-settings-item-bg)`).
- Shows label, description, optional effect timing badge (`--ui-settings-effect-size: 12px`), and right-aligned value/chevron or toggle switch.
- Hover: `--ui-material-hover`; Focus: `--ui-material-selected` + `--shadow-xbox-focus`.

### SettingInputControl (`src/components/settings/SettingInputControl.vue`)
- Wraps a `Focusable` native `<input>` with an on-demand `SettingKeyboardSheet` for gamepad text entry.
- In keyboard-emulated gamepad mode (`controlSource === 'keyboard'`), uses `readonly` during spatial navigation so directional keys do not get trapped; `pointerdown` switches to direct editing, and `Escape` / `nav-back` exits editing (protected by `navigation-controls.test.ts`).

---

## 4. OVERLAYS & MODALS

### SettingModalShell (`src/components/settings/SettingModalShell.vue`)
Centered modal shell (`Teleport to="body"`, `z-index: var(--z-modal)`):
- Wraps panel in `UiMotionTransition kind="overlay"` and `FocusScope` (`trap`, `restore-focus`).
- Panel uses `--ui-settings-glass-overlay-bg`, `backdrop-filter: blur(var(--ui-settings-glass-blur))`, `border-radius: var(--ui-radius-panel)` (`10px`), `box-shadow: var(--ui-shadow-material)`.
- Registers with `useShellOverlayHints` so `AppShellLayout` automatically sets `inert` on underlying chrome and updates footer hints.
- Nested modals automatically dim/hide lower `.setting-modal-shell` panels via `:has(~ .setting-modal-shell)`.

### UserProfileMenu (`src/components/navigation/UserProfileMenu.vue`)
Top-right popover (`Teleport to="body"`, `z-index: var(--z-overlay)`, `UiMotionTransition kind="overlay"`):
- Glass panel (`width: min(calc(100vw - 32px), 320px)`, `border-radius: var(--ui-radius-panel)`).
- Logout action uses a `18×18px` inline CSS spinner (`.user-menu__logout-spinner`) matching the `18px` exit icon so loading never shifts button height.

### StreamActionSheet (`src/components/stream/StreamActionSheet.vue`)
Left-docked stream menu (`z-index: var(--z-overlay)`, `width: min(calc(100vw - 48px), 340px)`, `border-radius: var(--ui-radius-panel)`):
- Header, error banner, and hint copy share consistent `16px` horizontal inset.
- Items (`min-height: 52px`, `font-weight: var(--ui-font-weight-semibold)`) implement both `:hover:not(:disabled)` (`--ui-material-hover`) and `[data-focused='true']` (`--color-focus-bg-strong` + `--shadow-xbox-focus`).

---

## 5. LOADING, LOGIN & DETAIL PATTERNS

### Loading Governance (Skeleton vs. Header-Right Spinner)
- **Full-page / cold loading** (no rendered content yet): use structural skeleton placeholders (`.ui-skeleton`, `.ui-skeleton-line`, `.ui-skeleton--circle`, `.ui-skeleton--pill` from `src/styles/base.css`) matching the page's real layout geometry (hero, cards, grouped rows, or grids) instead of blocking full-screen overlays or plain loading text.
- **Incremental / background refresh** (content already visible): spin the unified `RefreshIcon` (`src/components/common/RefreshIcon.vue`) aligned to the **right edge of the section/page title row** (`.library-toolbar > .library-refresh { margin-left: auto; }`, `.home-page__header`, `.xcloud-page__toolbar`, `.cloud-detail__toolbar`).
- **Zero layout shift rule**: never insert a temporary "Loading / Refreshing..." banner above or below rendered content that disappears after completion and shifts page layout.
- **`BrandedLoading` (`src/components/common/BrandedLoading.vue`)**: reserved for full-screen immersive connection states without content geometry (e.g. `Stream.vue` session handshake / waiting for first frame); do **not** squeeze `xs` (`32px`) inside `18px` inline button icon slots.

### Login (`src/pages/Login.vue`)
Plain-layout entry screen featuring centered XBXRC logo + `<h1>` brand title, status/sign-in CTA, and top-right quick toggles for language (`EN` / `中文`) and theme (`Dark` / `Light`) persisted via `rpc.config.set({ patch: ... })`.

### CloudGameDetail (`src/pages/CloudGameDetail.vue`)
Centered `max-width: 1180px` layout with full-bleed media hero (`--ui-radius-panel`, `--ui-media-hero-shade`, `--btn-primary-bg` play CTA), modular `--ui-material-glass` content & info cards (`max-width: 68ch` prose), `≥ 12px` tables/facts, `--color-danger` error banner, `useShellPageHints` reporting, and fixed-height 16:9 screenshot preview modal (`eager` loading) supporting keyboard `ArrowLeft`/`ArrowRight` and gamepad `LB`/`RB`.
