import type { BrowserWebRtcStatsSample } from '../../domain/stats'
import { describe, expect, it } from 'vitest'
import { AudioRecoveryWindow, buildAudioStatsDelta, summarizeAudioStats } from './audio-stats'

function sample(at: number, offset = 0): BrowserWebRtcStatsSample {
  return {
    sampledAtMs: at,
    peerGeneration: 1,
    connectionState: 'connected',
    inboundVideo: { id: 'video', estimatedPlayoutTimestamp: 1005 },
    inboundAudio: { id: 'audio', ssrc: 1, packetsReceived: 100 + offset, bytesReceived: 1000 + offset * 10, totalSamplesReceived: 100000 + offset * 480, concealedSamples: 1000 + offset * 4.8, jitterBufferEmittedCount: 100000 + offset * 480, jitterBufferDelay: 100 + offset * 9.6, insertedSamplesForDeceleration: 5 + offset, removedSamplesForAcceleration: 2 + offset, estimatedPlayoutTimestamp: 1007, audioLevel: 0 },
  }
}

describe('audio statistics coverage', () => {
  it('separates actual, target and minimum buffering on the same emitted-sample coverage', () => {
    const before = sample(1000)
    const after = sample(2000, 100)
    Object.assign(before.inboundAudio!, { jitterBufferTargetDelay: 1000, jitterBufferMinimumDelay: 500 })
    Object.assign(after.inboundAudio!, { jitterBufferDelay: 13060, jitterBufferTargetDelay: 13480, jitterBufferMinimumDelay: 12020, insertedSamplesForDeceleration: 5 })
    Object.assign(after, buildAudioStatsDelta(before, after))
    expect(summarizeAudioStats(after)).toMatchObject({ coverageMs: 1000, jitterBufferMs: 270, jitterBufferTargetMs: 260, jitterBufferMinimumMs: 240, insertedSamplesDelta: 0, removedSamplesDelta: 100 })
  })

  it('measures buffering, concealment, compensation and comparable A/V estimates', () => {
    const before = sample(1000)
    const after = sample(2000, 100)
    Object.assign(after, buildAudioStatsDelta(before, after))
    expect(summarizeAudioStats(after)).toMatchObject({
      supported: true,
      coverageMs: 1000,
      samplesPerSecond: 48000,
      jitterBufferMs: 20,
      concealedRatio: 0.01,
      insertedSamplesDelta: 100,
      removedSamplesDelta: 100,
      playoutEstimateState: 'available',
      playoutDeltaMs: 2,
    })
  })

  it('resets audio identities and regressions independently from the video stream', () => {
    const before = sample(1000)
    const after = sample(2000, 100)
    after.inboundVideo = { id: 'new-video' }
    expect(buildAudioStatsDelta(before, after).audioDelta?.totalSamplesReceivedDelta).toBe(48000)
    after.inboundAudio!.id = 'new-audio'
    expect(buildAudioStatsDelta(before, after).audioDeltaResetReason).toBe('audioIdentityChanged')
    expect(buildAudioStatsDelta(sample(2000, 100), sample(3000)).audioDeltaResetReason).toBe('audioCounterReset')
  })

  it('keeps missing metrics unknown and records silent supply without an output fault', () => {
    const before = sample(1000)
    const after = sample(2000)
    before.inboundAudio!.jitterBufferDelay = after.inboundAudio!.jitterBufferDelay = undefined
    before.inboundAudio!.concealedSamples = after.inboundAudio!.concealedSamples = undefined
    after.inboundVideo = undefined
    Object.assign(after, buildAudioStatsDelta(before, after))
    expect(summarizeAudioStats(after)).toMatchObject({ supported: true, progressObserved: false, jitterBufferMs: undefined, jitterBufferTargetMs: undefined, jitterBufferMinimumMs: undefined, concealedRatio: undefined, playoutEstimateState: 'unavailable' })
    expect(buildAudioStatsDelta(before, sample(4000)).audioDeltaResetReason).toBe('audioSampleGap')
  })
})

describe('complete audio recovery observation', () => {
  function observed(at: number, concealed = 0, received = 12000): BrowserWebRtcStatsSample {
    return { ...sample(at), audioDelta: { elapsedMs: 250, totalSamplesReceivedDelta: received, concealedSamplesDelta: concealed } }
  }

  it('keeps a missed short-window peak and weights all samples over one second', () => {
    const window = new AudioRecoveryWindow()
    window.observe(observed(250))
    window.observe(observed(500, 867))
    window.observe(observed(750, 0, 12480))
    const latest = window.observe(observed(1000))
    expect(latest).toMatchObject({ coverageMs: 1000, sampleCount: 4, maxSampleGapMs: 250 })
    expect(latest.concealedRatio).toBeCloseTo(867 / 48480)
    expect(latest.maxConcealedRatio).toBeCloseTo(867 / 12000)
    expect(window.observe(observed(1000))).toEqual(latest)
    window.observe(observed(1250))
    expect(window.observe(observed(1500)).concealedRatio).toBe(0)
  })

  it('retains a major compensation event until the full window advances', () => {
    const window = new AudioRecoveryWindow()
    window.observe(observed(250, 6629))
    window.observe(observed(500))
    window.observe(observed(750))
    expect(window.observe(observed(1000))).toMatchObject({ concealedRatio: 6629 / 48000, maxConcealedRatio: 6629 / 12000 })
    expect(window.observe(observed(1250)).maxConcealedRatio).toBe(0)
  })

  it.each(['audioIdentityChanged', 'audioCounterReset', 'audioSampleGap'])('rebuilds coverage after %s', (reason) => {
    const window = new AudioRecoveryWindow()
    window.observe(observed(250, 1000))
    expect(window.observe({ ...sample(2000), audioDeltaResetReason: reason })).toMatchObject({ coverageMs: 0, sampleCount: 0, concealedRatio: undefined })
    expect(window.observe(observed(2250))).toMatchObject({ coverageMs: 250, sampleCount: 1, concealedRatio: 0 })
  })

  it('keeps missing compensation evidence unknown and bounds frequent samples', () => {
    const window = new AudioRecoveryWindow()
    window.observe(observed(250))
    expect(window.observe({ ...observed(500), audioDelta: { elapsedMs: 250, totalSamplesReceivedDelta: 12000 } }).sampleCount).toBe(0)
    expect(window.observe({ ...observed(500), sampledAtMs: Number.NaN }).sampleCount).toBe(0)
    for (let at = 1; at <= 1000; at++) {
      const current = observed(at)
      current.audioDelta!.elapsedMs = 1
      window.observe(current)
    }
    expect(window.observe({ ...observed(1000), audioDelta: { elapsedMs: 1, totalSamplesReceivedDelta: 12000, concealedSamplesDelta: 0 } })).toMatchObject({ sampleCount: 32, coverageMs: 32 })
  })
})
