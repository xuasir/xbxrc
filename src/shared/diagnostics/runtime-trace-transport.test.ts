import type { RuntimeTraceRecordBatchResult, RuntimeTraceRecordEventParams } from '../rpc/runtimeTrace'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { createRuntimeTraceTransport, TRACE_TRANSPORT_BUDGET } from './runtime-trace-transport'

const enqueued = { accepted: true, disposition: 'enqueued' } as const
const bytes = (params: RuntimeTraceRecordEventParams) => new TextEncoder().encode(JSON.stringify(params)).length
afterEach(() => {
  vi.useRealTimers()
  vi.restoreAllMocks()
})

describe('shared trace transport', () => {
  it('retains all 64 input burst / 32 browser rows, source times, scopes and ordering through delayed IPC and flush', async () => {
    vi.useFakeTimers()
    const records: RuntimeTraceRecordEventParams[] = []
    const transport = createRuntimeTraceTransport({ writeBatch: ({ records: batch }) => new Promise((resolve) => {
      setTimeout(() => {
        records.push(...batch)
        resolve({ results: batch.map(() => enqueued) })
      }, 25)
    }) })
    const browser = transport.producer('browser', TRACE_TRANSPORT_BUDGET.producers.browser)
    const input = transport.producer('input', TRACE_TRANSPORT_BUDGET.producers.input)
    const execution = transport.producer('execution', TRACE_TRANSPORT_BUDGET.producers.execution)
    const expected: RuntimeTraceRecordEventParams[] = []
    for (const [producer, count, event] of [[browser, 32, 'renderExecutionObserved'], [input, 64, 'inputStateChanged']] as const) {
      for (let i = 0; i < count; i++) {
        const params = { event, payload: { observedAtMs: i * 1000 / 60, clockDomain: 'monotonic', runtimeGeneration: i < 16 ? 1 : 2, sequence: i }, sessionId: 'session' }
        expected.push(params)
        expect(producer.enqueue(params, bytes(params))).toBeDefined()
      }
    }
    const terminal = { event: 'traceProducerDrainObserved', payload: { observedAtMs: 500, phase: 'stopped' }, importance: 'essential' } as const
    expect(execution.enqueue(terminal, bytes(terminal), true)).toBeDefined()
    expected.push(terminal)
    const flush = transport.flush(1000)
    await vi.advanceTimersByTimeAsync(500)
    expect(await flush).toBe(true)
    for (const event of ['inputStateChanged', 'renderExecutionObserved', 'traceProducerDrainObserved'])
      expect(records.filter(row => row.event === event)).toEqual(expected.filter(row => row.event === event))
    expect(transport.snapshot()).toMatchObject({ batches: 7, outstandingRows: 0, outstandingBytes: 0 })
    for (const producer of [input, browser, execution])
      expect(producer.snapshot()).toMatchObject({ dropped: 0, unknown: 0, qualityDegraded: false })
  })

  it('holds real batch slots through timeout, handles partial/missing dispositions and avoids retries', async () => {
    vi.useFakeTimers()
    const resolvers: Array<(result: RuntimeTraceRecordBatchResult) => void> = []
    const transport = createRuntimeTraceTransport({ writeBatch: () => new Promise(resolve => resolvers.push(resolve)) })
    const sources = Object.entries(TRACE_TRANSPORT_BUDGET.producers).map(([id, quota]) => transport.producer(id, quota))
    for (const producer of sources) {
      for (let i = 0; i < 4; i++)
        producer.enqueue({ event: 'fixture', payload: { sequence: i } }, 50)
    }
    await vi.advanceTimersByTimeAsync(2100)
    expect(transport.snapshot()).toMatchObject({ batches: 4, inFlight: 4, outstandingRows: 16 })
    for (const producer of sources)
      expect(producer.snapshot().ipcTimedOut).toBe(4)
    const flush = transport.flush(100)
    await vi.advanceTimersByTimeAsync(100)
    expect(await flush).toBe(false)
    resolvers.forEach(resolve => resolve({ results: [enqueued, { accepted: false, disposition: 'buffered' }, { accepted: false, disposition: 'queueFull' }] }))
    await vi.advanceTimersByTimeAsync(0)
    expect(await transport.flush()).toBe(true)
    expect(transport.snapshot().batches).toBe(4)
    for (const producer of sources)
      expect(producer.snapshot()).toMatchObject({ enqueued: 1, buffered: 1, queueFull: 1, ackMissing: 1, unknown: 1, qualityDegraded: true })
  })

  it('reserves independent producer capacity, flags over-budget loss and retains a hard fault', async () => {
    vi.useFakeTimers()
    const writeBatch = vi.fn(async ({ records }: { records: RuntimeTraceRecordEventParams[] }) => ({ results: records.map(() => enqueued) }))
    const transport = createRuntimeTraceTransport({ writeBatch })
    const browser = transport.producer('browser', TRACE_TRANSPORT_BUDGET.producers.browser)
    for (let i = 0; i < 32; i++)
      expect(browser.enqueue({ event: 'health', payload: { sequence: i }, importance: 'key' }, 50)).toBeDefined()
    expect(browser.enqueue({ event: 'overflow', payload: {} }, 50)).toBeUndefined()
    const input = transport.producer('input', TRACE_TRANSPORT_BUDGET.producers.input)
    for (let i = 0; i < 64; i++)
      expect(input.enqueue({ event: 'input', payload: { sequence: i } }, 50)).toBeDefined()
    browser.enqueue({ event: 'rendererFailed', payload: {}, importance: 'essential' }, 50, true)
    const flush = transport.flush()
    await vi.advanceTimersByTimeAsync(0)
    expect(await flush).toBe(true)
    expect(browser.snapshot()).toMatchObject({ dropped: 2, droppedEssential: 0, qualityDegraded: true })
    expect(input.snapshot()).toMatchObject({ enqueued: 64, dropped: 0 })
    expect(writeBatch.mock.calls.flatMap(([batch]) => batch.records).some(row => row.event === 'rendererFailed')).toBe(true)
  })
})
