import type { RuntimeTraceRecordEventParams } from '../shared/rpc/runtimeTrace'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { configureRuntimeTraceTransport, recordStreamTrace, runtimeTraceTransport } from './runtime-trace'

const writes = vi.hoisted(() => vi.fn(async ({ records }: { records: RuntimeTraceRecordEventParams[] }) => ({ results: records.map(() => ({ accepted: true, disposition: 'enqueued' as const })) })))
vi.mock('./rpc', () => ({ rpc: { runtimeTrace: { recordBatch: writes } } }))
afterEach(() => {
  vi.useRealTimers()
  vi.clearAllMocks()
})

function configure(profile: 'dev' | 'production' | 'off') {
  configureRuntimeTraceTransport({ profile, events: [], productionContractVersion: 1, budget: { maxInFlight: 4, maxPendingRows: 32, maxPendingBytes: 262144, normalBytesPerMinute: 327680, inputBytesPerMinute: 65536, anomalyBytesPerMinute: 131072 } })
}

describe('stream trace entry points', () => {
  it('captures every dev digital edge and its source clock before objects change, with one batch RPC', async () => {
    vi.useFakeTimers()
    configure('dev')
    const records: RuntimeTraceRecordEventParams[] = []
    for (let i = 0; i < 16; i++) {
      const params = { event: 'gamepadInputChanged', payload: { observedAtMs: i * 4, workerGeneration: 3, pressed: i % 2 === 0, nested: { value: i } } }
      records.push(JSON.parse(JSON.stringify(params)))
      void recordStreamTrace('input', params)
      params.payload.nested.value = 999
    }
    await vi.advanceTimersByTimeAsync(8)
    expect(await runtimeTraceTransport.flush()).toBe(true)
    expect(writes).toHaveBeenCalledExactlyOnceWith({ records })
  })

  it('keeps unknown events and original Rust metadata, projects registered production data and filters confirmed off', async () => {
    configure('production')
    await recordStreamTrace('execution', { event: 'customLifecycle', payload: { observedAtMs: 7, code: 'preserved' } })
    await recordStreamTrace('execution', { event: 'browserPlaybackHealthObserved', payload: { healthSequence: 3, privateText: 'discarded' } })
    const records = writes.mock.calls.flatMap(([batch]) => batch.records)
    expect(records[0]).toEqual({ event: 'customLifecycle', payload: { observedAtMs: 7, code: 'preserved' } })
    expect(records[1]).toEqual({ event: 'browserPlaybackHealthObserved', payload: { healthSequence: 3, productionContractVersion: 1 } })
    configure('off')
    await recordStreamTrace('input', { event: 'gamepadInputChanged', payload: {} })
    expect(writes).toHaveBeenCalledTimes(2)
  })
})
