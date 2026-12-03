---
name: xbx-design
description: This skill should be used when the user explicitly says "xbx style", "xbx design", "/xbx-design", or directly asks to use/apply the XBX design system. NEVER trigger automatically for generic UI or design tasks.
version: 3.0.0
allowed-tools: [ReadFile, ApplyPatch, Glob, rg]
---

# XBX UI Design System

A dual-mode (gamepad + desktop pointer/keyboard) UI system for the Xbox Remote Client (`xbxrc`). Every rule and token below reflects the live codebase truth — when in doubt, inspect the actual stylesheet or component first.

**Stack:** Tauri 2 + Vue 3 + TypeScript + SCSS + CSS custom properties. No Tailwind. No utility classes.

**Source of truth:**
- Tokens & Theme: `src/styles/tokens.css`, `src/styles/_theme-foundation.scss`, `src/styles/_theme-semantic.scss`, `src/styles/token-alias.scss`, `src/styles/base.css`
- Contract gate: `src/styles/ui-design-contract.test.ts`
- Desktop window baseline: `src-tauri/tauri.conf.json` (`1280×800` default, `960×640` minimum, `titleBarStyle: "Visible"`)
- Components & Pages: `src/components/`, `src/pages/`

---

## 1. CORE PRINCIPLES

**Dual-mode first (Gamepad + Desktop Pointer/Keyboard).** Every interactive element must be a `Focusable` node wired into a `FocusScope` (verified by `pnpm test:navigation-coverage`). Pointer hover (`:hover`), thin desktop scrollbars, and adaptive footer hints (`ShellActionHints`) are first-class alongside gamepad navigation.

**Single Token Truth.** Always consume semantic CSS custom properties (`--ui-*` / `--color-*` / `--brand-*` / `--space-*` / `--z-*`) — avoid raw hex/rgba and ad-hoc pixel values in `<style scoped>`. Both dark (`:root`) and light (`:root[data-theme='light']`) themes are driven strictly by `_theme-semantic.scss` + `token-alias.scss` (never re-override semantic tokens under `[data-theme='light']` inside `tokens.css`). When a semantic token is missing, add it to `_theme-semantic.scss`.

**Play Xbox Glass & Ambient Surfaces.** Shell chrome sits transparently over the ambient radial glow (`.app-shell::before` / `::after`). Content surfaces step via `--ui-material-glass`, `--ui-material-selected`, `--ui-material-hover`, and `--ui-material-overlay` rather than heavy opaque blocks or ad-hoc drop shadows.

**Flowing Focus Ring is the Hero Affordance.** Global `FocusFlowLayer` animates the conic-gradient focus ring between focused nodes, with per-element `::before` and `box-shadow: var(--shadow-xbox-focus)` fallback when `data-ui-motion="static"`. Never suppress focus affordances.

**Readability & Semantic Accessibility.** Desktop body/meta copy stays ≥ `12px` (secondary micro-badges ≥ `11px`, never `8–10px`). Every page has exactly one `<h1>` (sidebars such as `SettingSidebar` use `role="heading" aria-level="2"`). Any active modal/overlay must mark underlying shell chrome (`TopNavBar` + `<main>`) as `inert`.

**100% i18n Coverage.** All user-facing strings must live in both `src/i18n/locales/zh.json` and `src/i18n/locales/en.json` with identical key sets (guarded by `ui-design-contract.test.ts`). No hardcoded Chinese/English copy in templates.

---

## 2. FOCUS & HOVER STATES

Every interactive element must support both pointer `:hover` and spatial `[data-focused='true']` (set automatically by `Focusable`):

```css
.my-component:hover:not(:disabled) {
  background: var(--ui-material-hover);
}

.my-component[data-focused='true'] {
  background: var(--ui-material-selected);
  color: var(--ui-focus-text);
  box-shadow: var(--shadow-xbox-focus);
  z-index: 10;
}

.my-component[data-focused='true'] .my-component__label {
  color: var(--ui-focus-text);
}
```

- Leave `var(--ui-focus-safe-inset)` (`8px`) padding / `scroll-padding` around scroll containers so outer focus rings and shadows are never clipped.
- Keep focus visual feedback inside or via the focus ring layer — avoid layout-shifting transforms on navigation hitboxes.

---

## 3. VISUAL HIERARCHY & COLOR

Three layers per screen:

| Layer | Role | Tokens |
|-------|------|--------|
| Primary | Main title, active action | `24–28px` semibold / `--color-text-primary` |
| Secondary | Section headings, descriptions, labels | `14–18px` / `--color-text-secondary` |
| Tertiary | Metadata, timestamps, hints | `12px` / `--color-text-tertiary` |

- **Unified Brand Green:** `--brand-primary` (`#007738`) / `--brand-primary-strong` (`#008746`) = primary CTA buttons, toggles, active emphasis. Never invent alternate greens (`#107c10` / `#287a35` are retired).
- **Status Colors:**
  - `--ui-status-positive` (`#73d9b2`) / `--color-success` — online, ready, connected
  - `--color-warning` (`#fdb900`) — degraded, caution
  - `--color-danger` (`#ff5252`) — error notices, destructive actions (pair with `color-mix(in srgb, var(--color-danger) 12%, transparent)` background + `30%` border for inline error banners)
  - `--color-info` (`#52aaff`) — informational state
- **Media & Gamepad Semantic Tokens:** Use `--ui-media-*` (card action pills, badges, hero shade, status dots) and `--ui-gamepad-south/east/west/north` instead of hardcoded colors.

---

## 4. TYPOGRAPHY & RADIUS & SPACING

- **Font stack:** `--ui-font-family` (`'Segoe Sans Variable Text', 'Segoe UI Variable Text', 'Segoe UI', system-ui, 'PingFang SC', 'Microsoft YaHei', sans-serif`). Use `font-variant-numeric: tabular-nums` for counters, playtime, gamerscore, and telemetry metrics.
- **Type Scale (`_theme-foundation.scss`):**
  - `--ui-text-title-lg`: `28px` (Setting / Controller right-panel `<h1>`)
  - Page `<h1>` baseline: `24px` semibold (`Home`, `XCloud`, `Login` brand) or `20px` semibold (`My` / `Library` sub-panels)
  - `--ui-text-title-md`: `20px` (Sidebar titles, modal headers)
  - `--ui-text-body-xl`: `20px` | `--ui-text-body-lg`: `18px` | `--ui-text-body-md`: `16px` | `--ui-text-body-sm`: `14px`
  - Line heights: `--ui-line-height-tight` (`1.25`), `--ui-line-height-default` (`1.4`), `--ui-line-height-relaxed` (`1.5`).
  - Minimum readable floor: `12px` for body/caption/table/hint text; `11px` max floor only for compact badges or narrow-mode micro labels.
- **Spacing Scale (strictly monotonic):**
  - `--ui-space-2xs` (`2px`), `xs` (`4px`), `sm` (`8px`), `md` (`12px`), `lg` (`16px`), `xl` (`20px`), `2xl` (`24px`), `3xl` (`28px`), `4xl` (`32px`), `5xl` (`40px`).
- **Radius Scale (`4 / 6 / 8 / 10px`):**
  - `--ui-radius-sm` (`4px`), `--ui-radius-md` (`6px`), `--ui-radius-lg` (`8px`), `--ui-radius-panel` (`10px`), `--ui-radius-pill` (`999px`).
  - Do not use ad-hoc `5px / 9px / 11px / 16px` radii on cards or hero containers.
- **Button Heights:** `--btn-height-md` (`44px`), `--btn-height-lg` (`48px`).

---

## 5. MOTION & LIFECYCLE

- **WAAPI Shared Transitions:** Route pages, sub-panels, and overlays use `UiMotionTransition` (`kind="page" | "panel" | "overlay"`). Route direction is computed by `src/app/page-motion.ts` (`DETAIL_DEPTH` covers all detail pages including `cloud-game`).
- **Input-first Settlement:** `installUiMotionInput()` calls `finishUiTransitions()` on new gamepad/keyboard/pointer input so geometric pathfinding always measures settled layout.
- **Automatic Static Degradation:** `useUiMotionLifecycle()` sets `data-ui-motion="static"` during streaming, background blur, active video playback, or `prefers-reduced-motion: reduce`.
- **Component Transitions:** Use `--ui-motion-fast` (`140ms ease`) on explicit properties (`background-color`, `border-color`, `box-shadow`, `opacity`).

---

## 6. DESKTOP LAYOUT, SCROLLBARS & CACHE

- **Window Baseline:** `1280×800` default (`standard` density), `960×640` minimum. Density levels: `comfortable` (`≥1600`), `standard` (`≥1280`), `compact` (`≥960`), `narrow` (`<960`).
- **Shell Grid (`AppShellLayout`):** Left vertical Dock (`72px`) + top drag header (`52px`) + scrollable `<main>` + adaptive bottom `ShellActionHints`. Switches to bottom dock at `max-width: 700px`.
- **Scrollbars (`base.css`):** Thin translucent scrollbars (`6px`, `--ui-scrollbar-thumb` / `--ui-scrollbar-thumb-hover`) are enabled for desktop vertical scroll containers; horizontal rails (`.horizontal-list-rail__viewport`, `.xcloud-page__categories`) and stream windows stay hidden.
- **View Caching (`App.vue` + `router/index.ts`):** `<KeepAlive :max="6">` caches primary routes (`meta.keepAlive !== false`); multi-instance parameterized detail routes (`my-friend`, `my-game`, `console-games`, `console-game`, `setting-stream-shortcuts`, `controller-tool`) explicitly set `meta.keepAlive: false`.

---

## 7. ANTI-PATTERNS

- No raw hex/rgba colors or non-scale border radii (`> 10px` on panels/cards) in `<style scoped>`
- No `:root[data-theme='light']` overrides in `tokens.css` (keep light theme exclusively in `_theme-semantic.scss` + `token-alias.scss`)
- No `< 11px` text in desktop layouts (keep standard captions/hints at `12px`)
- No duplicate `<h1>` on split-pane pages, and no `<p>` masquerading as a page's main `<h1>`
- No modal/overlay without `Teleport to="body"`, `FocusScope`, `z-index >= var(--z-overlay)`, and shell `inert`
- No unbounded `<KeepAlive>` on parameterized detail routes
- No interactive element without `Focusable` + `scope-id` and `:hover` + `[data-focused='true']`
- No hardcoded user-facing Chinese/English text outside `src/i18n/locales/{zh,en}.json`
- No toast popups — use inline status banners or `ShellActionHints` error visibility
- No replacing inline `18px` button icons with oversized `BrandedLoading` spinners that shift button height

---

## 8. WORKFLOW

1. Read the closest existing component first and verify tokens in `_theme-semantic.scss`
2. Design at `standard` (`1280×800`), verify at `compact` (`960×640`) and narrow breakpoints
3. Ensure single `<h1>`, `≥ 12px` readable text, and both dark & light themes
4. Wire every interactive element as `Focusable` with `scope-id`, `:hover`, and `[data-focused='true']`
5. Put all copy in `zh.json` + `en.json`
6. Run `pnpm test:navigation-coverage`, `pnpm vitest run src/styles/ui-design-contract.test.ts`, `pnpm lint:fix`, `pnpm typecheck`

---

## 9. REFERENCE FILES

- **`references/tokens.md`** — Verified token truth extracted from `src/styles/`
- **`references/components.md`** — Live component patterns from `src/components/` and `src/pages/`
- **`references/platform-mapping.md`** — Vue 3 shell layout, WAAPI motion, spatial nav, overlay `inert`, and theme/i18n conventions
