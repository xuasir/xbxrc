import type { RuntimeTraceRecordEventParams } from '../../shared/rpc/runtimeTrace'
import { describe, expect, it, vi } from 'vitest'
import { BACKEND_ZERO_COUNTER_FIELDS, compactProductionHealth, TRACE_ZERO_COUNTER_FIELDS } from '../../shared/diagnostics/production-health-budget'
import { projectProductionTracePayload } from '../../shared/diagnostics/production-trace-contract'
import contract from '../../shared/diagnostics/production-trace-contract.json'
import supply from './__fixtures__/livetime-supply.json'
import windowsHealth from './__fixtures__/windows-render-health.json'
import { createBrowserRuntimeTrace } from './browser-runtime-trace'

type CounterSnapshot = Partial<Record<typeof TRACE_ZERO_COUNTER_FIELDS[number] | typeof BACKEND_ZERO_COUNTER_FIELDS[number] | 'zeroCounterMask', number>>

describe('livetime mature production records', () => {
  it('retains a real Windows health row with GPU failure through the actual producer and preserves zero-counter evidence', async () => {
    for (const failureReason of [undefined, 'driver', 'overBudget', 'gpuCompletionDeadlineExceeded']) {
      const payload = structuredClone(windowsHealth)
      const completion: typeof payload.renderer.gpuTiming.completion & { failureReason?: string } = payload.renderer.gpuTiming.completion
      if (failureReason)
        completion.failureReason = failureReason
      const write = vi.fn(async (_params: RuntimeTraceRecordEventParams) => ({ accepted: true, disposition: 'enqueued' }))
      const trace = createBrowserRuntimeTrace({ write, context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 1, clientGeneration: 1 }) })
      trace.configure('production')
      expect(trace.record('browserPlaybackHealthObserved', payload), String(failureReason)).toBe(true)
      await trace.flush()
      const record = write.mock.calls[0]![0]
      const stored = record.payload as { trace: CounterSnapshot & { backend: CounterSnapshot } }
      expect(new TextEncoder().encode(JSON.stringify(record)).byteLength).toBeLessThanOrEqual(3840)
      expect(record.payload).toMatchObject({ network: payload.network, recovery: payload.recovery, frameSupply: payload.frameSupply, audio: payload.audio, coverage: payload.coverage, renderer: payload.renderer })
      if (failureReason === 'gpuCompletionDeadlineExceeded')
        expect(stored.trace.zeroCounterMask).toEqual(expect.any(Number))
      const counters: Array<[CounterSnapshot, CounterSnapshot, readonly (keyof CounterSnapshot)[]]> = [
        [stored.trace, payload.trace, TRACE_ZERO_COUNTER_FIELDS],
        [stored.trace.backend, payload.trace.backend, BACKEND_ZERO_COUNTER_FIELDS],
      ]
      for (const [actual, expected, fields] of counters) {
        for (const [index, field] of fields.entries())
          expect(actual[field] ?? ((actual.zeroCounterMask ?? 0) & (1 << index) ? 0 : undefined)).toEqual(expected[field])
      }
      expect(trace.snapshot().producerRowOversized).toBe(0)
    }
    const once = compactProductionHealth(windowsHealth, true)
    expect(compactProductionHealth(once, true)).toEqual(once)
    expect(projectProductionTracePayload('browserPlaybackHealthObserved', once).trace).toEqual(once.trace)
  })

  it('retains real supply clocks and core stage maxima inside the existing row budget', async () => {
    const write = vi.fn(async (_params: RuntimeTraceRecordEventParams) => ({ accepted: true, disposition: 'enqueued' }))
    const trace = createBrowserRuntimeTrace({ write, context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 1, clientGeneration: 1 }) })
    trace.configure('production')
    const timestampOrder = { checked: 123456, duplicates: 1, regressions: 1, maxRegressionUs: 16667, lastRegression: [123450, 1800016667, 1800000000] }
    const payload = { ...supply, decodedSupply: { ...supply.decodedSupply, readerGeneration: 4, timestampOrder } }
    expect(trace.record('decodedFrameSupplyObserved', payload)).toBe(true)
    await trace.flush()
    const record = write.mock.calls[0]![0] as any
    expect(record.payload.decodedSupply).toMatchObject({ readWaitMaxMs: supply.decodedSupply.readWaitMaxMs, transferMaxMs: supply.decodedSupply.transferMaxMs, budgetQualification: { source: 'timestamp' }, mediaAge: { state: 'relative' }, readerGeneration: 4, timestampOrder })
    expect(new TextEncoder().encode(JSON.stringify(record)).byteLength).toBeLessThanOrEqual(2048 - 256)
    expect(trace.snapshot().producerRowOversized).toBe(0)
  })

  it('compacts a mature six-section health payload before producer admission', async () => {
    const distribution = { count: 256, retained: 256, p50Ms: 1.12456789, p95Ms: 2.12456789, p99Ms: 3.12456789, maxMs: 12.12456789, maxObservedMs: 15.12456789 }
    const payload = {
      sampleId: '1:7430',
      healthSequence: 1867,
      sampledAtMs: 1899682.4,
      observationState: 'fresh',
      rendererKind: 'webgl2',
      rendererTargetFps: 60,
      expectedFps: 60,
      connectionState: 'connected',
      window: { startMs: 1898682.4, endMs: 1899682.4, elapsedMs: 1000, firstSampleId: '1:7426', lastSampleId: '1:7430', sampleCount: 4, validSampleCount: 4, partial: false },
      coverage: { elapsedMs: 1000, validMs: 1000, ratio: 1, maxSampleGapMs: 253.12456789, counterMs: { received: 1000, decoded: 1000, videoPresent: 1000, callbacks: 1000, rendererSubmit: 1000 } },
      network: { state: 'stable', rttMs: 6, jitterMs: 16, packetLossRatio: 0.0001, bitrateKbps: 28000, jitterBufferMs: 15, packetAgeMs: 0 },
      recovery: { cause: 'unknown', firstFrameStage: 'firstPresented', presentationMilestone: 'mediaReady', controlChannelState: 'open', actionPending: false, totalFreezesDuration: 1.23456789, decodeMs: 1.23, nativeRecoveryGate: 'unsupported' },
      frameSupply: { rateScope: 'bucket', receivedFps: 60, decodeFps: 60, videoPresentFps: 60, callbackFps: 60, rendererSubmitFps: 60, sourceWidth: 2560, sourceHeight: 1440, outputWidth: 2560, outputHeight: 1440, maxCallbackIntervalMs: 217.6, delta: Object.fromEntries(contract.children.delta.map(key => [key, 123456])), totals: Object.fromEntries(contract.children.totals.map(key => [key, 123456])), windows: { short: Object.fromEntries(contract.children.short.map(key => [key, 60.12456789])), long: Object.fromEntries(contract.children.long.map(key => [key, 60.12456789])) } },
      renderer: { submitAgeMs: 190.3, submitAgeObservedAtMs: 1899680, snapshotAgeMs: 2.4, maxSubmitAgeMs: 190.3, screenPresentState: 'unavailable', timingScope: 'retainedSamples', timing: { duration: distribution, upload: distribution, submit: distribution, interval: distribution }, gpuTiming: { state: 'ready', duration: distribution, completion: { state: 'ready', latest: { submittedAtMs: 1899550, insertedAtMs: 1899550.1, observedAtMs: 1899612, lowerBoundMs: 30.3, upperBoundMs: 62 } } } },
      audio: { state: 'ready', audioStats: { coverageMs: 250, jitterBufferMs: 150, jitterBufferTargetMs: 140, jitterBufferMinimumMs: 40, samplesReceivedTotal: 86400000, concealedSamplesTotal: 20000, insertedSamplesDelta: 0, removedSamplesDelta: 0, recoveryWindow: { coverageMs: 1000, sampleCount: 4, maxSampleGapMs: 250, concealedRatio: 0.124, maxConcealedRatio: 0.6457 } } },
      trace: { droppedEssential: 0, producerRowOversized: 1854, ipcFailed: 0, backend: { keyDropped: 0, ioDropped: 0 } },
    }
    const projected = projectProductionTracePayload('browserPlaybackHealthObserved', payload)
    expect(new TextEncoder().encode(JSON.stringify(projected)).byteLength).toBeGreaterThan(3840)
    const write = vi.fn(async (_params: RuntimeTraceRecordEventParams) => ({ accepted: true, disposition: 'enqueued' }))
    const trace = createBrowserRuntimeTrace({ write, context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 1, clientGeneration: 1 }) })
    trace.configure('production')
    expect(trace.record('browserPlaybackHealthObserved', payload)).toBe(true)
    await trace.flush()
    const record = write.mock.calls[0]![0] as any
    expect(record.payload).toMatchObject({ projection: 'compact', frameSupply: { delta: { received: 123456, burstDrops: 123456 } }, renderer: { timing: { interval: { maxMs: 12.12 } }, gpuTiming: { completion: { latest: { observedAtMs: 1899612, lowerBoundMs: 30.3 } } } }, audio: { audioStats: { recoveryWindow: { concealedRatio: 0.124 } } }, trace: { producerRowOversized: 1854 } })
    expect(new TextEncoder().encode(JSON.stringify(record)).byteLength).toBeLessThanOrEqual(3840)
    expect(record.payload.network.packetLossRatio).toBe(0.0001)
    expect(trace.snapshot().producerRowOversized).toBe(0)
  })
})
