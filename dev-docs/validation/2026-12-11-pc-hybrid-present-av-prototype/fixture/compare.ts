import type { PlayerEvents } from '@/player/api/events'
import type { RendererRuntimeConfig } from '@/player/domain/media'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { TypedEventEmitter } from '@/player/api/events'
import { InputService } from '@/player/app/input/InputService'
import { PlaybackService } from '@/player/app/media/PlaybackService'
import { deriveRendererAttachSpec } from '@/player/domain/media'
import '@/styles/base.css'

const wait = (ms: number) => new Promise(r => setTimeout(r, ms))
const request = async (step: string, body?: string) => {
  const response = await fetch('/__replay/' + step, { method: 'POST', body })
  if (!response.ok) throw new Error(await response.text())
  return response.json()
}
async function trial(name: string) {
  const hybrid = name === 'B'
  const { sdp, base } = await request('offer')
  const rx = new RTCPeerConnection({ iceServers: [] })
  const bus = new TypedEventEmitter<PlayerEvents>()
  const input = new InputService({ start() {}, stop() {}, requestStates: () => [] }, bus)
  const config: RendererRuntimeConfig = { enabled: true, pipelineType: 'webgl2', mode: 'webgl2', renderExecution: 'auto', processing: 'usm', processingMode: 'quality', sharpness: 0, targetFps: 60, format: 'Contain', brightness: 100, contrast: 100, saturation: 100 }
  const container = document.getElementById('video')!
  const playback = new PlaybackService(() => container, input, bus, config, deriveRendererAttachSpec(config))
  const frames = new Map<number, number[]>()
  let current = -1, firstNative: number | undefined, audio: HTMLAudioElement | undefined
  const index = (rtp: number) => Math.round(((rtp - base) >>> 0) / 1500)
  function record(id: number, row: number[]) {
    current = Math.max(current, id)
    if (id >= 480 && id < 2280 && !frames.has(id)) frames.set(id, row)
  }
  rx.ontrack = ({ receiver, track }) => {
    if (track.kind !== 'audio' && track.kind !== 'video') return
    if (hybrid) playback.bindHybridReceiver(track.kind, receiver, () => {})
    const media = new MediaStream([track])
    if (track.kind === 'audio') {
      audio = playback.attachAudioStream(media); void audio.play().catch(() => {})
    } else if (!hybrid) {
      playback.attachVideoStream(media)
      const video = container.querySelector('video')!
      const observe: VideoFrameRequestCallback = (_at, meta) => {
        const rtp = (meta as VideoFrameCallbackMetadata & { rtpTimestamp?: number }).rtpTimestamp
        if (rtp !== undefined) record(index(rtp), [rtp, meta.expectedDisplayTime])
        if (video.isConnected) video.requestVideoFrameCallback(observe)
      }
      video.requestVideoFrameCallback(observe)
    }
  }
  bus.on('media.videoFramePresented', frame => {
    if (frame.trackingSource !== 'metalPresented') return
    const f = playback.snapshotRendererObservation()?.hybrid?.last
    if (f) {
      const id = index(f.rtp)
      firstNative ??= id
      record(id, [f.rtp, f.presented, f.target, f.ingress, f.decodeStart, f.decoded, f.submitted])
    }
  })
  try {
    // 文件发送器先 offer。ontrack 在本地 answer 前绑定实际协商的 receiver。
    rx.onconnectionstatechange = () => {
      if (hybrid && rx.connectionState === 'connected') playback.hybridConnected()
    }
    await rx.setRemoteDescription({ type: 'offer', sdp })
    await rx.setLocalDescription(await rx.createAnswer())
    for (let i = 0; i < 150 && rx.iceGatheringState !== 'complete'; i++) await wait(20)
    await request('answer', rx.localDescription!.sdp)
    const until = performance.now() + 42000
    while (current < 2280 && performance.now() < until) {
      await wait(200)
      if (hybrid && playback.snapshotDiagnostics().hybridVideo?.mode === 'failed') break
    }
    const renderer = playback.snapshotRendererObservation()
    const stats: Array<{ kind: string, packets?: number, lost?: number, bytes?: number, jitter?: number, nack?: number, pli?: number, decoded?: number, width?: number, height?: number }> = []
    ;(await rx.getStats()).forEach(r => {
      if (r.type === 'inbound-rtp') stats.push({ kind: r.kind, packets: r.packetsReceived, lost: r.packetsLost, bytes: r.bytesReceived, jitter: r.jitter, nack: r.nackCount, pli: r.pliCount, decoded: r.framesDecoded, width: r.frameWidth, height: r.frameHeight })
    })
    const state = playback.snapshotDiagnostics().hybridVideo
    return { name, renderer: renderer?.kind, execution: renderer?.resources?.execution?.mode,
      rtpBase: base, firstNative, lastId: current, observed: frames.size, expected: 1800,
      audioSeconds: audio?.currentTime, stats, state, frames: Array.from(frames, ([id, row]) => [id, ...row]),
      ok: current >= 2280 && frames.size > 0 && (audio?.currentTime ?? 0) > 25 && (hybrid ? state?.mode === 'native' && firstNative! < 480 && !container.querySelector('video,canvas') && stats.some(s => s.kind === 'video' && (s.width ?? 0) <= 16 && (s.height ?? 0) <= 16) : renderer?.kind === 'webgl2') }
  } finally { playback.destroy(); input.stop(); rx.close(); await request('stop') }
}

async function run() {
  await getCurrentWindow().show(); await getCurrentWindow().setFocus()
  const trials = []
  for (const name of new URLSearchParams(location.search).get('trial') === 'B' ? ['B'] : ['A1', 'B', 'A2']) trials.push(await trial(name))
  return { ok: trials.every(t => t.ok), trials, timing: 'A=rVFC.expectedDisplayTime; B=MTLDrawable.presentedTime. Time is ms on the page clock. Frame id 480..2279. Optical and acoustic evidence requires external capture.' }
}
void run().catch(error => ({ ok: false, error: String(error) })).then(data => fetch('/__hybrid_result', { method: 'POST', body: JSON.stringify(data) }))
