import type { BrowserWebRtcStatsSample } from '../../domain/stats'
import { describe, expect, it } from 'vitest'
import { BrowserReceiveArrivalProjection } from './browser-arrival'

function sample(at: number, video = 100, audio = 10, packets = 120, bytes = 10000, sent = 1000): BrowserWebRtcStatsSample {
  return {
    sampledAtMs: at,
    peerGeneration: 1,
    connectionState: 'connected',
    collectionDurationMs: 1,
    inboundVideo: { id: 'video', ssrc: 1, packetsReceived: video, lastPacketReceivedTimestamp: performance.timeOrigin + 900 },
    inboundAudio: { id: 'audio', ssrc: 2, packetsReceived: audio, lastPacketReceivedTimestamp: performance.timeOrigin + 920 },
    transport: { id: 'transport', selectedCandidatePairId: 'pair', selectedCandidatePairChanges: 0, packetsReceived: packets, bytesReceived: bytes, bytesSent: sent },
    selectedCandidatePair: { id: 'pair', packetsReceived: packets, bytesReceived: bytes, bytesSent: sent, lastPacketReceivedTimestamp: performance.timeOrigin + 950 },
  }
}

describe('browser receive arrival evidence', () => {
  it('retains video, audio and total ingress idle bounds with continuing egress and then clears them on recovery', () => {
    const projection = new BrowserReceiveArrivalProjection()
    expect(projection.observe(sample(1000))).toMatchObject({ state: 'unknown', resetReason: 'initial' })
    expect(projection.observe(sample(1250, 100, 13, 127, 10693, 1403))).toMatchObject({ state: 'video-idle', elapsedMs: 250, videoPacketsDelta: 0, audioPacketsDelta: 3, inboundPacketsDelta: 7, inboundBytesDelta: 693, outboundBytesDelta: 403, videoIdleMs: 250, audioIdleMs: 0, inboundIdleMs: 0 })
    expect(projection.observe(sample(1500, 100, 13, 127, 10693, 1794))).toMatchObject({ state: 'transport-idle', videoIdleMs: 500, audioIdleMs: 250, inboundIdleMs: 250, videoPacketAgeMs: 600, audioPacketAgeMs: 580, pairPacketAgeMs: 550, outboundBytesDelta: 391 })
    expect(projection.observe(sample(1750, 630, 47, 722, 628944, 4001))).toMatchObject({ state: 'receiving', videoPacketsDelta: 530, audioPacketsDelta: 34, inboundPacketsDelta: 595, inboundBytesDelta: 618251, outboundBytesDelta: 2207, videoIdleMs: 0, audioIdleMs: 0, inboundIdleMs: 0 })
  })

  it.each(['peer', 'video', 'audio', 'pair', 'transport', 'pairChanges'] as const)('resets all deltas and idle bounds on %s identity changes', (kind) => {
    const projection = new BrowserReceiveArrivalProjection()
    projection.observe(sample(1000))
    projection.observe(sample(1250))
    const next = sample(1500)
    if (kind === 'peer')
      next.peerGeneration = 2
    if (kind === 'video')
      next.inboundVideo!.ssrc = 3
    if (kind === 'audio')
      next.inboundAudio!.id = 'audio-new'
    if (kind === 'pair')
      next.transport!.selectedCandidatePairId = next.selectedCandidatePair!.id = 'pair-new'
    if (kind === 'transport')
      next.transport!.id = 'transport-new'
    if (kind === 'pairChanges')
      next.transport!.selectedCandidatePairChanges = 2
    expect(projection.observe(next)).toMatchObject({ state: 'unknown', resetReason: 'generationReset' })
    expect(projection.observe({ ...next, sampledAtMs: 1750 })).toMatchObject({ videoIdleMs: 250, audioIdleMs: 250, inboundIdleMs: 250 })
  })

  it('keeps absent counters unknown, uses candidate-pair fallback and clears a counter rollback', () => {
    const projection = new BrowserReceiveArrivalProjection()
    const a = sample(1000)
    delete a.transport
    projection.observe(a)
    const b = sample(1250)
    delete b.transport
    delete b.inboundAudio!.packetsReceived
    const missing = projection.observe(b)
    expect(missing).toMatchObject({ transportSource: 'candidate-pair', state: 'transport-idle', audioIdleMs: undefined, videoIdleMs: 250 })
    expect(missing.audioPacketsDelta).toBeUndefined()
    const c = { ...b, sampledAtMs: 1500, selectedCandidatePair: { ...b.selectedCandidatePair!, bytesReceived: 1 } }
    const reset = projection.observe(c)
    expect(reset).toMatchObject({ state: 'unknown', resetReason: 'counterReset' })
    expect(reset.videoPacketsDelta).toBeUndefined()
  })

  it('qualifies collection gaps, missing identities and packet timestamp epochs', () => {
    const projection = new BrowserReceiveArrivalProjection()
    projection.observe(sample(1000))
    const bad = sample(2250)
    bad.inboundVideo!.lastPacketReceivedTimestamp = 10
    bad.inboundAudio!.lastPacketReceivedTimestamp = performance.timeOrigin + 5000
    bad.selectedCandidatePair!.lastPacketReceivedTimestamp = Number.NaN
    expect(projection.observe(bad)).toMatchObject({ resetReason: 'samplingGap', videoPacketAgeMs: undefined, audioPacketAgeMs: undefined, pairPacketAgeMs: undefined })
    expect(projection.observe({ ...bad, sampledAtMs: 2500, collectionDurationMs: 1001 })).toMatchObject({ resetReason: 'samplingGap' })
    expect(projection.observe({ ...bad, sampledAtMs: 2750, peerGeneration: undefined })).toMatchObject({ resetReason: 'missingIdentity' })
  })
})
