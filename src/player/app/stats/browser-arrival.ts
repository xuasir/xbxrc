import type { BrowserReceiveArrivalObservation, BrowserWebRtcStatsSample } from '../../domain/stats'

function selectedPair(sample: BrowserWebRtcStatsSample) {
  const pair = sample.selectedCandidatePair
  return sample.transport?.selectedCandidatePairId === undefined || sample.transport.selectedCandidatePairId === pair?.id ? pair : undefined
}

function identity(sample: BrowserWebRtcStatsSample): string {
  const video = sample.inboundVideo
  const audio = sample.inboundAudio
  return JSON.stringify([sample.peerGeneration, video?.id, video?.ssrc, video?.trackIdentifier, audio?.id, audio?.ssrc, audio?.trackIdentifier, sample.transport?.id, sample.transport?.selectedCandidatePairId, sample.transport?.selectedCandidatePairChanges, selectedPair(sample)?.id])
}

function packetAge(sample: BrowserWebRtcStatsSample, timestamp: number | undefined): number | undefined {
  // RTCStats包时间使用performance epoch；只保留本页面生命周期内有效的时钟事实。
  const epoch = performance.timeOrigin + sample.sampledAtMs
  return timestamp !== undefined && Number.isFinite(timestamp) && timestamp >= performance.timeOrigin && timestamp <= epoch
    ? epoch - timestamp
    : undefined
}

function finiteCounter(value: number | undefined): value is number {
  return value !== undefined && Number.isFinite(value) && value >= 0
}

/** 250ms既有采样的诊断投影；固定上一份样本和三个零到达下界。 */
export class BrowserReceiveArrivalProjection {
  private previous?: BrowserWebRtcStatsSample
  private videoIdleMs = 0
  private audioIdleMs = 0
  private inboundIdleMs = 0

  observe(sample: BrowserWebRtcStatsSample): BrowserReceiveArrivalObservation {
    const before = this.previous
    const pair = selectedPair(sample)
    const transport = sample.transport ?? pair
    const oldTransport = before?.transport ?? (before ? selectedPair(before) : undefined)
    const elapsedMs = before ? sample.sampledAtMs - before.sampledAtMs : undefined
    const result: BrowserReceiveArrivalObservation = {
      state: 'unknown',
      transportSource: transport ? sample.transport ? 'transport' : 'candidate-pair' : undefined,
      videoPacketAgeMs: packetAge(sample, sample.inboundVideo?.lastPacketReceivedTimestamp),
      audioPacketAgeMs: packetAge(sample, sample.inboundAudio?.lastPacketReceivedTimestamp),
      pairPacketAgeMs: packetAge(sample, pair?.lastPacketReceivedTimestamp),
    }
    const counters = {
      videoPacketsDelta: [sample.inboundVideo?.packetsReceived, before?.inboundVideo?.packetsReceived],
      audioPacketsDelta: [sample.inboundAudio?.packetsReceived, before?.inboundAudio?.packetsReceived],
      inboundPacketsDelta: [transport?.packetsReceived, oldTransport?.packetsReceived],
      inboundBytesDelta: [transport?.bytesReceived, oldTransport?.bytesReceived],
      outboundBytesDelta: [transport?.bytesSent, oldTransport?.bytesSent],
    } as const
    result.resetReason = !before
      ? 'initial'
      : sample.peerGeneration === undefined || before.peerGeneration === undefined
        ? 'missingIdentity'
        : identity(sample) !== identity(before)
          ? 'generationReset'
          : elapsedMs === undefined || !Number.isFinite(elapsedMs) || elapsedMs <= 0 || elapsedMs > 1000
            || !Number.isFinite(sample.collectionDurationMs) || sample.collectionDurationMs! > 1000 || sample.collectionDurationMs! < 0
            ? 'samplingGap'
            : sample.deltaResetReason || Object.values(counters).some(([current, previous]) => finiteCounter(current) && finiteCounter(previous) && current < previous)
              ? 'counterReset'
              : undefined
    if (result.resetReason) {
      this.videoIdleMs = this.audioIdleMs = this.inboundIdleMs = 0
    }
    else {
      result.elapsedMs = elapsedMs
      for (const [key, [current, previous]] of Object.entries(counters)) {
        if (finiteCounter(current) && finiteCounter(previous))
          result[key as keyof typeof counters] = current - previous
      }
      this.videoIdleMs = result.videoPacketsDelta === 0 ? this.videoIdleMs + elapsedMs! : 0
      this.audioIdleMs = result.audioPacketsDelta === 0 ? this.audioIdleMs + elapsedMs! : 0
      this.inboundIdleMs = result.inboundPacketsDelta === 0 && result.inboundBytesDelta === 0 ? this.inboundIdleMs + elapsedMs! : 0
      result.videoIdleMs = result.videoPacketsDelta === undefined ? undefined : this.videoIdleMs
      result.audioIdleMs = result.audioPacketsDelta === undefined ? undefined : this.audioIdleMs
      result.inboundIdleMs = result.inboundPacketsDelta === undefined || result.inboundBytesDelta === undefined ? undefined : this.inboundIdleMs
      result.state = result.inboundPacketsDelta === 0 && result.inboundBytesDelta === 0
        ? 'transport-idle'
        : result.videoPacketsDelta === 0 && result.audioPacketsDelta === 0
          ? 'media-idle'
          : result.videoPacketsDelta === 0
            ? 'video-idle'
            : result.videoPacketsDelta !== undefined && result.videoPacketsDelta > 0
              ? 'receiving'
              : 'unknown'
    }
    this.previous = sample
    return result
  }
}
