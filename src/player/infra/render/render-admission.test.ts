import type { GpuCompletionSample } from './gpu-completion-probe'
import type { ObservedVideoFrameMetadata } from './video-frame-source'
import { describe, expect, it } from 'vitest'
import { RenderAdmission } from './render-admission'

function sample(id: number, at: number, lowerBoundMs = 40): GpuCompletionSample {
  return { generation: 1, sampleId: id, submission: id, requestedAtMs: at - 50, submittedAtMs: at - 50, insertedAtMs: at - 49, observedAtMs: at, insertionDispatchMs: 1, pollDispatchMaxMs: 1, lowerBoundMs, upperBoundMs: 50, polls: 4, outcome: 'completed' }
}
function metadata(sequence: number, extra: Partial<ObservedVideoFrameMetadata> = {}): ObservedVideoFrameMetadata {
  return { newFrame: true, localSequence: sequence, videoGeneration: 1, trackingSource: 'decodedFrame', ...extra }
}
function pressure() {
  const admission = new RenderAdmission()
  admission.configure('gpu-pressure', 60)
  admission.admit(1000, sample(1, 1000))
  admission.admit(2000, sample(2, 2000))
  expect(admission.snapshot().mode).toBe('pressure')
  return admission
}

describe('upload admission', () => {
  it.each([30, 60])('preserves steady %ifps and jittering source coverage in pressure mode', (fps) => {
    const admission = pressure()
    let accepted = 0
    for (let i = 0; i < fps * 10; i++) {
      const at = 2100 + i * 1000 / fps + [-3, 0, 3][i % 3]!
      const m = metadata(i + 1, { mediaTime: i / fps, sourcePeriodMs: i >= 6 ? 1000 / fps : undefined })
      admission.prepare(at, m, undefined)
      expect(admission.fresh(at, 0, m)).toBe(true)
      accepted += Number(admission.admit(at, sample(3 + Math.floor(i / fps), at - 1)))
    }
    expect(accepted).toBeGreaterThanOrEqual(fps * 10 * 0.98)
    expect(admission.snapshot()).toMatchObject({ mode: 'pressure', periodSource: 'media' })
  })

  it('bounds a recovery microburst, releases immediately and resumes after a stall', () => {
    const admission = pressure()
    expect(admission.admit(2100, sample(2, 2000))).toBe(true)
    let accepted = 0
    for (let i = 1; i <= 12; i++)
      accepted += Number(admission.admit(2100 + i, sample(2, 2000)))
    expect(accepted).toBeLessThanOrEqual(1)
    expect(admission.snapshot().pressureDrops).toBeGreaterThanOrEqual(11)
    expect(admission.admit(3000, sample(3, 3000))).toBe(true)
  })

  it('requires independent high samples, holds pressure and exits after three healthy samples', () => {
    const admission = new RenderAdmission()
    admission.configure('gpu-pressure', 60)
    for (let i = 0; i < 100; i++) admission.admit(1000 + i, sample(1, 1000))
    expect(admission.snapshot().mode).toBe('normal')
    admission.admit(2000, sample(2, 2000))
    expect(admission.snapshot().mode).toBe('pressure')
    admission.admit(2200, sample(3, 2200, 0))
    admission.admit(2300, sample(4, 2300, 0))
    admission.admit(2400, sample(5, 2400, 0))
    expect(admission.snapshot().mode).toBe('pressure')
    admission.admit(3100, sample(6, 3100, 0))
    expect(admission.snapshot()).toMatchObject({ mode: 'normal', reason: 'gpuHealthy' })
  })

  it.each([undefined, sample(3, 0)])('returns to normal when GPU feedback expires or becomes unavailable', (feedback) => {
    const admission = pressure()
    expect(admission.admit(3000, feedback)).toBe(true)
    expect(admission.snapshot()).toMatchObject({ mode: 'normal', reason: 'sampleUnavailable' })
  })

  it('checks conservative calibrated age while preserving unknown clocks and continuing late supply', () => {
    const admission = new RenderAdmission()
    admission.configure('gpu-pressure', 60)
    expect(admission.fresh(100, 1000, metadata(1, { readFinishedAtEpochMs: 1067, clockUncertaintyMs: 3, deliveryBudgetMs: 30 }))).toBe(true)
    expect(admission.fresh(101, 1000, metadata(2, { readFinishedAtEpochMs: 1067, clockUncertaintyMs: 3, deliveryBudgetMs: 30 }))).toBe(false)
    expect(admission.lastDropReason).toBe('stale')
    expect(admission.fresh(200, 1000, metadata(3))).toBe(true)
    expect(admission.fresh(200, 1000, metadata(3))).toBe(false)
    expect(admission.lastDropReason).toBe('identity')
    expect(admission.fresh(300, 1000, metadata(4, { receivedAtMs: 100 }))).toBe(true)
  })

  it.each(['video', 'reader', 'link', 'size', 'format', 'timestamp', 'pause'] as const)('retires pressure after %s scope changes', (change) => {
    const admission = new RenderAdmission()
    admission.configure('gpu-pressure', 60)
    const frame = { timestamp: 0, displayWidth: 16, displayHeight: 12, format: 'RGBA' } as VideoFrame
    admission.prepare(1000, metadata(1, { readerGeneration: 1, frameLinkEpoch: 1 }), frame)
    admission.admit(1000, sample(1, 1000))
    admission.admit(2000, sample(2, 2000))
    const m = metadata(2, { videoGeneration: change === 'video' ? 2 : 1, readerGeneration: change === 'reader' ? 2 : 1, frameLinkEpoch: change === 'link' ? 2 : 1 })
    const next = { timestamp: change === 'timestamp' ? 100000 : 16667, displayWidth: change === 'size' ? 20 : 16, displayHeight: 12, format: change === 'format' ? 'NV12' : 'RGBA' } as VideoFrame
    expect(admission.prepare(change === 'pause' ? 4000 : 2010, m, next)).toBe(true)
    expect(admission.snapshot()).toMatchObject({ mode: 'normal', periodSource: 'configured' })
    expect(admission.fresh(2010, 0, m)).toBe(true)
  })

  it('keeps baseline policy and resets target configuration synchronously', () => {
    const admission = new RenderAdmission()
    expect(admission.fresh(10000, 0, metadata(1, { readFinishedAtEpochMs: 0, clockUncertaintyMs: 0, deliveryBudgetMs: 20 }))).toBe(true)
    expect(admission.admit(0)).toBe(true)
    expect(admission.configure('gpu-pressure', 0)).toBe(true)
    expect(admission.configure('gpu-pressure', 0)).toBe(false)
    expect(admission.configure('gpu-pressure', 60)).toBe(true)
    expect(admission.snapshot().mode).toBe('normal')
  })
})
