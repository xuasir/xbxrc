import type { DecodedFrameSupplyObservation } from '../../player/domain/media'
import type { RuntimeTraceRecordEventParams } from '../../shared/rpc/runtimeTrace'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { FrameSupplyDiagnostics } from '../../player/infra/render/frame-supply-diagnostics'
import { LatencyWindow } from '../../shared/latency-window'
import { facts, observation } from './__fixtures__/playback'
import { createBrowserPlaybackTrace } from './browser-playback-trace'
import { createBrowserRuntimeTrace } from './browser-runtime-trace'

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function fixture(write?: (event: string, payload: Record<string, unknown>) => boolean) {
  let at = 0
  vi.spyOn(performance, 'now').mockImplementation(() => at)
  vi.stubGlobal('PerformanceObserver', undefined)
  const diagnostics = new FrameSupplyDiagnostics()
  const distribution = new LatencyWindow().snapshot()
  const supply: DecodedFrameSupplyObservation = { schemaVersion: 1, readerGeneration: 1, clockDomain: 'performanceEpoch', observedAtMs: 0, receivedMessages: 1, deliveredFrames: 1, staleFrameDropCount: 0, invalidClockCount: 0, deliveryBudgetMs: 50, workerReadFrames: 1, workerSentFrames: 1, workerOverwriteCount: 0, workerAckCount: 1, timing: { readWait: distribution, pendingWait: distribution, transfer: distribution, consume: distribution, receiveInterval: distribution, ackRoundTrip: distribution, ackDelivery: distribution } }
  const rows: Array<{ event: string, payload: any }> = []
  const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => facts, trace: () => ({ profile: 'production' }), write: (event, payload) => {
    if (write && !write(event, payload))
      return false
    rows.push({ event, payload })
    return true
  } })
  const frame = (sequence: number, time: number, severityMs: number) => diagnostics.record({ sequence, atMs: time, startup: false, severityMs, reasons: ['readWait'], times: [1794285000000 + time - severityMs, 1794285000000 + time, 1794285000000 + time, 1794285000001 + time, 1794285000002 + time, 0, 0] })
  const observe = (time: number, peer = 1) => {
    at = time
    supply.diagnostics = diagnostics.snapshot(at)
    trace.observe(observation(at, { rendererDecodedFrameSupply: supply }, { peerGeneration: peer }))
  }
  trace.begin()
  observe(0)
  return { trace, rows, diagnostics, frame, observe, supply, setAt: (value: number) => {
    at = value
  }, anomalies: () => rows.filter(row => row.event === 'browserPlaybackAnomalySample' && row.payload.phase === 'frameSupply') }
}

describe('production supply peak publication', () => {
  it('compacts rich task and GPU details while preserving the peak and Main qualification', async () => {
    const records: RuntimeTraceRecordEventParams[] = []
    const producer = createBrowserRuntimeTrace({ context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 123, clientGeneration: 123 }), write: async (record) => {
      records.push(record)
      return { accepted: true, disposition: 'enqueued' }
    } })
    producer.configure('production')
    const f = fixture((event, payload) => producer.record(event, payload, { intervalManaged: true }))
    f.frame(110000, 100, 254.123456)
    f.supply.clock = { state: 'calibrated', samples: 360, rejected: 2, probes: 362, offsetMs: -100.125, uncertaintyMs: 2.5, ageMs: 4999 }
    f.supply.invalidClockReasons = { outsideCalibration: 1234, workerOrderOrNonFinite: 1234 }
    f.supply.diagnostics = f.diagnostics.snapshot(2000)
    const peak = f.supply.diagnostics.peaks![0]!
    peak.reasons = ['readWait', 'receiveGap', 'transfer', 'consume', 'staleDrop', 'outsideCalibration']
    peak.longTasks = [{ atMs: 1899900.123456789, durationMs: 123.45678912345 }, { atMs: 1899930.123456789, durationMs: 123.45678912345 }]
    peak.times[5] = 1794285000103
    peak.times[6] = 1794285000104
    peak.offsetMs = -100.125
    peak.uncertaintyMs = 2.5
    peak.mainThread = { readerScope: 'main-thread', observedAtEpochMs: 1794285002000, taskState: 'observing', dispatchSamples: 3, dispatchSpanMs: 260.25, dispatchMaxMs: 254.24, dispatchLowerBoundMs: 251.74, uncertaintyMs: 2.5, longTaskCount: 2, longTaskOverlapMs: 250.23, longTasks: [{ atMs: 1794285000001, durationMs: 95.12 }, { atMs: 1794285000098, durationMs: 100.11 }] }
    f.setAt(2000)
    f.trace.observe(observation(2000, { rendererDecodedFrameSupply: f.supply, rendererGpuTiming: { duration: new LatencyWindow().snapshot(), completion: { state: 'ready', insertionCpuMaxMs: 1.23, latest: { submittedAtMs: 1990.123456, insertedAtMs: 1990.234567, observedAtMs: 2000.345678, lowerBoundMs: 30.123456, upperBoundMs: 62.123456, polls: 5, surfaceGeneration: 1234, renderEpoch: 1234, frameVideoGeneration: 1234, frameSequence: 110000 } } } }))
    await producer.flush()
    const record = records.find(row => row.event === 'browserPlaybackAnomalySample')!
    expect(record.payload).toMatchObject({ decodedSupply: { diagnostics: { detailsCompacted: true, lastAnomaly: { sequence: 110000, severityMs: 254.12 }, mainThread: { dispatchLowerBoundMs: 251.74, longTaskCount: 2, longTasks: [] } } } })
    expect(new TextEncoder().encode(JSON.stringify(record)).byteLength).toBeLessThanOrEqual(1792)
    expect(producer.snapshot().producerRowOversized).toBe(0)
    f.trace.end()
    await producer.flush()
    f.diagnostics.dispose()
  })

  it('publishes the completed strong window before the next light frame and flushes the open ending peak', () => {
    const f = fixture()
    f.frame(1, 100, 35)
    f.frame(2, 300, 200)
    f.observe(1000)
    expect(f.anomalies()).toHaveLength(0)
    f.frame(3, 1101, 36)
    f.observe(2000)
    expect(f.anomalies()[0]!.payload.decodedSupply.diagnostics).toMatchObject({ selection: 'windowPeak', lastAnomaly: { sequence: 2, severityMs: 200, closed: true } })
    f.setAt(2000)
    f.trace.end()
    expect(f.anomalies().map(row => row.payload.decodedSupply.diagnostics.lastAnomaly.sequence)).toEqual([2, 3])
    expect(f.anomalies()[1]!.payload.decodedSupply.diagnostics.lastAnomaly.closed).toBe(false)
    f.diagnostics.dispose()
  })

  it('retries failed admission and isolates equal sequences across peer generations', () => {
    let attempts = 0
    const f = fixture((event, payload) => event !== 'browserPlaybackAnomalySample' || payload.phase !== 'frameSupply' || ++attempts > 1)
    f.frame(1, 100, 200)
    f.observe(2000)
    expect(f.anomalies()).toHaveLength(0)
    f.observe(3000)
    expect(f.anomalies()).toHaveLength(1)
    f.observe(4000, 2)
    expect(f.anomalies()).toHaveLength(2)
    f.trace.end()
    f.diagnostics.dispose()
  })

  it('keeps legacy first-anomaly publication retryable', () => {
    let attempts = 0
    const f = fixture((event, payload) => event !== 'browserPlaybackAnomalySample' || payload.phase !== 'frameSupply' || ++attempts > 1)
    f.frame(1, 100, 40)
    f.supply.diagnostics = f.diagnostics.snapshot(2000)
    delete f.supply.diagnostics.peaks
    f.setAt(2000)
    f.trace.observe(observation(2000, { rendererDecodedFrameSupply: f.supply }))
    f.setAt(3000)
    f.trace.observe(observation(3000, { rendererDecodedFrameSupply: f.supply }))
    expect(f.anomalies()[0]!.payload.decodedSupply.diagnostics.selection).toBe('firstAnomaly')
    f.trace.end()
    f.diagnostics.dispose()
  })

  it('retains Main task fields in actual production JSONL under sustained one-minute peak budgets', async () => {
    const records: RuntimeTraceRecordEventParams[] = []
    const producer = createBrowserRuntimeTrace({ context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 123, clientGeneration: 123 }), write: async (record) => {
      records.push(record)
      return { accepted: true, disposition: 'enqueued' }
    } })
    producer.configure('production')
    const f = fixture((event, payload) => producer.record(event, payload, { intervalManaged: true }))
    for (let second = 0; second < 60; second++) {
      f.frame(second * 2 + 1, second * 1000 + 100, 35)
      f.frame(second * 2 + 2, second * 1000 + 400, 200)
      const time = (second + 2) * 1000
      f.supply.diagnostics = f.diagnostics.snapshot(time)
      for (const peak of f.supply.diagnostics.peaks!) {
        peak.mainThread = { readerScope: 'main-thread', observedAtEpochMs: 1794285000000 + time, taskState: 'observing', dispatchSamples: 3, dispatchSpanMs: 204.256789, dispatchMaxMs: 180.123456, dispatchLowerBoundMs: 177.623456, uncertaintyMs: 2.5, longTaskCount: 2, longTaskOverlapMs: 195.234567, longTasks: [{ atMs: 1794285000001, durationMs: 95.123456 }, { atMs: 1794285000098, durationMs: 100.111111 }] }
      }
      f.setAt(time)
      f.trace.observe(observation(time, { rendererDecodedFrameSupply: f.supply }))
      await producer.flush()
    }
    f.trace.end()
    await producer.flush()
    const anomalies = records.filter(r => r.event === 'browserPlaybackAnomalySample')
    expect(anomalies).toHaveLength(60)
    expect(anomalies[0]!.payload).toMatchObject({ decodedSupply: { diagnostics: { selection: 'windowPeak', lastAnomaly: { severityMs: 200 }, mainThread: { readerScope: 'main-thread', taskState: 'observing', dispatchMaxMs: 180.12, dispatchLowerBoundMs: 177.62, longTaskCount: 2, longTasks: [{ atMs: 1794285000001, durationMs: 95.12 }, { atMs: 1794285000098, durationMs: 100.11 }] } } } })
    const encoder = new TextEncoder()
    const lengths = anomalies.map((r, seq) => encoder.encode(`${JSON.stringify({ schemaVersion: 3, seq: seq + 1, traceRunId: '1794116093651-10000', tsMs: 1794116093651, traceMode: 'production', traceProfile: 'production', domain: 'streaming-runtime-host', ...r })}\n`).byteLength)
    expect(Math.max(...lengths)).toBeLessThanOrEqual(2048)
    expect(lengths.reduce((sum, n) => sum + n, 0)).toBeLessThanOrEqual(131072)
    expect(producer.snapshot()).toMatchObject({ dropped: 0, producerRowOversized: 0, ipcFailed: 0 })
    f.diagnostics.dispose()
  })
})
