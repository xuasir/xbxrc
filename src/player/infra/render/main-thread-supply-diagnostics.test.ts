import type { FrameSupplyDiagnosticsObservation } from '../../domain/media'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { MainThreadSupplyDiagnostics } from './main-thread-supply-diagnostics'

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

function fixture(observeFailure = false) {
  vi.spyOn(performance, 'now').mockReturnValue(0)
  let receive!: (list: { getEntries: () => Array<{ startTime: number, duration: number }> }) => void
  const disconnect = vi.fn()
  vi.stubGlobal('PerformanceObserver', class {
    static supportedEntryTypes = ['longtask']
    constructor(callback: typeof receive) { receive = callback }
    observe() {
      if (observeFailure)
        throw new Error('observe')
    }

    disconnect = disconnect
  })
  const diagnostics = new MainThreadSupplyDiagnostics()
  const epoch = performance.timeOrigin
  const input: FrameSupplyDiagnosticsObservation = { count: 1, suppressed: 0, taskState: 'unavailable', samples: [{ sequence: 1, atMs: 201, startup: false, reasons: ['readWait'], times: [epoch, epoch + 200, epoch + 200, epoch + 201], longTasks: [] }] }
  const sample = (main = true) => diagnostics.decorate(input, main, epoch + 250).samples[0]!.mainThread!
  return { diagnostics, epoch, receive: (entries: Array<{ startTime: number, duration: number }>) => receive({ getEntries: () => entries }), disconnect, sample }
}

describe('bounded Main dispatch and longtask evidence', () => {
  it('distinguishes delayed Main delivery from responsive dispatch during the same 200ms read', () => {
    const f = fixture()
    f.diagnostics.record({ atMs: f.epoch + 20, uncertaintyMs: 2 }, f.epoch + 200)
    expect(f.sample()).toMatchObject({ readerScope: 'main-thread', dispatchSamples: 1, dispatchMaxMs: 180, dispatchLowerBoundMs: 178, uncertaintyMs: 2, longTaskCount: 0 })
    f.diagnostics.reset(f.epoch)
    for (const at of [20, 120])
      f.diagnostics.record({ atMs: f.epoch + at, uncertaintyMs: 2 }, f.epoch + at + 1)
    expect(f.sample()).toMatchObject({ dispatchSamples: 2, dispatchMaxMs: 1, dispatchLowerBoundMs: 0 })
    f.diagnostics.dispose()
  })

  it('joins late longtask callbacks to Main read epochs and qualifies worker-direct', () => {
    const f = fixture()
    expect(f.sample().longTaskCount).toBe(0)
    f.receive([{ startTime: 10, duration: 180 }, { startTime: 190, duration: 80 }, { startTime: 500, duration: 60 }])
    expect(f.sample()).toMatchObject({ taskState: 'observing', longTaskCount: 2, longTaskOverlapMs: 190, longTasks: [{ atMs: f.epoch + 10, durationMs: 180 }, { atMs: f.epoch + 190, durationMs: 80 }] })
    expect(f.sample(false)).toMatchObject({ readerScope: 'worker', dispatchSamples: 0, longTaskCount: 0, longTasks: [] })
    f.diagnostics.dispose()
    f.receive([{ startTime: 20, duration: 100 }])
    expect(f.sample()).toMatchObject({ taskState: 'stopped', longTaskCount: 2 })
    expect(f.disconnect).toHaveBeenCalledOnce()
  })

  it('bounds buffers and rejects delayed tasks from a retired generation', () => {
    const f = fixture()
    for (let i = 0; i < 100; i++)
      f.diagnostics.record({ atMs: f.epoch + 100, uncertaintyMs: 2 }, f.epoch + 200)
    f.diagnostics.record(undefined, f.epoch + 200)
    f.diagnostics.record({ atMs: f.epoch + 500, uncertaintyMs: 2 }, f.epoch + 200)
    f.receive(Array.from({ length: 30 }, (_, i) => ({ startTime: i, duration: 50 })))
    expect(f.sample()).toMatchObject({ dispatchSamples: 64, longTaskCount: 16 })
    expect(f.sample().longTasks).toHaveLength(2)
    f.diagnostics.reset(f.epoch + 300)
    f.receive([{ startTime: 10, duration: 180 }])
    expect(f.sample()).toMatchObject({ dispatchSamples: 0, longTaskCount: 0 })
    f.diagnostics.dispose()
  })

  it('retains unsupported and failed observer capability states', () => {
    const f = fixture(true)
    expect(f.sample().taskState).toBe('failed')
    expect(f.disconnect).toHaveBeenCalledOnce()
    vi.stubGlobal('PerformanceObserver', undefined)
    const unavailable = new MainThreadSupplyDiagnostics()
    expect(unavailable.decorate({ count: 0, suppressed: 0, taskState: 'unavailable', samples: [] }, true, 0).samples).toEqual([])
    unavailable.dispose()
  })
})
