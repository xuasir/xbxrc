import { H264AccessUnits, packAccessUnit } from './h264'

interface Transformer {
  options: { epoch: number, origin: number }
  readable: ReadableStream<RTCEncodedVideoFrame>
  sendKeyFrameRequest?: () => Promise<void>
}

type WorkerCommand = 'ready' | 'retry' | 'stop' | 'credit' | 'key'
export type WorkerNotice
  = | { kind: 'packet', packet: ArrayBuffer, received: number, skipped: number }
    | { kind: 'firstInput' | 'requestKey' }
    | { kind: 'key', ssrc: number }
    | { kind: 'wait', reason: string, received: number, skipped: number }
    | { kind: 'failure', reason: string }

const scope = globalThis as unknown as {
  onrtctransform: (event: { transformer: Transformer }) => void
  onmessage: (event: MessageEvent<WorkerCommand>) => void
  postMessage: (value: WorkerNotice, transfer?: Transferable[]) => void
}
let transform: Transformer | undefined
let stopped = false
let waiting = true
let outstanding = 0
let skipped = 0
let received = 0
let cold = true
let source: number | undefined
let h264 = new H264AccessUnits()
let wake: (() => void) | undefined
let open!: () => void
const ready = new Promise<void>((resolve) => {
  open = resolve
})

function keyframe() {
  if (transform?.sendKeyFrameRequest)
    void transform.sendKeyFrameRequest().catch(() => scope.postMessage({ kind: 'requestKey' }))
  else
    scope.postMessage({ kind: 'requestKey' })
}

function resync(reason: string) {
  waiting = true
  wake?.()
  scope.postMessage({ kind: 'wait', reason, skipped, received })
  keyframe()
}

scope.onmessage = ({ data }) => {
  switch (data) {
    case 'ready':
      open()
      keyframe()
      break
    case 'stop':
      stopped = true
      open()
      wake?.()
      break
    case 'retry':
      if (!stopped)
        resync('decoderReset')
      break
    case 'key':
      if (!stopped)
        keyframe()
      break
    case 'credit':
      outstanding = Math.max(0, outstanding - 1)
      if (outstanding <= 2)
        cold = false
      wake?.()
      break
  }
}

scope.onrtctransform = async ({ transformer }) => {
  transform = transformer
  const { epoch, origin } = transformer.options
  const reader = transformer.readable.getReader()
  try {
    // 此接收器只消费 readable，所有启动、恢复和结束状态都归同一位视频消费者。
    while (true) {
      const { value: frame, done } = await reader.read()
      if (done)
        break
      if (stopped)
        continue
      const ingress = performance.timeOrigin - origin + performance.now()
      const { rtpTimestamp: rtp, synchronizationSource: ssrc, mimeType } = frame.getMetadata()
      if (rtp === undefined || ssrc === undefined || (mimeType && mimeType.toLowerCase() !== 'video/h264')) {
        stopped = true
        scope.postMessage({ kind: 'failure', reason: '需要 H.264、RTP 帧时间戳和 SSRC' })
        continue
      }
      received++
      if (source === undefined) {
        scope.postMessage({ kind: 'firstInput' })
      }
      else if (source !== ssrc) {
        h264 = new H264AccessUnits()
        resync('ssrcChanged')
      }
      source = ssrc
      const au = h264.read(frame.data)
      if (!au) {
        skipped++
        if (!waiting)
          resync('invalidH264')
        continue
      }
      if (!au.picture)
        continue
      if (waiting) {
        if (!au.key || outstanding > 0) {
          skipped++
          continue
        }
        await ready
        if (stopped)
          continue
        waiting = false
        scope.postMessage({ kind: 'key', ssrc })
      }
      // 有界压缩队列保留参考顺序。一次突发等一次额度，届满就从下一张 IDR 重建。
      const limit = cold ? 8 : 3
      if (outstanding >= limit) {
        await new Promise<void>((resolve) => {
          const timer = setTimeout(resolve, cold ? 80 : 17)
          wake = () => {
            clearTimeout(timer)
            resolve()
          }
        })
        wake = undefined
      }
      if (stopped || waiting) {
        skipped++
        continue
      }
      if (outstanding >= limit) {
        skipped++
        resync('compressedQueueFull')
        continue
      }
      const packet = packAccessUnit(au.payload, epoch, rtp, ssrc, au.key, ingress)
      outstanding++
      scope.postMessage({ kind: 'packet', packet, received, skipped }, [packet])
    }
  }
  catch (error) {
    if (!stopped)
      scope.postMessage({ kind: 'failure', reason: String(error) })
  }
  finally {
    reader.releaseLock()
  }
}
