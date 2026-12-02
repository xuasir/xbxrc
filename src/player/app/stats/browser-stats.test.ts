import type { BrowserWebRtcStatsSample } from '../../domain/stats'
import { describe, expect, it } from 'vitest'
import { BrowserStatsProjection, resolveBrowserStatsFallback, resolveBrowserVideoProgressDiagnostic } from './browser-stats'

function sample(at: number, elapsed: number, received: number, lost: number, decoded: number): BrowserWebRtcStatsSample {
  return { sampledAtMs: at, connectionState: 'connected', inboundVideo: { id: 'video', framesPerSecond: 30, packetsReceived: received, packetsLost: lost, jitter: 0.01 }, delta: { elapsedMs: elapsed, packetsReceivedDelta: received, packetsLostDelta: lost, framesReceivedDelta: received, framesDecodedDelta: decoded } }
}

describe('shared browser observation windows', () => {
  it('clips counters and means consistently at fractional 3s/5s/15s boundaries', () => {
    const projection = new BrowserStatsProjection()
    for (let at = 250; at <= 4000; at += 250) projection.observe(sample(at, 250, 6.25, 6.25, 2.5))
    for (let at = 4250; at < 6000; at += 250) projection.observe(sample(at, 250, 12.5, 0, 15))
    const stats = projection.observe(sample(6000, 250, 12.5, 0, 15))
    expect(stats.browserStatsWindows?.short.lossAvg).toBeCloseTo(1 / 6)
    expect(stats.browserStatsWindows?.long.lossAvg).toBeCloseTo(1 / 3)
    expect(stats.browserStatsWindows?.short.decodeFpsAvg).toBeCloseTo(130 / 3)
    expect(stats.browserStatsWindows?.short.durationMs).toBe(3000)
    expect(stats.browserStatsWindows?.long.durationMs).toBe(6000)
    expect(stats.networkPacketLossRatio).toBeCloseTo(0.3)
    expect(stats.pl).toBe('75 (30.00%)')
    expect(stats.inboundVideoFps).toBe(50)
    expect(stats.decodeFps).toBe(60)
    expect(stats.fps).toBe(30)
  })

  it('keeps presentation/renderer generations separate and resets RTT on a candidate switch', () => {
    const projection = new BrowserStatsProjection()
    const old = { ...sample(1000, 1000, 100, 10, 30), selectedCandidatePair: { id: 'old', currentRoundTripTime: 1.5 } }
    projection.observe(old, { videoGeneration: 1, rendererGeneration: 1, presentAgeMs: 2000, rendererSubmitFps: 5 })
    const current = { ...sample(2000, 1000, 100, 0, 30), selectedCandidatePair: { id: 'new', currentRoundTripTime: 0.02 } }
    const stats = projection.observe(current, { videoGeneration: 2, rendererGeneration: 2, presentAgeMs: 20, rendererSubmitFps: 30 })
    expect(stats.browserStatsWindows?.short.presentAgeMsAvg).toBe(20)
    expect(stats.browserStatsWindows?.short.rendererSubmitFpsAvg).toBe(30)
    expect(stats.browserStatsWindows?.short.rendererCoverageMs).toBe(1000)
    expect(stats.browserStatsWindows?.short.rttMsAvg).toBe(20)
    expect(stats.browserStatsWindows?.short.rttCoverageMs).toBe(1000)
    expect(stats.browserStatsWindows?.short.lossAvg).toBe(0)
    expect(stats.browserStatsWindows?.short.lossCoverageMs).toBe(1000)
  })

  it('excludes a slow or missing interval from continuous evidence', () => {
    const projection = new BrowserStatsProjection()
    projection.observe(sample(1000, 1000, 100, 0, 30))
    const gap = projection.observe(sample(3500, 2500, 250, 0, 75))
    expect(gap.browserStatsWindows?.short.durationMs).toBe(0)
    const slow = projection.observe({ ...sample(4000, 500, 50, 0, 15), collectionDurationMs: 1500 })
    expect(slow.browserStatsWindows?.short.durationMs).toBe(0)
    const fresh = projection.observe(sample(4250, 250, 25, 0, 7.5))
    expect(fresh.browserStatsWindows?.short.decodeCoverageMs).toBe(250)
  })

  it('retains the selected transport identity and loss coverage while pair details disappear', () => {
    const projection = new BrowserStatsProjection()
    const first = { ...sample(1000, 1000, 100, 10, 30), transport: { id: 'transport', selectedCandidatePairId: 'path' }, selectedCandidatePair: { id: 'path', currentRoundTripTime: 0.02 } }
    projection.observe(first)
    const missing = projection.observe({ ...sample(2000, 1000, 100, 20, 30), transport: first.transport })
    expect(missing.statsCandidatePairId).toBe('path')
    expect(missing.networkRttMs).toBeUndefined()
    expect(missing.rtt).toBeUndefined()
    expect(missing.browserStatsWindows?.short.lossCoverageMs).toBe(2000)
    expect(missing.browserStatsWindows?.short.rttCoverageMs).toBe(1000)
    const restored = projection.observe({ ...first, ...sample(3000, 1000, 100, 0, 30) })
    expect(restored.statsCandidatePairId).toBe('path')
    expect(restored.browserStatsWindows?.short.lossCoverageMs).toBe(3000)
    expect(restored.browserStatsWindows?.short.lossAvg).toBeCloseTo(30 / 330)
    expect(restored.browserStatsWindows?.short.rttCoverageMs).toBe(2000)
  })

  it('isolates old pair details and network windows after the transport selects a new path', () => {
    const projection = new BrowserStatsProjection()
    const oldPair = { id: 'old', currentRoundTripTime: 1.5, localCandidate: { id: 'local', candidateType: 'relay' } }
    projection.observe({ ...sample(1000, 1000, 100, 10, 30), transport: { id: 'transport', selectedCandidatePairId: 'old' }, selectedCandidatePair: oldPair })
    const current = { ...sample(2000, 1000, 100, 0, 30), transport: { id: 'transport', selectedCandidatePairId: 'new' }, selectedCandidatePair: oldPair }
    const stats = projection.observe(current)
    expect(stats.statsCandidatePairId).toBe('new')
    expect(stats.networkRttMs).toBeUndefined()
    expect(stats.transportPath).toBeUndefined()
    expect(resolveBrowserStatsFallback(current).rtt).toBeUndefined()
    expect(stats.browserStatsWindows?.short.rttCoverageMs).toBe(0)
    expect(stats.browserStatsWindows?.short.lossCoverageMs).toBe(1000)
    expect(stats.browserStatsWindows?.short.lossAvg).toBe(0)
    const matched = projection.observe({ ...current, sampledAtMs: 3000, selectedCandidatePair: { id: 'new', currentRoundTripTime: 0.02 } })
    expect(matched.browserStatsWindows?.short.rttMsAvg).toBe(20)
    expect(matched.browserStatsWindows?.short.rttCoverageMs).toBe(1000)
    expect(matched.browserStatsWindows?.short.lossCoverageMs).toBe(2000)
  })

  it('keeps total bytes and bitrate on the transport through missing pair details', () => {
    const projection = new BrowserStatsProjection()
    const make = (at: number, withPair: boolean): BrowserWebRtcStatsSample => ({
      ...sample(at, 1000, 100, 0, 30),
      inboundVideo: { id: 'video', bytesReceived: at * 10 },
      delta: { elapsedMs: 1000, bytesReceivedDelta: 10000 },
      transport: { id: 'transport', selectedCandidatePairId: 'path', bytesReceived: at * 100 },
      selectedCandidatePair: withPair ? { id: 'path', bytesReceived: at * 90 } : undefined,
    })
    projection.observe(make(1000, true))
    for (const row of [make(2000, false), make(3000, true)]) {
      const stats = projection.observe(row)
      expect(stats.inboundBytesTotal).toBe(row.transport?.bytesReceived)
      expect(stats.inboundVideoBytesTotal).toBe(row.inboundVideo?.bytesReceived)
      expect(stats.inboundBitrateKbps).toBe(800)
      expect(stats.inboundVideoBitrateKbps).toBe(80)
    }
  })

  it('supports pair-only samples and starts a new rate baseline when the counter source changes', () => {
    const projection = new BrowserStatsProjection()
    const pairOnly = (at: number): BrowserWebRtcStatsSample => ({ ...sample(at, 1000, 100, 0, 30), selectedCandidatePair: { id: 'path', bytesReceived: at * 100 } })
    projection.observe(pairOnly(1000))
    expect(projection.observe(pairOnly(2000)).inboundBitrateKbps).toBe(800)
    const transport = { ...pairOnly(3000), transport: { id: 'transport', bytesReceived: 500000 } }
    expect(projection.observe(transport).inboundBitrateKbps).toBeUndefined()
    expect(projection.observe({ ...transport, sampledAtMs: 4000, transport: { id: 'transport', bytesReceived: 600000 } }).inboundBitrateKbps).toBe(800)
    expect(projection.observe(pairOnly(5000)).inboundBitrateKbps).toBeUndefined()
  })

  it.each([
    { name: 'transport change', transport: { id: 'other', bytesReceived: 200000 } },
    { name: 'counter reset', transport: { id: 'transport', bytesReceived: 1 } },
    { name: 'peer change', transport: { id: 'transport', bytesReceived: 200000 }, peerGeneration: 2 },
    { name: 'delta reset', transport: { id: 'transport', bytesReceived: 200000 }, deltaResetReason: 'videoIdentityChanged' },
  ])('starts a new bitrate baseline on $name', (override) => {
    const projection = new BrowserStatsProjection()
    const first = { ...sample(1000, 1000, 100, 0, 30), peerGeneration: 1, transport: { id: 'transport', bytesReceived: 100000 } }
    projection.observe(first)
    expect(projection.observe({ ...first, sampledAtMs: 2000, ...override }).inboundBitrateKbps).toBeUndefined()
  })

  it('keeps total bytes unknown when only video bytes or incomplete transport counters are available', () => {
    const projection = new BrowserStatsProjection()
    const videoOnly = { ...sample(1000, 1000, 100, 0, 30), inboundVideo: { id: 'video', bytesReceived: 90000 } }
    expect(projection.observe(videoOnly).inboundBytesTotal).toBeUndefined()
    const missing = projection.observe({ ...videoOnly, sampledAtMs: 2000, transport: { id: 'transport' }, selectedCandidatePair: { id: 'path', bytesReceived: 100000 } })
    expect(missing.inboundBytesTotal).toBeUndefined()
    expect(missing.inboundVideoBytesTotal).toBe(90000)
  })
})

describe('browser video supply diagnostic', () => {
  function progress(packets: number, rtx: number, frames: number, decoded: number): BrowserWebRtcStatsSample {
    return { ...sample(1000, 250, packets, 0, decoded), delta: { elapsedMs: 250, packetsReceivedDelta: packets, retransmittedPacketsReceivedDelta: rtx, framesReceivedDelta: frames, framesDecodedDelta: decoded } }
  }

  it('identifies RTX-only repair with zero complete frames and decode', () => {
    expect(resolveBrowserVideoProgressDiagnostic(progress(180, 180, 0, 0))).toEqual({
      state: 'retransmission-only-without-complete-frames',
      elapsedMs: 250,
      packetsReceivedDelta: 180,
      retransmittedPacketsReceivedDelta: 180,
      nonRetransmittedPacketsDelta: 0,
      framesReceivedDelta: 0,
      framesDecodedDelta: 0,
    })
  })

  it.each([
    { packets: 5, rtx: 2, frames: 0, decoded: 0, state: 'video-packets-without-complete-frames' },
    { packets: 5, rtx: 2, frames: 1, decoded: 0, state: 'complete-frames-without-decode' },
    { packets: 5, rtx: 5, frames: 1, decoded: 1, state: 'decoded-progress' },
    { packets: 0, rtx: 0, frames: 0, decoded: 1, state: 'decoded-progress' },
    { packets: 0, rtx: 0, frames: 0, decoded: 0, state: 'video-packet-idle' },
  ])('distinguishes $state from joint counter evidence', ({ packets, rtx, frames, decoded, state }) => {
    expect(resolveBrowserVideoProgressDiagnostic(progress(packets, rtx, frames, decoded)).state).toBe(state)
  })

  it('qualifies missing, reset, slow and inconsistent evidence as unknown', () => {
    const valid = progress(5, 5, 0, 0)
    const invalid: (BrowserWebRtcStatsSample | null)[] = [
      null,
      { ...valid, inboundVideo: undefined },
      { ...valid, deltaResetReason: 'counterReset' },
      { ...valid, delta: undefined },
      { ...valid, delta: { ...valid.delta, retransmittedPacketsReceivedDelta: undefined } },
      { ...valid, delta: { ...valid.delta, framesDecodedDelta: undefined } },
      { ...valid, delta: { ...valid.delta, elapsedMs: 0 } },
      { ...valid, delta: { ...valid.delta, elapsedMs: 1001 } },
      { ...valid, collectionDurationMs: 1001 },
      { ...valid, delta: { ...valid.delta, framesReceivedDelta: -1 } },
      { ...valid, delta: { ...valid.delta, framesDecodedDelta: Number.NaN } },
      progress(5, 6, 0, 0),
    ]
    for (const row of invalid)
      expect(resolveBrowserVideoProgressDiagnostic(row)).toEqual({ state: 'unknown' })
  })
})
