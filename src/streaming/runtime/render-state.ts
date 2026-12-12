import type { StreamRenderState } from './runtime-contract'

export function renderStateLabel(state: StreamRenderState, t: (key: string) => string): string {
  if (state.engine === null)
    return t('setting.renderControls.preparing')
  const parts: string[] = state.engine === 'compatibility' ? [t('setting.renderControls.compatibilityRendering')] : []
  if (state.superResolution)
    parts.push(state.superResolutionActive === false ? t('setting.renderControls.srAtTarget') : 'SR')
  if (state.frameGeneration)
    parts.push(t('setting.renderControls.fgShort'))
  if (state.sharpening)
    parts.push(`${t('setting.renderControls.sharpening')}${t(`setting.renderControls.choices.${state.sharpening}`)}`)
  if (state.style && state.style !== 'standard')
    parts.push(t(`setting.renderControls.colors.${state.style}`))
  const label = parts.length ? parts.join(' · ') : t('setting.renderControls.defaultRendering')
  const reason = state.fallbackReason ? t(`setting.renderControls.fallback.${state.fallbackReason}`) : state.pending ? t('setting.renderControls.switching') : ''
  return reason ? `${label} · ${reason}` : label
}
