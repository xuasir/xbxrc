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
  it('accounts for JSON record volume, synchronous submission and delayed ACK separately', async () => {
    vi.useFakeTimers()
    let at = 10
    vi.spyOn(performance, 'now').mockImplementation(() => at)
    const transport = createRuntimeTraceTransport({ batchDelayMs: 0, writeBatch: ({ records }) => {
      at += 1
      return new Promise(resolve => setTimeout(() => {
        at += 24
        resolve({ results: records.map(() => enqueued) })
      }, 25))
    } })
    const producer = transport.producer('runtimeHost', TRACE_TRANSPORT_BUDGET.producers.runtimeHost)
    const params = { event: 'health', payload: { observedAtMs: 10 } }
    producer.noteConstruction(2)
    const ack = producer.enqueue(params, bytes(params))
    await vi.advanceTimersByTimeAsync(25)
    await ack
    expect(producer.snapshot()).toMatchObject({ submittedBytes: bytes(params), ackWaitMaxMs: 25, constructionCpuTotalMs: 2, constructionCpuMaxMs: 2, batchSendCpuMaxMs: 1 })
  })
  it('retains all 64 input burst / 32 runtimeHost rows, source times, scopes and ordering through delayed IPC and flush', async () => {
    vi.useFakeTimers()
    const records: RuntimeTraceRecordEventParams[] = []
    const transport = createRuntimeTraceTransport({ writeBatch: ({ records: batch }) => new Promise((resolve) => {
      setTimeout(() => {
        records.push(...batch)
        resolve({ results: batch.map(() => enqueued) })
      }, 25)
    }) })
    const runtimeHost = transport.producer('runtimeHost', TRACE_TRANSPORT_BUDGET.producers.runtimeHost)
    const input = transport.producer('input', TRACE_TRANSPORT_BUDGET.producers.input)
    const execution = transport.producer('execution', TRACE_TRANSPORT_BUDGET.producers.execution)
    const expected: RuntimeTraceRecordEventParams[] = []
    for (const [producer, count, event] of [[runtimeHost, 32, 'renderExecutionObserved'], [input, 64, 'inputStateChanged']] as const) {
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
    for (const producer of [input, runtimeHost, execution])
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
    expect(transport.snapshot()).toMatchObject({ batches: 3, inFlight: 3, outstandingRows: 12 })
    for (const producer of sources)
      expect(producer.snapshot().ipcTimedOut).toBe(4)
    const flush = transport.flush(100)
    await vi.advanceTimersByTimeAsync(100)
    expect(await flush).toBe(false)
    resolvers.forEach(resolve => resolve({ results: [enqueued, { accepted: false, disposition: 'buffered' }, { accepted: false, disposition: 'queueFull' }] }))
    await vi.advanceTimersByTimeAsync(0)
    expect(await transport.flush()).toBe(true)
    expect(transport.snapshot().batches).toBe(3)
    for (const producer of sources)
      expect(producer.snapshot()).toMatchObject({ enqueued: 1, buffered: 1, queueFull: 1, ackMissing: 1, unknown: 1, qualityDegraded: true })
  })

  it('reserves independent producer capacity, flags over-budget loss and retains a hard fault', async () => {
    vi.useFakeTimers()
    const writeBatch = vi.fn(async ({ records }: { records: RuntimeTraceRecordEventParams[] }) => ({ results: records.map(() => enqueued) }))
    const transport = createRuntimeTraceTransport({ writeBatch })
    const runtimeHost = transport.producer('runtimeHost', TRACE_TRANSPORT_BUDGET.producers.runtimeHost)
    for (let i = 0; i < 32; i++)
      expect(runtimeHost.enqueue({ event: 'health', payload: { sequence: i }, importance: 'key' }, 50)).toBeDefined()
    expect(runtimeHost.enqueue({ event: 'overflow', payload: {} }, 50)).toBeUndefined()
    const input = transport.producer('input', TRACE_TRANSPORT_BUDGET.producers.input)
    for (let i = 0; i < 64; i++)
      expect(input.enqueue({ event: 'input', payload: { sequence: i } }, 50)).toBeDefined()
    runtimeHost.enqueue({ event: 'rendererFailed', payload: {}, importance: 'essential' }, 50, true)
    const flush = transport.flush()
    await vi.advanceTimersByTimeAsync(0)
    expect(await flush).toBe(true)
    expect(runtimeHost.snapshot()).toMatchObject({ dropped: 2, droppedEssential: 0, qualityDegraded: true })
    expect(input.snapshot()).toMatchObject({ enqueued: 64, dropped: 0 })
    expect(writeBatch.mock.calls.flatMap(([batch]) => batch.records).some(row => row.event === 'rendererFailed')).toBe(true)
  })
})
