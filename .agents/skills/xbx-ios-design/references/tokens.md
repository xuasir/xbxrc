# XBXRC iOS Design System — Tokens

Verified token truth extracted from `iosapp/XBXRC/App/AppRootView.swift`, `iosapp/XBXRC/Shared/Components/AdaptiveSectionNavigation.swift`, and `iosapp/XBXRC/Shared/Components/AppInformationPage.swift`. Aligned with PC Play Xbox (`src/styles/_theme-foundation.scss` / `_theme-semantic.scss`) and guarded by `iosapp/XBXRCTests/UIDesignContractTests.swift`.

---

## 1. COLOR PALETTE (`AppThemePalette`)

| Token | Dark Hex | Light Hex | Role |
| :--- | :---: | :---: | :--- |
| `brand` | `#007738` | `#007738` | **Primary CTA fill only** (Play / Start Remote Play / Login / active stream action); pressed `#008746` |
| `onBrand` | `#FFFFFF` | `#FFFFFF` | Text & icons rendered on `brand` surfaces (**mandatory**, 5.68:1 AA) |
| `brandAccent` | `#2BC24A` | `#006E38` | **Text, icon, tab underline, progress bar, checkmark & active emphasis** (aligned with PC `--brand-accent`) |
| `canvas` | `#07090B` | `#F8F9FB` | Global app canvas base & `LaunchBackground` (aligned with PC `$color-slate-950` / `$color-slate-50`) |
| `textPrimary` | `#FFFFFF` | `#202329` | Primary headings, body copy, active values |
| `textSecondary` | `#B9BEC6` | `#525963` | Descriptions, metadata, timestamps, hints (aligned with PC `$ui-page-text-soft-*`) |
| `icon` | `#D7DBE0` | `#525963` | Inactive navigation icons and leading row icons (aligned with PC `--ui-icon-text`) |
| `panel` | `#17191B` | `#FFFFFF` | Solid fallback panel (`reduceTransparency`) & elevated surface (aligned with PC `$color-slate-820`) |
| `filterTrack` | `#16191D` | `#E8ECF0` | Neutral segmented filter / picker / chip / badge track |
| `filterSelection` | `#2B3038` | `#FFFFFF` | Neutral active capsule inside `filterTrack` |
| `border` | `#9B9EA4 17%` | `#0F172A 8%` | Subtle hairline dividers, card/capsule borders (aligned with PC `--ui-border-subtle`) |
| `surfaceEdge` | `white 6%` | `white 80%` | Top `1pt` glass specular rim (aligned with PC `--ui-material-edge`) |
| `ambient` / `ambientAccent` / `ambientEdge` | `#566A57` / `#008746` / `#007DB5` | `#566A57` / `#008746` / `#007DB5` | Top-centered forest green + dual-pole Xbox green/cyan ambient glow |

### Semantic Status Tokens (WCAG AA Verified)

| Token | Dark Hex | Light Hex | Contrast vs Canvas (D / L) | Role |
| :--- | :---: | :---: | :---: | :--- |
| `success` | `#73D9B2` | `#006E38` | `11.9:1` / `6.07:1` | Console online/ready, controller connected dot, positive status |
| `warning` | `#FDB900` | `#9A5B00` | `11.5:1` / `5.15:1` | Standby, wireless/out-of-home warning, power command caution |
| `danger` | `#FF6B6B` | `#C62828` | `6.27:1` / `5.34:1` | Destructive actions, login/network/fatal errors |
| `info` | `#52AAFF` | `#005A9E` | `7.90:1` / `6.75:1` | Informational notices, neutral guidance |

### Verified Brand Contrast Matrix
- `onBrand` on `brand`: **5.68:1** (Dark & Light)
- `brandAccent` on `canvas`: **8.63:1** (Dark) / **6.07:1** (Light)
- `brandAccent` on `filterTrack`: **7.36:1** (Dark) / **5.20:1** (Light)

---

## 2. SURFACES (`appSurface`, `appBrandHeroSurface` & `AppSelectionBackdrop`)

- **Standard Play Xbox Glass (`appSurface(radius:)`):**
  - Dark: Diagonal obsidian glass `#17191B 68%` → `#090B0E 48%`, top-to-bottom specular cold-grey border (`white 9%` → `#9B9EA4 17%`), shadow `black 22% (r:8, y:3)`. Under `reduceTransparency`, solid `#17191B`.
  - Light: Pure white glass `white 96%` → `white 92%`, `1pt` `#0F172A 8%` stroke, shadow `black 5% (r:8, y:3)`.
- **Brand Aurora Hero Surface (`appBrandHeroSurface(radius: 10)`):**
  - Standard glass layered with PC `--ui-console-hero-bg` dual-pole aurora: top-left `#6FDC94 10%` (Light `6%`) + bottom-right `#006EA5 10%` (Light `5%`). Used on Host Hero, Installed Host Overview, and Personal Identity Hero.
- **Prominent Floating Overlay (`appSurface(radius: 10, prominent: true, forceDark: true)`):**
  - Dark `.regularMaterial` + `#17191B 92%` → `#0C0E11 88%` obsidian glass for streaming rails, picture sheet, diagnostics panel, and game detail floating play bar.
- **Brand-Fused Floating Capsule Navigation (`AppNavigationShell`):**
  - Preserves iOS floating capsule ergonomics (`24pt` inset, `560pt` max width, `88pt` scroll clearance) with Play Xbox obsidian/white frosted glass (`#0C0E12 76%` dark / `white 82%` light), top specular gradient border, neutral `AppSelectionBackdrop`, centered `16×2.5pt` `brandAccent` bottom indicator bar, and `6pt` `success` controller-connected dot.
- **Immersive Brand Game Card (`AppBrandGameCard`):**
  - Full-bleed artwork (`8pt` radius + `1pt` border) with PC `GameCard.vue` bottom dark gradient scrim (`42% -> 74% -> 94%`), top-left badge, top-right Xbox-green favorite star, and optional `3pt` `brandAccent` achievement progress bar along the bottom edge.
- **Media Backdrop (`AppArtworkBackdrop`):**
  - `380pt` height, vertical gradient falling smoothly into `canvas` (`#07090B` / `#F8F9FB`) with Dark `34% -> 62% -> 100%`, Light `48% -> 72% -> 100%`.

---

## 3. TYPOGRAPHY & SPACING

- `AppTextStyle` (`24 / 18 / 18 / 14 / 13 / 12pt`, compact `< 360pt`: `22 / 17 / 16 / 13 / 12 / 11pt`) with `@ScaledMetric` Dynamic Type and `.monospacedDigit()` on all numeric counters.
- `AppEyebrow` uppercase tracked (`0.8pt`) micro-headers introduce Play Xbox hero and detail sections.
- Crisp radii: `6pt` rows/inputs/badges, `8pt` cards/covers, `10pt` heroes/overlays; capsules reserved strictly for iOS-fused floating primary navigation, segmented filters, and count pills.
