import { describe, expect, it } from 'vitest'
import { observation } from './__fixtures__/playback'
import { resolveBrowserRenderDeadline } from './browser-render-deadline'
import { BrowserRenderHealth, resolveBrowserRenderCause } from './browser-render-health'

function sample(at: number, patch: Record<string, unknown> = {}) {
  return observation(at, { statsSampledAtMs: at, rendererFrameSource: 'main-thread', rendererSubmitAgeMs: 200, rendererSubmitAgeObservedAtMs: at - 10, rendererExecution: { mode: 'window-read-worker-render', state: 'ready', observedAtMs: at - 10, snapshotAgeMs: 10 }, rendererLatestVideoSequence: 100, rendererSubmittedVideoSequence: 100, browserStatsWindows: { short: { inboundFpsAvg: 60, decodeFpsAvg: 60, callbackFpsAvg: 60, rendererSubmitFpsAvg: 60, receivedCoverageMs: 3000, decodeCoverageMs: 3000, rendererCoverageMs: 3000 } }, ...patch }).stats
}

describe('render deadline qualification', () => {
  it('reports a 200ms supply hole independently of catchup throughput and clears on recovery', () => {
    const health = new BrowserRenderHealth()
    const stats = sample(4000)
    expect(resolveBrowserRenderCause(stats)).toBe('frameDeliveryLimited')
    expect(health.observe(stats, 4000)).toMatchObject({ reason: 'rendererDeadlineExceeded', fallback: false })
    expect(health.warning).toBe('performance')
    expect(health.observe(sample(4250, { rendererSubmitAgeMs: 5 }), 4250)).toBeUndefined()
    expect(health.warning).toBeUndefined()
  })

  it('requires fresh producer clocks for the deadline lane and retains resume qualification', () => {
    expect(resolveBrowserRenderDeadline(sample(4000, { rendererExecution: { mode: 'worker-direct', observedAtMs: 3000, snapshotAgeMs: 1000 } }))).toBeUndefined()
    expect(resolveBrowserRenderDeadline(sample(4000, { rendererSubmitAgeObservedAtMs: undefined }))).toBeUndefined()
    const health = new BrowserRenderHealth()
    expect(health.observe(sample(4000), 4000, 5000)).toBeUndefined()
    health.invalidate(5000)
    expect(health.observe(sample(6000), 6000)).toBeUndefined()
  })

  it('uses recent GPU lower bounds and rejects late insertion, old samples and polling upper bounds', () => {
    const gpu = (lowerBoundMs: number, insertedAtMs = 3800.2, observedAtMs = 3862) => ({ completion: { latest: { submittedAtMs: 3800, insertedAtMs, observedAtMs, lowerBoundMs, upperBoundMs: 62 } } })
    expect(resolveBrowserRenderCause(sample(4000, { rendererSubmitAgeMs: 5, rendererGpuTiming: gpu(30) }))).toBe('gpuCompletionLimited')
    for (const timing of [gpu(0), gpu(30, 3850), gpu(30, 3800.2, 1000)])
      expect(resolveBrowserRenderDeadline(sample(4000, { rendererSubmitAgeMs: 5, rendererGpuTiming: timing }))).toBeUndefined()
  })
})
