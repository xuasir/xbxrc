import type { PlayerEvents } from '@/player/api/events'
import type { RendererRuntimeConfig } from '@/player/domain/media'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { TypedEventEmitter } from '@/player/api/events'
import { InputService } from '@/player/app/input/InputService'
import { PlaybackService } from '@/player/app/media/PlaybackService'
import { deriveRendererAttachSpec } from '@/player/domain/media'
import '@/styles/base.css'

const wait = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
const status = document.querySelector('aside')!
const container = document.getElementById('video')!
const result = (data: unknown) => fetch('/__hybrid_result', { method: 'POST', body: JSON.stringify(data) })
async function gather(peer: RTCPeerConnection) {
  for (let n = 0; peer.iceGatheringState !== 'complete' && n < 200; n++) await wait(15)
}
async function stats(peer: RTCPeerConnection) {
  const state = { browserDecoded: 0, browserWidth: 0, browserHeight: 0, pliCount: 0, audioPackets: 0 }
  ;(await peer.getStats()).forEach(row => {
    if (row.type === 'inbound-rtp' && row.kind === 'video') {
      state.browserDecoded = row.framesDecoded ?? 0
      state.browserWidth = row.frameWidth ?? 0
      state.browserHeight = row.frameHeight ?? 0
      state.pliCount = row.pliCount ?? 0
    }
    if (row.type === 'inbound-rtp' && row.kind === 'audio') state.audioPackets = row.packetsReceived ?? 0
  })
  return state
}
async function run() {
  await getCurrentWindow().show()
  await getCurrentWindow().setFocus()
  const tx = new RTCPeerConnection({ iceServers: [] })
  const rx = new RTCPeerConnection({ iceServers: [] })
  const bus = new TypedEventEmitter<PlayerEvents>()
  const input = new InputService({ start() {}, stop() {}, requestStates: () => [] }, bus, { preventResolutionDrops: true })
  const config: RendererRuntimeConfig = { enabled: true, pipelineType: 'video', mode: 'native', processing: 'usm', processingMode: 'quality', sharpness: 0, targetFps: 60, format: 'Contain', brightness: 100, contrast: 100, saturation: 100 }
  const playback = new PlaybackService(() => container, input, bus, config, deriveRendererAttachSpec(config))
  const frames: number[] = [], keys: number[] = [], intervals: number[] = [], lateness: number[] = []
  const command = rx.createDataChannel('input', { ordered: true, protocol: '1.0' })
  let hostChannel: RTCDataChannel | undefined, packets = 0
  command.onopen = () => input.start({
    getReadyState: () => command.readyState, bufferedAmount: () => command.bufferedAmount,
    send(data) { command.send(data); return true },
  })
  tx.ondatachannel = ({ channel }) => {
    hostChannel = channel
    channel.binaryType = 'arraybuffer'
    channel.onmessage = async ({ data }) => {
      packets++
      const view = new DataView(data instanceof Blob ? await data.arrayBuffer() : data)
      if (view.byteLength >= 15 && (view.getUint16(0, true) & 1)) {
        for (let i = 0; i < view.getUint8(14); i++) keys.push(view.getUint32(15 + i * 28, true))
      }
    }
  }
  bus.on('media.videoFramePresented', meta => {
    if (meta.trackingSource !== 'metalPresented') return
    const last = playback.snapshotRendererObservation()?.hybrid?.last
    if (last) {
      frames.push(last.rtp)
      lateness.push(last.presented - last.target)
      if (meta.callbackIntervalMs !== undefined) intervals.push(meta.callbackIntervalMs)
    }
  })
  const canvas = document.createElement('canvas')
  canvas.width = 640; canvas.height = 360
  const ctx = canvas.getContext('2d')!
  let seq = 0
  const draw = () => {
    ctx.fillStyle = seq % 30 === 0 ? '#fff' : '#193151'
    ctx.fillRect(0, 0, 640, 360)
    ctx.fillStyle = '#f83'; ctx.fillRect((seq * 9) % 520, 70, 120, 100)
    ctx.fillStyle = '#fff'; ctx.font = '36px monospace'; ctx.fillText(String(seq++), 14, 300)
  }
  draw()
  const paint = setInterval(draw, 1000 / 30)
  const stream = canvas.captureStream(30)
  const ac = new AudioContext({ sampleRate: 48000 })
  const tone = ac.createOscillator(), gain = ac.createGain(), output = ac.createMediaStreamDestination()
  gain.gain.value = 0.003
  tone.connect(gain).connect(output); tone.start()
  void ac.resume()
  const audioTrack = output.stream.getAudioTracks()[0]
  stream.addTrack(audioTrack)
  for (const track of stream.getTracks()) tx.addTrack(track, stream)
  const video = tx.getTransceivers().find(t => t.sender.track?.kind === 'video')!
  video.setCodecPreferences(RTCRtpSender.getCapabilities('video')!.codecs.filter(c => c.mimeType.toLowerCase() === 'video/h264'))
  const clockSamples: Array<{ now: number, v: number, a: number, at: number, audio?: number, audioContext: number }> = []
  let vr: RTCRtpReceiver | undefined, ar: RTCRtpReceiver | undefined
  let audio: HTMLAudioElement | undefined
  rx.ontrack = ({ receiver, track }) => {
    if (track.kind !== 'audio' && track.kind !== 'video') return
    const media = new MediaStream([track])
    playback.bindHybridReceiver(track.kind, receiver, () => {})
    if (track.kind === 'video') {
      vr = receiver
    } else {
      ar = receiver; audio = playback.attachAudioStream(media)
      void audio.play().catch(() => {})
    }
  }
  try {
    rx.onconnectionstatechange = () => { if (rx.connectionState === 'connected') playback.hybridConnected() }
    rx.addTransceiver('audio', { direction: 'recvonly' })
    const ingress = rx.addTransceiver('video', { direction: 'recvonly' })
    playback.bindHybridReceiver('video', ingress.receiver, () => {})
    ingress.setCodecPreferences(RTCRtpReceiver.getCapabilities('video')!.codecs.filter(c => c.mimeType.toLowerCase() === 'video/h264'))
    await rx.setLocalDescription(await rx.createOffer()); await gather(rx)
    await tx.setRemoteDescription(rx.localDescription!)
    await tx.setLocalDescription(await tx.createAnswer()); await gather(tx)
    await rx.setRemoteDescription(tx.localDescription!)
    const until = performance.now() + 19500
    while (frames.length < 12 && performance.now() < until) {
      await wait(100)
      const v = vr?.getSynchronizationSources()[0], a = ar?.getSynchronizationSources()[0]
      if (v && a && (!clockSamples.length || performance.now() - clockSamples.at(-1)!.now > 750)) {
        clockSamples.push({ now: performance.now(), v: v.rtpTimestamp, a: a.rtpTimestamp, at: a.timestamp, audio: audio?.currentTime, audioContext: ac.currentTime })
      }
      if (playback.snapshotDiagnostics().hybridVideo?.mode === 'failed') break
    }
    if (frames.length < 12) throw new Error('native frames ' + JSON.stringify({ session: playback.snapshotDiagnostics().hybridVideo, visibility: document.visibilityState, focus: document.hasFocus(), draws: seq, clockSamples }))
    const a = await stats(rx), audioA = audio?.currentTime, first = frames.length
    await wait(1800)
    const b = await stats(rx), audioB = audio?.currentTime
    const native = playback.snapshotDiagnostics().hybridVideo
    const unique = new Set(frames)
    const matched = keys.filter(rtp => unique.has(rtp))
    const percentile = (v: number[]) => v.length ? Number([...v].sort((a, b) => a - b)[Math.ceil(v.length * .95) - 1].toFixed(3)) : null
    const noBrowserSurface = !container.querySelector('video,canvas')
    const overlayHitTest = document.elementFromPoint(innerWidth - 20, 20) === status
    const feedback = input.snapshotFeedback()
    // 注入局部解码器重取关键帧；同一 Peer 的唯一视频消费者持续为原生。
    const beforeRetry = frames.length
    playback.rebuildVideoPlayback()
    const untilRetry = performance.now() + 5000
    while (performance.now() < untilRetry && frames.length - beforeRetry < 5) await wait(100)
    const resumed = await stats(rx)
    const steadyPliDelta = b.pliCount - a.pliCount
    const browserKeepaliveOnly = (s: { browserWidth: number, browserHeight: number }) => s.browserWidth <= 16 && s.browserHeight <= 16
    const recovery = { nativeFrames: frames.length - beforeRetry, browserDecoded: resumed.browserDecoded,
      browserWidth: resumed.browserWidth, browserHeight: resumed.browserHeight, pliDelta: resumed.pliCount - b.pliCount,
      audioPackets: resumed.audioPackets - b.audioPackets, recoveries: playback.snapshotDiagnostics().hybridVideo!.recoveries - native!.recoveries, mode: playback.snapshotDiagnostics().hybridVideo?.mode,
      peer: rx.connectionState, channel: command.readyState }
    return {
      ok: noBrowserSurface && overlayHitTest && recovery.nativeFrames >= 5 && browserKeepaliveOnly(resumed) && recovery.mode === 'native'
        && recovery.recoveries >= 1 && recovery.audioPackets > 0 && recovery.peer === 'connected' && recovery.channel === 'open' && native?.mode === 'native'
        && beforeRetry - first >= 20 && browserKeepaliveOnly(b) && steadyPliDelta === 0 && b.audioPackets > a.audioPackets && audioB! > audioA!
        && new Set(matched).size >= 16 && new Set(matched).size === matched.length,
      source: '640x360 canvas 30 FPS, local H.264/Opus, two WKWebView peers in one Tauri window',
      native, recovery, feedback, dataChannel: [command.readyState, hostChannel?.readyState, packets],
      steadyPliDelta, totalPliCount: resumed.pliCount, browserWidth: b.browserWidth, browserHeight: b.browserHeight,
      browserDecodeDelta: b.browserDecoded - a.browserDecoded, audioPacketDelta: b.audioPackets - a.audioPackets,
      audioElementTimeDeltaSec: audioB! - audioA!, nativePresentedInWindow: beforeRetry - first,
      nativeFrames: beforeRetry, uniqueNativeRtp: unique.size, feedbackKeysMatched: matched.length,
      uniqueFeedbackKeysMatched: new Set(matched).size, intervalP95Ms: percentile(intervals), presentMinusTargetP95Ms: percentile(lateness),
      noBrowserSurface, overlayHitTest,
    }
  }
  finally {
    playback.destroy(); input.stop(); rx.close(); tx.close()
    stream.getTracks().forEach(t => t.stop()); clearInterval(paint); tone.stop(); await ac.close()
  }
}
window.addEventListener('error', e => void result({ ok: false, error: e.message }))
void run().then(result, error => result({ ok: false, error: String(error) }))
