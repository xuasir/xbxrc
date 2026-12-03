# XBX Design System — Tokens

Verified token values extracted from `src/styles/tokens.css`, `src/styles/_theme-foundation.scss`, `src/styles/_theme-semantic.scss`, and `src/styles/token-alias.scss`. Guarded by `src/styles/ui-design-contract.test.ts`.

---

## 1. BRAND

```css
/* Unified Xbox brand green across tokens.css + _theme-foundation.scss + token-alias.scss */
--brand-primary:        #007738   /* Primary CTA buttons, toggles, active accents */
--brand-primary-strong: #008746   /* Hover / focused brand CTA */
--brand-accent:         #2bc24a   /* Bright success accent */
--brand-on-primary:     #ffffff   /* Text on brand surfaces */
```

---

## 2. NEUTRAL SCALE (`tokens.css`)

```css
--neutral-0:    #000000
--neutral-50:   #050505
--neutral-100:  #0a0a0b
--neutral-150:  #0e0e10
--neutral-200:  #121215
--neutral-250:  #18181b
--neutral-300:  #1f1f23
--neutral-350:  #27272c
--neutral-400:  #2f2f35
--neutral-500:  #3c3c43
--neutral-600:  #55555e
--neutral-700:  #7c7c88
--neutral-800:  #a9a9b2
--neutral-900:  #d6d6db
--neutral-1000: #ffffff
```

---

## 3. SEMANTIC COLOR & MATERIAL TOKENS

Theme switching is driven exclusively by `_theme-semantic.scss` + `token-alias.scss` (`tokens.css` contains no `:root[data-theme='light']` overrides).

### Text
```css
/* Mapped via token-alias.scss to --ui-page-text / --ui-page-text-soft / --ui-icon-text */
--color-text-primary:   var(--ui-page-text)       /* #ffffff dark | #202329 light */
--color-text-secondary: var(--ui-page-text-soft)  /* #b9bec6 dark | #525963 light */
--color-text-tertiary:  var(--ui-icon-text)       /* #d7dbe0 dark | #3b414b light */
--color-text-disabled:  color-mix(in srgb, var(--ui-page-text-soft) 58%, transparent)
--color-text-on-media:  #ffffff                   /* Always white over imagery */
```

### Surfaces & Play Xbox Glass Materials
```css
--ui-page-bg:               #07090b dark | #f8f9fb light
--ui-surface-panel:         rgba(#17191b, 0.82) dark | rgba(#ffffff, 0.92) light
--ui-surface-panel-strong:  rgba(#17191b, 0.88) dark | rgba(#ffffff, 0.98) light
--ui-surface-overlay:       #17191b dark | #ffffff light

/* Preferred translucent glass materials */
--ui-material-glass:        linear-gradient(...)  /* Cards, hero panels, quick controls */
--ui-material-overlay:      radial-gradient(...) + linear-gradient(...) /* Menus & modals */
--ui-material-selected:     rgba(255, 255, 255, .09) dark | rgba(22, 44, 70, .09) light
--ui-material-hover:        rgba(255, 255, 255, .05) dark | rgba(22, 44, 70, .05) light
--ui-choice-selected-bg:    rgba(255, 255, 255, .24) dark | rgba(22, 44, 70, .18) light
--ui-choice-selected-border: rgba(255, 255, 255, .24) dark | rgba(22, 44, 70, .20) light
--ui-material-edge:         rgba(255, 255, 255, .05) dark | rgba(255, 255, 255, .90) light
```

### Borders & Scrollbars
```css
--ui-border-subtle:         rgba(#9b9ea4, .17) dark | rgba(#3a537e, .18) light
--ui-border-hover:          rgba(155, 158, 164, .40) dark | rgba(96, 123, 156, .40) light
--color-border-subtle:      var(--ui-border-subtle)
--color-border:             var(--ui-border-hover)
--color-border-strong:      var(--ui-border-focus)

/* Thin desktop scrollbars (base.css) */
--ui-scrollbar-thumb:       rgba(255, 255, 255, 0.22) dark | rgba(0, 0, 0, 0.16) light
--ui-scrollbar-thumb-hover: rgba(255, 255, 255, 0.34) dark | rgba(0, 0, 0, 0.24) light
```

### Status, Media Overlays & Gamepad Accents
```css
--ui-status-positive:       #73d9b2
--color-success:            var(--ui-status-positive)
--color-warning:            #fdb900
--color-danger:             #ff5252
--color-info:               #52aaff

/* Media cover / GameCard / CloudGameDetail tokens */
--ui-media-action-bg:            color-mix(in srgb, var(--neutral-150) 88%, transparent)
--ui-media-action-hover-bg:      color-mix(in srgb, var(--brand-primary) 55%, var(--neutral-150))
--ui-media-action-border:        rgba(255, 255, 255, 0.2)
--ui-media-action-active-bg:     color-mix(in srgb, var(--brand-primary) 92%, var(--neutral-150))
--ui-media-action-active-border: color-mix(in srgb, var(--ui-status-positive) 45%, transparent)
--ui-media-meta-text:            color-mix(in srgb, var(--ui-status-positive) 55%, #ffffff)
--ui-media-badge-bg:             color-mix(in srgb, var(--neutral-0) 76%, transparent)
--ui-media-hero-bg:              #111f24
--ui-media-hero-shade:           linear-gradient(...)
--ui-media-status-idle:          color-mix(in srgb, var(--color-warning) 55%, #d6d6db)
--ui-media-status-ready:         var(--ui-status-positive)

/* Gamepad ABXY face button semantic colors */
--ui-gamepad-south: #63bc52
--ui-gamepad-east:  #dc646a
--ui-gamepad-west:  #559de0
--ui-gamepad-north: #b49b3e
```

### Focus & Overlays
```css
--ui-focus-ring-start:    color-mix(in srgb, var(--ui-brand-border) 40%, #b3cbbb) /* dark */
--ui-focus-ring-end:      color-mix(in srgb, var(--ui-brand-edge-end) 35%, #a8c6c5) /* dark */
--ui-focus-halo:          color-mix(in srgb, var(--ui-brand-border) 12%, transparent)
--ui-focus-text:          #ffffff dark | #07090b light
--focus-ring-width:       2px
--focus-ring-radius:      var(--ui-radius-md)
--shadow-xbox-focus:      0 0 0 2px var(--ui-page-bg), 0 0 0 4px var(--ui-focus-ring-start), 0 0 12px var(--ui-focus-halo)

/* Guaranteed in both dark :root and light :root[data-theme='light'] */
--ui-scrim-bg:            rgba(0, 0, 0, 0.55) dark | rgba(0, 0, 0, 0.35) light
--ui-shadow-overlay:      0 19px 44px rgba(0, 0, 0, 0.42) dark | 0 12px 32px rgba(0, 0, 0, 0.12) light
--ui-shadow-low:          0 4px 12px rgba(0, 0, 0, .19) dark | rgba(22, 44, 70, .08) light
--ui-shadow-medium:       0 8px 20px rgba(0, 0, 0, .3), 0 16px 36px rgba(0, 0, 0, .19)
--ui-shadow-material:     0 12px 32px -12px rgba(0, 0, 0, .32)
```

---

## 4. TYPOGRAPHY (`_theme-foundation.scss` & `tokens.css`)

```css
--ui-font-family: 'Segoe Sans Variable Text', 'Segoe UI Variable Text', 'Segoe UI', system-ui, 'PingFang SC', 'Microsoft YaHei', sans-serif

/* Semantic body/title tokens (monotonic, no inversion) */
--ui-text-body-sm:   14px
--ui-text-body-md:   16px
--ui-text-body-lg:   18px
--ui-text-body-xl:   20px
--ui-text-title-md:  20px
--ui-text-title-lg:  28px

/* Base font-size & weight primitives (tokens.css) */
--font-size-12..40:  12px, 14px, 16px, 18px, 20px, 24px, 28px, 32px, 40px
--font-weight-regular:  400
--font-weight-medium:   500
--font-weight-semibold: 600
--font-weight-bold:     700
--font-weight-black:    900

/* Line heights */
--ui-line-height-tight:   1.25
--ui-line-height-default: 1.4
--ui-line-height-relaxed: 1.5

/* Readable desktop floors across all densities */
--ui-loading-font-size:         12px (standard / compact / narrow)
--ui-tabs-font-size:            14px → 12px (compact / narrow)
--ui-stream-eyebrow-size:       12px → 11px (narrow)
--ui-user-menu-secondary-size:  12px → 11px (compact / narrow)
--ui-settings-effect-size:      12px (standard / compact)
```

---

## 5. SPACING & RADIUS & BUTTONS

```css
/* Strictly monotonic spacing ramp */
--ui-space-2xs: 2px
--ui-space-xs:  4px   /* --ui-space-1 */
--ui-space-sm:  8px   /* --ui-space-2 */
--ui-space-md:  12px  /* --ui-space-3 */
--ui-space-lg:  16px  /* --ui-space-4 */
--ui-space-xl:  20px  /* --ui-space-5 */
--ui-space-2xl: 24px  /* --ui-space-6 */
--ui-space-3xl: 28px  /* --ui-space-7 */
--ui-space-4xl: 32px  /* --ui-space-8 */
--ui-space-5xl: 40px  /* --ui-space-9 */

/* Shared radius scale: 4 / 6 / 8 / 10px */
--ui-radius-sm:    4px
--ui-radius-md:    6px
--ui-radius-lg:    8px
--ui-radius-panel: 10px
--ui-radius-pill:  999px

/* Button sizing (lg >= md guaranteed) */
--btn-radius:     var(--ui-radius-md)
--btn-height-md:  44px
--btn-height-lg:  48px
--btn-primary-bg: var(--ui-login-button-bg)
```

---

## 6. MOTION & Z-INDEX

```css
/* Motion tokens (_theme-foundation.scss / _theme-semantic.scss) */
--ui-motion-fast:                  140ms ease
--ui-motion-ease-settle:           cubic-bezier(0.2, 0.75, 0.25, 1)
--ui-motion-ease-travel:           cubic-bezier(0.25, 0.6, 0.3, 1)
--ui-motion-duration-page:         280ms
--ui-motion-duration-panel:        220ms
--ui-motion-duration-overlay-in:   180ms
--ui-motion-duration-overlay-out:  120ms
--ui-motion-duration-focus-flight: 220ms
--ui-ambient-period:               36s

/* Z-Index layers */
--z-base:                0
--z-nav:                 10
--z-stream-metrics:      14
--z-sticky:              20
--z-stream-busy-overlay: 30
--z-stream-chrome:       40
--z-stream-diagnostics:  45
--z-overlay:             100   /* UserProfileMenu, StreamActionSheet */
--z-drawer:              120
--z-modal:               140   /* SettingModalShell, SettingConfirmSheet */
--z-toast:               200
```

---

## 7. SHELL & COMPONENT DIMENSIONS

```css
/* Shell grid */
--ui-shell-header-height: 52px
--ui-shell-dock-width:    72px
--ui-shell-gap:           24px (→ 16px <=1100px)
--ui-shell-edge-inset:    24px (→ 16px <=1100px)
--ui-shell-hint-area:     48px
--ui-focus-safe-inset:    8px

/* Settings / split-pane layout */
--ui-settings-layout-columns: 224px minmax(0, 1fr) (→ 200px compact → 180px narrow → 1fr <=600px)
--ui-settings-row-min-height: 52px
--ui-settings-control-height: 44px

/* Cards */
--ui-game-card-size:          176px (standard) → 152px (compact) → 140px (narrow)
--ui-game-card-radius:        var(--ui-radius-md)
--ui-console-card-radius:     var(--ui-radius-lg)
```
