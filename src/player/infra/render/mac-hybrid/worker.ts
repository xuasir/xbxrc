import { H264AccessUnits, packAccessUnit } from './h264'

// 48 字节 16×16 Constrained Baseline 黑色 H.264 IDR（SPS + PPS + IDR）。
// WebKit RTCRtpScriptTransform 位于 libwebrtc FrameBuffer 之前；回写极小哑 IDR 保持参考链连续，
// 防止浏览器解码器长期无输出而每 400 ms / 3000 ms 自发 PLI。
export const KEEPALIVE_IDR = new Uint8Array([
  0,
  0,
  0,
  1,
  103,
  66,
  192,
  10,
  218,
  123,
  1,
  16,
  0,
  0,
  3,
  0,
  16,
  0,
  0,
  3,
  3,
  192,
  241,
  34,
  106,
  0,
  0,
  0,
  1,
  104,
  206,
  15,
  44,
  128,
  0,
  0,
  0,
  1,
  101,
  136,
  132,
  11,
  242,
  98,
  128,
  0,
  171,
  206,
])

interface Transformer {
  options: { epoch: number, origin: number }
  readable: ReadableStream<RTCEncodedVideoFrame>
  writable?: WritableStream<RTCEncodedVideoFrame>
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

function waitCredit(timeoutMs: number) {
  return new Promise<void>((resolve) => {
    const timer = setTimeout(resolve, timeoutMs)
    wake = () => {
      clearTimeout(timer)
      resolve()
    }
  }).finally(() => {
    wake = undefined
  })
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
  const writer = transformer.writable?.getWriter()
  const writeKeepalive = (frame: RTCEncodedVideoFrame) => {
    if (!writer || stopped)
      return
    frame.data = KEEPALIVE_IDR.slice().buffer
    void writer.write(frame).catch(() => {})
  }
  try {
    // 原帧全部进入原生 VideoToolbox；仅在每帧消费完毕后向 writable 写入 16×16 哑 IDR 抑制 WebKit 自发 PLI。
    while (true) {
      const { value: frame, done } = await reader.read()
      if (done)
        break
      if (stopped)
        continue
      try {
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
          if (!au.key) {
            skipped++
            continue
          }
          await ready
          if (stopped)
            continue
          // 重同步后旧帧额度可能在异步归还途中；短暂等待而非直接丢弃刚到达的 IDR。
          if (outstanding > 0) {
            await waitCredit(80)
            if (stopped)
              continue
            if (outstanding > 0) {
              skipped++
              continue
            }
          }
          waiting = false
          scope.postMessage({ kind: 'key', ssrc })
        }
        // 有界压缩队列保留参考顺序；放宽稳态等待至 50 ms 以吸收主线程 UI 抖动，届满再从下一张 IDR 重建。
        const limit = cold ? 8 : 3
        if (outstanding >= limit)
          await waitCredit(cold ? 80 : 50)
        if (stopped || waiting) {
          skipped++
          continue
        }
        if (outstanding >= limit) {
          skipped++
          resync('compressedQueueFull')
          continue
        }
        let packet: ArrayBuffer
        try {
          packet = packAccessUnit(au.payload, epoch, rtp, ssrc, au.key, ingress)
        }
        catch {
          skipped++
          resync('accessUnitTooLarge')
          continue
        }
        outstanding++
        scope.postMessage({ kind: 'packet', packet, received, skipped }, [packet])
      }
      finally {
        writeKeepalive(frame)
      }
    }
  }
  catch (error) {
    if (!stopped)
      scope.postMessage({ kind: 'failure', reason: String(error) })
  }
  finally {
    reader.releaseLock()
    writer?.releaseLock()
  }
}
