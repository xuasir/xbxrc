export interface AudioAnchor { rtp: number, time: number, ssrc: number }

export function readAudioAnchor(receiver: RTCRtpReceiver | undefined) {
  const source = receiver?.getSynchronizationSources?.()[0]
  if (!source || !Number.isInteger(source.rtpTimestamp))
    return
  const time = source.timestamp > 1e12 ? source.timestamp - performance.timeOrigin : source.timestamp
  const age = performance.now() - time
  if (Number.isFinite(age) && age >= -5 && age <= 250)
    return { time, rtp: source.rtpTimestamp, ssrc: source.source }
}

// 首帧用完整视频帧入口建立本地相位，音频同步源约束随后的节奏，绝对声画偏差由光声夹具测量。
export class HybridClock {
  private previous?: { video: number, audio: AudioAnchor, target: number }
  mode: 'arrival' | 'audio-relative' = 'arrival'
  resets = 0

  reset() {
    this.previous = undefined
    this.mode = 'arrival'
    this.resets++
  }

  target(video: number, ingress: number, audio?: AudioAnchor): number {
    const prev = this.previous
    if (!audio) {
      if (prev)
        this.reset()
      return ingress
    }
    let target = ingress
    if (prev && prev.audio.ssrc === audio.ssrc) {
      const v = ((video - prev.video) | 0) / 90
      const a = ((audio.rtp - prev.audio.rtp) | 0) / 48
      const predicted = prev.target + v + (audio.time - prev.audio.time) - a
      if (v >= 0 && v < 1500 && Math.abs(predicted - ingress) <= 120)
        target = predicted
      else
        this.resets++
    }
    else if (prev) {
      this.resets++
    }
    this.mode = 'audio-relative'
    this.previous = { video, audio, target }
    return target
  }
}

export async function alignHostClock(sample: () => Promise<number>) {
  let best = { offset: 0, rtt: Infinity }
  for (let i = 0; i < 5; i++) {
    const start = performance.now()
    const host = await sample()
    const end = performance.now()
    if (Number.isFinite(host) && end - start < best.rtt)
      best = { offset: host - (start + end) / 2, rtt: end - start }
  }
  if (!Number.isFinite(best.rtt))
    throw new Error('hostClockRoundTrip')
  return best
}
