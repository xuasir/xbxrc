import type { RuntimeTraceRecordEventParams } from '../../shared/rpc/runtimeTrace'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { afterEach, expect, it, vi } from 'vitest'
import { createRuntimeTraceTransport, TRACE_TRANSPORT_BUDGET } from '../../shared/diagnostics/runtime-trace-transport'
import { facts, observation } from './__fixtures__/playback'
import { createBrowserPlaybackTrace } from './browser-playback-trace'
import { createBrowserRuntimeTrace } from './browser-runtime-trace'

const baselinePath = new URL('./__fixtures__/trace-fidelity-baseline.json', import.meta.url)
afterEach(() => {
  vi.useRealTimers()
  vi.restoreAllMocks()
})

function fingerprints(rows: RuntimeTraceRecordEventParams[]) {
  return rows.map(row => ({ event: row.event, observedAtMs: (row.payload as Record<string, unknown>).observedAtMs, sha256: createHash('sha256').update(JSON.stringify(row)).digest('hex') }))
}

// 基线由实施前 producer 源码生成；manifest 已同步音频优化新增的 decodedSupplyMs=1000，保持 dev / 250ms事实 / 1Hz聚合。
it('matches the pre-refactor event/field/time/distribution baseline through anomaly recovery, bursts, generation changes and stop', async () => {
  vi.useFakeTimers()
  vi.setSystemTime(1796204585000)
  vi.spyOn(performance, 'timeOrigin', 'get').mockReturnValue(1796204585000)
  let at = 0
  let generation = 1
  vi.spyOn(performance, 'now').mockImplementation(() => at)
  const rows: RuntimeTraceRecordEventParams[] = []
  const write = async (params: RuntimeTraceRecordEventParams) => {
    rows.push(JSON.parse(JSON.stringify(params)))
    return { accepted: true, disposition: 'enqueued' as const }
  }
  const transport = createRuntimeTraceTransport({ writeBatch: ({ records }) => new Promise((resolve) => {
    setTimeout(() => {
      records.forEach(row => rows.push(row))
      resolve({ results: records.map(() => ({ accepted: true, disposition: 'enqueued' })) })
    }, 25)
  }) })
  const input = transport.producer('input', TRACE_TRANSPORT_BUDGET.producers.input)
  let factory = createBrowserRuntimeTrace
  if (process.env.TRACE_BASELINE_MODULE)
    factory = (await import(/* @vite-ignore */ process.env.TRACE_BASELINE_MODULE)).createBrowserRuntimeTrace
  const baseline = Boolean(process.env.TRACE_BASELINE_MODULE)
  const browser = factory({
    context: () => ({ sessionId: 'session', runtimeGeneration: generation, clientGeneration: generation }),
    ...(baseline ? { write } : { transport }),
  })
  browser.configure('dev')
  const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => facts, trace: () => ({}), write: (event, payload, options) => browser.record(event, payload, options) })
  trace.begin()
  for (at = 0; at <= 60000; at += 250) {
    const sample = observation(at, {
      maxCallbackIntervalMs: at >= 20000 && at < 26000 ? 150 : 16.667,
      rendererTiming: { interval: { count: 256, retained: 256, p95Ms: 17, p99Ms: 20, maxMs: 35 } },
    })
    trace.observe(sample)
    trace.tick()
    browser.record('browserWebRtcStatsObserved', { ...sample.sample })
    await vi.advanceTimersByTimeAsync(250)
    if (at === 30000) {
      generation++
      for (let sequence = 0; sequence < 32; sequence++)
        expect(browser.record('renderExecutionObserved', { observedAtMs: at + sequence / 60, renderEpoch: generation, realtimeDrawCount: sequence }, { intervalManaged: true })).toBe(true)
      for (let sequence = 0; sequence < 64; sequence++) {
        const params = { event: 'gamepadInputChanged', payload: { observedAtMs: at + sequence * 4, workerGeneration: generation, sequence, pressed: sequence % 2 === 0 } }
        if (baseline)
          await write(params)
        else expect(input.enqueue(params, new TextEncoder().encode(JSON.stringify(params)).length)).toBeDefined()
      }
      await vi.advanceTimersByTimeAsync(500)
    }
  }
  at = 60000
  trace.end('sessionEnded')
  const flushed = baseline ? browser.flush(1000) : transport.flush(1000)
  await vi.advanceTimersByTimeAsync(500)
  expect(await flushed).toBe(true)
  const state = browser.snapshot()
  expect(state).toMatchObject({ dropped: 0, producerRowOversized: 0, ipcFailed: 0, ackMissing: 0, pending: 0, inFlight: 0 })
  // 跨来源交错属于运输时序；每个来源的源序列和完整JSON值保持。
  const ordered = rows.filter(row => row.event !== 'gamepadInputChanged').concat(rows.filter(row => row.event === 'gamepadInputChanged'))
  const actual = fingerprints(ordered)
  if (baseline)
    writeFileSync(baselinePath, `${JSON.stringify(actual, null, 2)}\n`)
  else expect(actual).toEqual(JSON.parse(readFileSync(baselinePath, 'utf8')))
  if (process.env.TRACE_REPLAY_METRICS_PATH)
    writeFileSync(process.env.TRACE_REPLAY_METRICS_PATH, `${JSON.stringify({ durationMs: 60000, rpcDelayMs: 25, inputBurstRows: 64, browserBurstRows: 32, rows: rows.length, sourceRowsSha256: createHash('sha256').update(JSON.stringify(actual)).digest('hex'), producer: state, transport: baseline ? undefined : transport.snapshot() }, null, 2)}\n`)
})
