import type { BrowserAudioRecoveryWindow, BrowserAudioStatsDelta, BrowserAudioStatsSummary, BrowserWebRtcStatsSample } from '../../domain/stats'

const finite = (value: number | undefined) => value !== undefined && Number.isFinite(value) && value >= 0 ? value : undefined
const fields = [
  ['packetsReceived', 'packetsReceivedDelta'],
  ['packetsLost', 'packetsLostDelta'],
  ['bytesReceived', 'bytesReceivedDelta'],
  ['jitterBufferDelay', 'jitterBufferDelayDelta'],
  ['jitterBufferTargetDelay', 'jitterBufferTargetDelayDelta'],
  ['jitterBufferMinimumDelay', 'jitterBufferMinimumDelayDelta'],
  ['jitterBufferEmittedCount', 'jitterBufferEmittedCountDelta'],
  ['totalSamplesReceived', 'totalSamplesReceivedDelta'],
  ['concealedSamples', 'concealedSamplesDelta'],
  ['concealmentEvents', 'concealmentEventsDelta'],
  ['insertedSamplesForDeceleration', 'insertedSamplesForDecelerationDelta'],
  ['removedSamplesForAcceleration', 'removedSamplesForAccelerationDelta'],
] as const

/** 音频身份和累计值独立复位，视频窗口继续按自己的事实推进。 */
export function buildAudioStatsDelta(previous: BrowserWebRtcStatsSample | null, current: BrowserWebRtcStatsSample): {
  audioDelta?: BrowserAudioStatsDelta
  audioDeltaResetReason?: string
} {
  const before = previous?.inboundAudio
  const after = current.inboundAudio
  if (!before || !after)
    return { audioDeltaResetReason: after ? 'firstAudioSample' : 'audioUnavailable' }
  if (before.id !== after.id || before.ssrc !== after.ssrc || before.trackIdentifier !== after.trackIdentifier || previous?.peerGeneration !== current.peerGeneration)
    return { audioDeltaResetReason: 'audioIdentityChanged' }
  const elapsedMs = current.sampledAtMs - previous!.sampledAtMs
  if (elapsedMs <= 0 || elapsedMs > 1500)
    return { audioDeltaResetReason: 'audioSampleGap' }
  if (fields.some(([key]) => key !== 'packetsLost' && before[key] !== undefined && after[key] !== undefined && after[key]! < before[key]!))
    return { audioDeltaResetReason: 'audioCounterReset' }
  const audioDelta: BrowserAudioStatsDelta = { elapsedMs }
  for (const [key, target] of fields) {
    const a = finite(before[key])
    const b = finite(after[key])
    if (a !== undefined && b !== undefined)
      audioDelta[target] = b - a
  }
  return { audioDelta }
}

export function summarizeAudioStats(sample: BrowserWebRtcStatsSample): BrowserAudioStatsSummary {
  const audio = sample.inboundAudio
  const delta = sample.audioDelta
  const elapsed = delta?.elapsedMs ?? 0
  const samples = delta?.totalSamplesReceivedDelta
  const emitted = delta?.jitterBufferEmittedCountDelta
  const bufferMs = (delay: number | undefined) => emitted !== undefined && emitted > 0 && delay !== undefined ? delay * 1000 / emitted : undefined
  const audioPlayout = finite(audio?.estimatedPlayoutTimestamp)
  const videoPlayout = finite(sample.inboundVideo?.estimatedPlayoutTimestamp)
  const comparablePlayout = audioPlayout !== undefined && videoPlayout !== undefined
  return {
    supported: audio !== undefined,
    sampledAtMs: sample.sampledAtMs,
    coverageMs: elapsed,
    progressObserved: elapsed > 0 && (delta?.packetsReceivedDelta !== undefined || samples !== undefined)
      ? (delta?.packetsReceivedDelta ?? 0) > 0 || (samples ?? 0) > 0
      : undefined,
    bitrateKbps: elapsed > 0 && delta?.bytesReceivedDelta !== undefined ? delta.bytesReceivedDelta * 8 / elapsed : undefined,
    samplesPerSecond: elapsed > 0 && samples !== undefined ? samples * 1000 / elapsed : undefined,
    jitterBufferMs: bufferMs(delta?.jitterBufferDelayDelta),
    jitterBufferTargetMs: bufferMs(delta?.jitterBufferTargetDelayDelta),
    jitterBufferMinimumMs: bufferMs(delta?.jitterBufferMinimumDelayDelta),
    concealedRatio: samples !== undefined && samples > 0 && delta?.concealedSamplesDelta !== undefined ? delta.concealedSamplesDelta / samples : undefined,
    concealmentEventsDelta: delta?.concealmentEventsDelta,
    packetsReceivedTotal: finite(audio?.packetsReceived),
    samplesReceivedTotal: finite(audio?.totalSamplesReceived),
    concealedSamplesTotal: finite(audio?.concealedSamples),
    insertedSamplesTotal: finite(audio?.insertedSamplesForDeceleration),
    removedSamplesTotal: finite(audio?.removedSamplesForAcceleration),
    insertedSamplesDelta: delta?.insertedSamplesForDecelerationDelta,
    removedSamplesDelta: delta?.removedSamplesForAccelerationDelta,
    playoutDeltaMs: comparablePlayout ? audioPlayout - videoPlayout : undefined,
    playoutEstimateState: comparablePlayout ? 'available' : 'unavailable',
    resetReason: sample.audioDeltaResetReason,
  }
}

/** 监督维持1Hz；资格窗口聚合已有采样，保留相邻消费之间的补偿峰。 */
export class AudioRecoveryWindow {
  private samples: Array<{ atMs: number, coverageMs: number, received: number, concealed: number }> = []

  reset(): void {
    this.samples = []
  }

  observe(sample: BrowserWebRtcStatsSample): BrowserAudioRecoveryWindow {
    const delta = sample.audioDelta
    const received = finite(delta?.totalSamplesReceivedDelta)
    const concealed = finite(delta?.concealedSamplesDelta)
    if (!sample.inboundAudio || sample.audioDeltaResetReason || !delta
      || !Number.isFinite(sample.sampledAtMs) || !Number.isFinite(delta.elapsedMs) || delta.elapsedMs <= 0 || delta.elapsedMs > 1500
      || received === undefined || received <= 0 || concealed === undefined || concealed > received) {
      this.reset()
      return this.snapshot()
    }
    const last = this.samples.at(-1)
    if (last && sample.sampledAtMs <= last.atMs) {
      if (sample.sampledAtMs < last.atMs)
        this.reset()
      return this.snapshot()
    }
    this.samples.push({ atMs: sample.sampledAtMs, coverageMs: delta.elapsedMs, received, concealed })
    // 首窗保留与最近1秒相交的完整差分，通常4–5条，硬上限32条。
    this.samples = this.samples.filter(item => item.atMs > sample.sampledAtMs - 1000).slice(-32)
    return this.snapshot()
  }

  private snapshot(): BrowserAudioRecoveryWindow {
    const received = this.samples.reduce((sum, item) => sum + item.received, 0)
    return {
      coverageMs: this.samples.reduce((sum, item) => sum + item.coverageMs, 0),
      sampleCount: this.samples.length,
      maxSampleGapMs: Math.max(0, ...this.samples.map(item => item.coverageMs)),
      concealedRatio: received > 0 ? this.samples.reduce((sum, item) => sum + item.concealed, 0) / received : undefined,
      maxConcealedRatio: received > 0 ? Math.max(...this.samples.map(item => item.concealed / item.received)) : undefined,
    }
  }
}
