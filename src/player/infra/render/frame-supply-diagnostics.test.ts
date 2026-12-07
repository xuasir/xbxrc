import { afterEach, describe, expect, it, vi } from 'vitest'
import { FrameSupplyDiagnostics } from './frame-supply-diagnostics'

afterEach(() => vi.unstubAllGlobals())

describe('bounded frame supply anomaly evidence', () => {
  it('keeps the first tuple and the strongest same-window frame with its own ACK', () => {
    vi.stubGlobal('PerformanceObserver', undefined)
    const diagnostics = new FrameSupplyDiagnostics()
    const frame = (sequence: number, atMs: number, severityMs: number) => ({ sequence, atMs, severityMs, startup: false, reasons: ['readWait'], times: [0, severityMs, severityMs, severityMs, severityMs, 0, 0] })
    diagnostics.record(frame(1, 100, 35))
    diagnostics.record(frame(2, 300, 200))
    diagnostics.record(frame(3, 400, 40))
    diagnostics.ackSent(2, 500)
    diagnostics.ackReceived(2, 501)
    expect(diagnostics.snapshot(1099)).toMatchObject({ count: 3, suppressed: 2, samples: [{ sequence: 1 }], peaks: [{ sequence: 2, severityMs: 200, windowStartMs: 100, windowEndMs: 1100, closed: false, times: [0, 200, 200, 200, 200, 500, 501] }] })
    diagnostics.record(frame(4, 1101, 36))
    const snapshot = diagnostics.snapshot(1101)
    expect(snapshot.peaks).toMatchObject([{ sequence: 2, closed: true }, { sequence: 4, closed: false }])
    snapshot.peaks![0]!.times[0] = -1
    expect(diagnostics.snapshot(1101).peaks![0]!.times[0]).toBe(0)
    diagnostics.dispose()
    diagnostics.record(frame(5, 3000, 300))
    expect(diagnostics.snapshot().count).toBe(4)
  })

  it('limits anomaly tuples while retaining same-sequence ACK facts', () => {
    vi.stubGlobal('PerformanceObserver', undefined)
    const diagnostics = new FrameSupplyDiagnostics()
    for (let sequence = 1; sequence <= 1000; sequence++)
      diagnostics.record({ sequence, atMs: sequence * 10, startup: false, reasons: ['receiveGap'], times: [1, 2, 3, 4, 5, 0, 0] })
    const snapshot = diagnostics.snapshot()
    expect(snapshot.count).toBe(1000)
    expect(snapshot.suppressed).toBe(990)
    expect(snapshot.samples).toHaveLength(4)
    expect(snapshot.peaks).toHaveLength(4)
    const sequence = snapshot.samples.at(-1)!.sequence
    diagnostics.ackSent(sequence, 6)
    diagnostics.ackReceived(sequence, 7)
    expect(diagnostics.snapshot().samples.at(-1)!.times).toEqual([1, 2, 3, 4, 5, 6, 7])
    snapshot.samples[0]!.times[0] = -1
    expect(diagnostics.snapshot().samples[0]!.times[0]).toBe(1)
    diagnostics.dispose()
    expect(diagnostics.snapshot().taskState).toBe('stopped')
  })

  it('correlates delayed longtask observations and disconnects on release', () => {
    let receive!: (list: { getEntries: () => Array<{ startTime: number, duration: number }> }) => void
    const disconnect = vi.fn()
    vi.stubGlobal('PerformanceObserver', class {
      static supportedEntryTypes = ['longtask']
      constructor(callback: typeof receive) { receive = callback }
      observe() {}
      disconnect = disconnect
    })
    const diagnostics = new FrameSupplyDiagnostics()
    diagnostics.record({ sequence: 1, atMs: 100, startup: false, reasons: ['transfer'], times: [] })
    receive({ getEntries: () => [{ startTime: 30, duration: 65 }] })
    expect(diagnostics.snapshot()).toMatchObject({ taskState: 'observing', samples: [{ longTasks: [{ atMs: 30, durationMs: 65 }] }] })
    diagnostics.dispose()
    expect(disconnect).toHaveBeenCalledOnce()
    receive({ getEntries: () => [{ startTime: 40, duration: 65 }] })
    expect(diagnostics.snapshot().samples[0]!.longTasks).toEqual([])
  })
})
