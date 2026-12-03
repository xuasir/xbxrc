# XBX Design System — Platform Mapping

Vue 3 + TypeScript + SCSS conventions, shell grid, WAAPI motion, spatial nav wiring, overlay `inert`, caching, and i18n guardrails.

---

## 1. COMPONENT STRUCTURE TEMPLATE

```vue
<script setup lang="ts">
import { useI18n } from 'vue-i18n'
import { Focusable } from '@/navigation/core/vue'

const props = withDefaults(defineProps<{
  id: string
  scopeId: string
  label: string
  disabled?: boolean
}>(), {
  disabled: false,
})

const emit = defineEmits<{ select: [] }>()
const { t } = useI18n()
</script>

<template>
  <Focusable
    :id="props.id"
    as="button"
    type="button"
    class="my-component"
    :scope-id="props.scopeId"
    :disabled="props.disabled"
    :aria-label="props.label || t('common.confirm')"
    @click="emit('select')"
  >
    <span class="my-component__label">{{ props.label }}</span>
  </Focusable>
</template>

<style scoped>
.my-component {
  padding: var(--ui-space-md) var(--ui-space-lg);
  border: 1px solid var(--ui-border-subtle);
  border-radius: var(--ui-radius-md);
  background: var(--ui-material-glass);
  color: var(--color-text-primary);
  font-size: var(--ui-text-body-sm);
  transition:
    border-color var(--ui-motion-fast),
    background-color var(--ui-motion-fast),
    box-shadow var(--ui-motion-fast);
}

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
</style>
```

---

## 2. SPATIAL NAVIGATION WIRING

- Every interactive control must use `Focusable` with a unique `id` and `scope-id` (`pnpm test:navigation-coverage` enforces 0 violations across all Vue files).
- Modal/overlay containers wrap content in `<FocusScope :id="scopeId" :active="open" :trap="true" :restore-focus="true" :default-focus-id="defaultId">`.
- Use `:on-back="handleClose"` or `@nav-back` plus an `Escape` listener guarded by `navigationEngine.isTopmostScope(scopeId)` so gamepad `B` and keyboard `Escape` behave identically.
- Scroll containers navigated by spatial focus must declare `data-nav-scroll-container` and reserve `padding` + `scroll-padding` of at least `var(--ui-focus-safe-inset)` (`8px`).

---

## 3. APP SHELL GRID & MODAL INERT PATTERN

From `src/components/layout/AppShellLayout.vue`:

```vue
<section class="app-shell" :class="{ 'app-shell--ambient-paused': isShellOverlayActive }">
  <FocusScope :id="SPATIAL_NAV_SCOPE_IDS.appShell" :default-focus-id="SPATIAL_NAV_NODE_IDS.topNav.brand">
    <TopNavBar :inert="isShellOverlayActive" @select="handleTopNavSelect" />
    <main class="app-shell__content" data-nav-scroll-container :inert="isShellOverlayActive">
      <slot />
    </main>
    <ShellActionHints :has-gamepad="hasConnectedGamepad" ... />
  </FocusScope>

  <!-- Overlays teleport to body; shell chrome stays inert while open -->
  <UserProfileMenu :open="isProfileMenuOpen" @close="closeProfileMenu" />
</section>
```

```css
.app-shell {
  display: grid;
  grid-template-columns: var(--ui-shell-dock-width) minmax(0, 1fr);
  grid-template-rows: var(--ui-shell-header-height) minmax(0, 1fr) auto;
  column-gap: var(--ui-shell-gap);
  height: 100dvh;
  overflow: hidden;
}
```

- `isShellOverlayActive` tracks `isProfileMenuOpen || authRecovery.open || !!shell.overlay`.
- Overlays inside pages call `useShellOverlayHints(() => props.open, ...)` so `AppShellLayout` automatically pauses ambient drift, marks `<TopNavBar>` and `<main>` `inert`, and updates footer action hints.

---

## 4. WAAPI MOTION & ROUTE CACHING

- **Transitions (`UiMotionTransition.vue`):**
  - Pages: `<UiMotionTransition :direction="pageMotion.direction" :axis="pageMotion.axis">`
  - Sub-panels: `<UiMotionTransition kind="panel" :direction="panelDirection">`
  - Overlays: `<UiMotionTransition kind="overlay">` with `data-ui-motion-panel` on the inner dialog/sheet.
- **Detail Depth (`src/app/page-motion.ts`):** Register every detail route in `DETAIL_DEPTH` (`cloud-game`, `my-friend`, `my-game`, `console-games`, `console-game`, `controller-tool`, `setting-stream-shortcuts`) so drill-in/back transitions animate horizontally along the X axis.
- **`<KeepAlive>` Contract (`src/App.vue` + `src/router/index.ts`):**
  - Shell layout itself is wrapped in `<KeepAlive :max="1">` keyed by `shellEpoch` (invalidated on logout) so returning from streaming restores the source page instantly.
  - Primary routes use `<KeepAlive v-if="currentRoute.meta.keepAlive !== false" :max="6">`.
  - Parameterized multi-instance detail routes explicitly set `meta.keepAlive: false` to prevent unbounded memory retention.

---

## 5. THEME, STARTUP SYNC & DENSITY

- **Startup FOUC Prevention (`src/main.ts`):** `bootstrap()` loads `locale` and `theme` via `rpc.config.get` with a bounded `250ms` timeout before `createApp(App).mount('#app')` (no duplicate theme read in `App.vue`).
- **Theme Switching (`src/app/theme.ts`):** Sets `document.documentElement.dataset.theme` (`dark` | `light`) and `colorScheme`. Theme token overrides live only in `_theme-semantic.scss` and `token-alias.scss`.
- **Density (`src/app/ui-density.ts`):** `comfortable` (`≥1600px`), `standard` (`≥1280px`), `compact` (`≥960px`), `narrow` (`<960px`). Default Tauri window is `1280×800` (`minWidth: 960`, `minHeight: 640`).
- **XCloud Grid Breakpoints:** `6` (`comfortable`) → `5` (`standard`) → `4` (`compact`) → `3` (`700–959px`) → `2` (`<700px`).

---

## 6. SCROLLBARS & SCSS CONVENTIONS

- **Scrollbars (`src/styles/base.css`):** Global desktop vertical containers display thin `6px` translucent scrollbars styled with `--ui-scrollbar-thumb` and `--ui-scrollbar-thumb-hover`. Horizontal rails (`.horizontal-list-rail__viewport`, `.xcloud-page__categories`) and stream windows (`body.stream-ui-window`) hide scrollbars.
- **SCSS Import Order (`src/styles/theme.scss`):**
  ```scss
  @use './theme-semantic'; // pulls _theme-foundation
  @use './token-alias';    // semantic alias bridge + light overrides
  ```
- **Color Mixing:** Use `color-mix(in srgb, var(--token) N%, transparent)` for subtle surface/border tints instead of raw `rgba(...)`.

---

## 7. I18N & AUTOMATED DESIGN GATES

- All UI copy must use `useI18n()` (in SFC setup) or `i18n.global.t(...)` (in shared non-component modules like `library-view.ts` / `use-playtimes.ts`).
- Required automated checks after UI changes:
  - `pnpm vitest run src/styles/ui-design-contract.test.ts` (window constraints, token resolution, light-theme isolation, button/type monotonicity, zh/en key parity, zero bare CJK in core templates)
  - `pnpm test:navigation-coverage` (all interactive elements focusable)
  - `pnpm lint:fix` & `pnpm typecheck` & `pnpm build`

---

## 8. COMMON PITFALLS

- ❌ **Don't add `:root[data-theme='light']` overrides in `tokens.css`** — it overrides `token-alias.scss` via higher specificity
- ❌ **Don't put `<h1>` inside `SettingSidebar`** — keep one `<h1>` per page in the primary content pane
- ❌ **Don't forget `:inert` on shell chrome when adding a new modal** — use `SettingModalShell` / `useShellOverlayHints`
- ❌ **Don't hide scrollbars globally** — keep desktop thin scrollbars visible except on horizontal rails and stream windows
- ❌ **Don't cache dynamic parameterized detail routes in `<KeepAlive>`** — mark `meta.keepAlive: false` or use a single keyed view with external state
- ✅ **Do pair `:hover` and `[data-focused='true']`** on every clickable button/row/card
- ✅ **Do register detail routes in `page-motion.ts` `DETAIL_DEPTH`** for consistent X-axis drill-in/back motion
