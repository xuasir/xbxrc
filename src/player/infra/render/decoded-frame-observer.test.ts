import { afterEach, describe, expect, it, vi } from 'vitest'
import { DecodedFrameObserver } from './decoded-frame-observer'

afterEach(() => vi.restoreAllMocks())
describe('decoded frame freshness', () => {
  it('observes timestamp regressions and duplicates between snapshots while keeping frame delivery and generation ownership', () => {
    let at = 0
    vi.spyOn(performance, 'now').mockImplementation(() => ++at)
    const observer = new DecodedFrameObserver()
    const consume = vi.fn()
    for (const timestamp of [100000, 116667, 100000, 133334, 133334, 150001])
      observer.accept({ timestamp, duration: 16667, format: 'NV12', close: vi.fn() } as unknown as VideoFrame, consume)
    expect(consume).toHaveBeenCalledTimes(6)
    const order = observer.snapshot().timestampOrder!
    expect(order).toMatchObject({ checked: 6, duplicates: 1, regressions: 1, maxRegressionUs: 16667, lastRegression: [3, 116667, 100000] })
    order.lastRegression![2] = 0
    expect(observer.snapshot().timestampOrder!.lastRegression![2]).toBe(100000)
    expect(new DecodedFrameObserver().snapshot().timestampOrder).toEqual({ checked: 0, duplicates: 0, regressions: 0, lastRegression: undefined })
    observer.dispose()
  })

  it('selects this frame read peak independently from the previous frame ACK delay', () => {
    let at = 0
    vi.spyOn(performance, 'now').mockImplementation(() => at)
    const observer = new DecodedFrameObserver()
    const epoch = performance.timeOrigin
    const probe = observer.clock.probe(epoch)!
    observer.clock.accept({ type: 'clock', id: probe.id, receivedAtEpochMs: epoch, sentAtEpochMs: epoch }, epoch)
    for (const [sequence, receive, readWait] of [[1, 35, 35], [2, 235, 200], [3, 270, 35]]) {
      at = receive!
      observer.accept({ timestamp: sequence! * 16667, duration: 16667, close: vi.fn() } as unknown as VideoFrame, () => {}, { sequence: sequence!, readStartedAtEpochMs: epoch + receive! - readWait!, readFinishedAtEpochMs: epoch + receive!, sentAtEpochMs: epoch + receive!, readCount: sequence!, sentCount: sequence!, overwriteCount: 0, ackCount: sequence! - 1, lastAckSequence: sequence! - 1, lastAckReceivedAtEpochMs: epoch + receive!, lastAckRoundTripMs: sequence === 3 ? 800 : 1 })
    }
    expect(observer.snapshot().diagnostics).toMatchObject({ samples: [{ sequence: 1 }], peaks: [{ sequence: 2, severityMs: 200 }] })
    observer.dispose()
  })

  it('releases delayed source content when local transfer is fresh and keeps source-age attribution', () => {
    let at = 1000
    vi.spyOn(performance, 'now').mockImplementation(() => at)
    const observer = new DecodedFrameObserver()
    const consume = vi.fn()
    for (let i = 0; i < 12; i++) {
      at = 1000 + i * 1000 / 60
      observer.accept({ timestamp: i * 16667, duration: 16667, format: 'NV12', close: vi.fn() } as unknown as VideoFrame, consume)
    }
    at = 1400
    observer.accept({ timestamp: 12 * 16667, duration: 16667, format: 'NV12', close: vi.fn() } as unknown as VideoFrame, consume)
    at = 1401
    const close = vi.fn()
    observer.accept({ timestamp: 13 * 16667, duration: 16667, format: 'NV12', close } as unknown as VideoFrame, consume)
    expect(consume).toHaveBeenCalledTimes(13)
    expect(close).toHaveBeenCalledTimes(1)
    expect(observer.snapshot()).toMatchObject({ staleFrameDropCount: 1, mediaAgeDropCount: 1, budgetQualification: { source: 'timestamp', qualified: true }, mediaAge: { state: 'relative', catchup: true, lowerBoundMs: expect.closeTo(184.3, 1) } })
    for (let i = 14; i < 40; i++) {
      at = 1401 + (i - 13) * 1000 / 60
      observer.accept({ timestamp: i * 16667, duration: 16667, format: 'NV12', close: vi.fn() } as unknown as VideoFrame, consume)
    }
    expect(observer.snapshot().mediaAgeDropCount).toBe(1)
    observer.dispose()
  })
})
