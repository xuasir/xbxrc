import type { StreamStats } from '../../player'

/** 新鲜生产者时钟与完成下界独立于平均吞吐；物理present保持独立资格。 */
export function resolveBrowserRenderDeadline(stats: StreamStats) {
  const at = stats.statsSampledAtMs
  const budget = stats.rendererTargetFps ?? 60
  if (stats.statsObservationState !== 'fresh' || at === undefined || !Number.isFinite(at) || !Number.isFinite(budget) || budget <= 0 || stats.rendererKind === undefined || stats.rendererKind === 'video')
    return
  const execution = stats.rendererExecution
  const worker = execution?.mode !== undefined && execution.mode !== 'main'
  const producerFresh = !worker || (execution.observedAtMs !== undefined && Number.isFinite(execution.observedAtMs)
    && (execution.snapshotAgeMs ?? Infinity) <= 250 && Math.abs(at - execution.observedAtMs) <= 250)
  const ageAt = stats.rendererSubmitAgeObservedAtMs
  if (producerFresh && ageAt !== undefined && Number.isFinite(ageAt) && Math.abs(at - ageAt) <= 250
    && (stats.rendererSubmitAgeMs ?? 0) >= Math.max(100, 3000 / budget)) {
    const outstanding = stats.rendererLatestVideoSequence !== undefined && (stats.rendererSubmittedVideoSequence ?? -1) < stats.rendererLatestVideoSequence
    return { cause: outstanding ? 'renderStarvation' as const : 'frameDeliveryLimited' as const, reason: 'rendererDeadlineExceeded' as const }
  }
  const completion = stats.rendererGpuTiming?.completion?.latest
  if (producerFresh && completion && [completion.submittedAtMs, completion.insertedAtMs, completion.observedAtMs, completion.lowerBoundMs].every(value => value !== undefined && Number.isFinite(value))
    && Math.abs(at - completion.observedAtMs) <= 1000
    && completion.insertedAtMs! >= completion.submittedAtMs && completion.insertedAtMs! - completion.submittedAtMs <= 4
    && completion.lowerBoundMs >= Math.max(25, 1500 / budget)) {
    return { cause: 'gpuCompletionLimited' as const, reason: 'gpuCompletionDeadlineExceeded' as const }
  }
}
