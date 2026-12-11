import type { HybridMode, HybridObservation, HybridTimingSummary, NativePresent } from '../../../domain/hybrid-video'
import type { WorkerNotice } from './worker'
import { Channel, invoke } from '@tauri-apps/api/core'
import { alignHostClock, HybridClock, readAudioAnchor } from './clock'

const TIMING_WINDOW = 120

function percentile(values: number[], ratio: number): number | undefined {
  if (!values.length)
    return undefined
  const sorted = [...values].sort((a, b) => a - b)
  const index = Math.min(sorted.length - 1, Math.max(0, Math.ceil(sorted.length * ratio) - 1))
  return Number(sorted[index]!.toFixed(2))
}

interface HybridHooks {
  audio: () => RTCRtpReceiver | undefined
  present: (frame: NativePresent, intervalMs?: number) => void
  requestKey: () => void
  trace: (snapshot: HybridObservation) => void
  failed: (reason: string) => void
}

export class MacHybridSession {
  private readonly epoch = crypto.getRandomValues(new Uint32Array(1))[0]
  private readonly phase = new HybridClock()
  private readonly worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module' })
  private readonly channel = new Channel<NativePresent>()
  private readonly packets: ArrayBuffer[] = []
  private readonly timer: ReturnType<typeof setInterval>
  private mode: HybridMode = 'waiting-idr'
  private clock?: { offset: number, rtt: number }
  private connectedAt?: number
  private firstInput?: number
  private lastKey = 0
  private lastProgress?: number
  private source?: number
  private received = 0
  private decoded = 0
  private workerSkipped = 0
  private queueDrops = 0
  private recoveries = 0
  private presented = 0
  private undisplayed = 0
  private sourceWidth?: number
  private sourceHeight?: number
  private submittedCount = 0
  private replacedCount = 0
  private decodeErrors = 0
  private readonly ingressToDecodeStartMs: number[] = []
  private readonly decodeMs: number[] = []
  private readonly decodeToSubmitMs: number[] = []
  private readonly submitToPresentMs: number[] = []
  private readonly ingressToPresentMs: number[] = []
  private last?: NativePresent
  private reason?: string
  private busy = false
  private disposed = false
  private resetPending = false
  private hidden = typeof document !== 'undefined' && document.visibilityState === 'hidden'
  private lastUndisplayedDecoded = 0
  private clockAligning = false

  constructor(receiver: RTCRtpReceiver, private readonly hooks: HybridHooks) {
    this.worker.onmessage = (event: MessageEvent<WorkerNotice>) => this.notice(event.data)
    this.worker.onerror = () => this.fail('编码帧 Worker 已停止')
    this.channel.onmessage = frame => this.onPresent(frame)
    try {
      receiver.transform = new RTCRtpScriptTransform(this.worker, { epoch: this.epoch, origin: performance.timeOrigin })
    }
    catch (error) {
      this.worker.terminate()
      throw error
    }
    this.timer = setInterval(() => this.watch(), 500)
    navigator.mediaDevices?.addEventListener('devicechange', this.audioChanged)
    window.addEventListener('pagehide', this.onHide)
    if (typeof document !== 'undefined' && typeof document.addEventListener === 'function')
      document.addEventListener('visibilitychange', this.onVisibility)
    void this.open()
  }

  audioChanged = () => this.phase.reset()
  private onHide = () => this.destroy()
  private onVisibility = () => {
    const nextHidden = typeof document !== 'undefined' && document.visibilityState === 'hidden'
    const wasHidden = this.hidden
    this.hidden = nextHidden
    if (wasHidden && !nextHidden && !this.disposed && this.mode !== 'failed') {
      if (this.lastProgress !== undefined || this.firstInput !== undefined)
        this.lastProgress = performance.now()
      void this.realignClock()
    }
  }

  private isAlive() {
    return !this.disposed && this.mode !== 'failed'
  }

  private async realignClock() {
    if (this.clockAligning || !this.isAlive() || !this.clock)
      return
    this.clockAligning = true
    try {
      const next = await alignHostClock(() => invoke<number>('mac_hybrid_clock'))
      if (this.isAlive())
        this.clock = next
    }
    catch {
      // 保留上一次有效时钟偏移，不因单次恢复重校准失败中断串流。
    }
    finally {
      this.clockAligning = false
    }
  }

  connected() {
    this.connectedAt ??= performance.now()
  }

  private async open() {
    try {
      await invoke('mac_hybrid_open', { epoch: this.epoch, events: this.channel })
      this.clock = await alignHostClock(() => invoke<number>('mac_hybrid_clock'))
      if (this.disposed || this.mode === 'failed') {
        await this.closeNative()
        return
      }
      this.worker.postMessage('ready')
      this.hooks.trace(this.snapshot())
    }
    catch (error) {
      this.fail(String(error))
    }
  }

  private discardPackets() {
    this.queueDrops += this.packets.length
    for (let i = 0; i < this.packets.length; i++)
      this.worker.postMessage('credit')
    this.packets.length = 0
  }

  private notice(event: WorkerNotice) {
    if (this.disposed || this.mode === 'failed')
      return
    if (event.kind === 'packet' || event.kind === 'wait') {
      this.received = event.received
      this.workerSkipped = event.skipped
    }
    switch (event.kind) {
      case 'firstInput':
        this.firstInput = performance.now()
        break
      case 'requestKey':
        this.hooks.requestKey()
        break
      case 'wait':
        this.mode = 'waiting-idr'
        this.discardPackets()
        if (event.reason === 'decoderReset')
          this.resetPending = false
        else this.reason = event.reason
        this.recoveries++
        this.hooks.trace(this.snapshot())
        break
      case 'key':
        if (this.resetPending)
          break
        if (this.source !== undefined && this.source !== event.ssrc)
          this.phase.reset()
        this.source = event.ssrc
        this.mode = 'native'
        this.reason = undefined
        break
      case 'packet':
        if (this.mode === 'native') {
          this.packets.push(event.packet)
          void this.drain()
        }
        else {
          this.queueDrops++
          this.worker.postMessage('credit')
        }
        break
      case 'failure':
        this.fail(event.reason)
        break
    }
  }

  private async drain() {
    if (this.busy || !this.clock)
      return
    this.busy = true
    try {
      while (this.packets.length && !this.disposed && this.mode === 'native') {
        const packet = this.packets.shift()!
        const view = new DataView(packet)
        const ingress = view.getFloat64(16, true)
        const target = this.phase.target(view.getUint32(4, true), ingress, readAudioAnchor(this.hooks.audio()))
        view.setFloat64(16, ingress + this.clock.offset, true)
        view.setFloat64(24, target + this.clock.offset, true)
        try {
          await invoke('mac_hybrid_frame', new Uint8Array(packet))
          this.decoded++
          this.decodeErrors = 0
        }
        catch (error) {
          if (++this.decodeErrors >= 2)
            this.fail(String(error))
          else this.retry(`VideoToolbox: ${String(error)}`)
        }
        finally {
          if (!this.disposed)
            this.worker.postMessage('credit')
        }
      }
    }
    catch (error) {
      this.fail(String(error))
    }
    finally {
      this.busy = false
    }
  }

  retry(reason = 'requestIdr'): boolean {
    if (this.disposed || this.mode === 'failed')
      return false
    if (!this.resetPending) {
      this.mode = 'waiting-idr'
      this.reason = reason
      this.resetPending = true
      this.worker.postMessage('retry')
      this.discardPackets()
    }
    return true
  }

  private onPresent(native: NativePresent) {
    if (this.disposed || this.mode === 'failed' || !this.clock || native.ssrc !== this.source)
      return
    if (native.width > 0 && native.height > 0) {
      this.sourceWidth = native.width
      this.sourceHeight = native.height
    }
    this.submittedCount = Math.max(this.submittedCount, native.submitCount)
    this.replacedCount = Math.max(this.replacedCount, native.replacedCount)
    if (native.status === -203) {
      this.undisplayed++
      // 窗口遮挡、切桌面或锁屏期间 Metal 返回零呈现时间；只要页面不可见或硬解仍在推进，不按停滞判死。
      if (this.hidden || native.decodedCount > this.lastUndisplayedDecoded) {
        this.lastUndisplayedDecoded = Math.max(this.lastUndisplayedDecoded, native.decodedCount)
        this.lastProgress = performance.now()
      }
      return
    }
    if (native.status || !Number.isFinite(native.presented) || native.presented <= 0) {
      this.fail(`Metal 呈现失败 ${native.status}`)
      return
    }
    if (this.last && native.submitCount <= this.last.submitCount)
      return
    const { offset } = this.clock
    const frame = {
      ...native,
      ingress: native.ingress - offset,
      decodeStart: native.decodeStart - offset,
      decoded: native.decoded - offset,
      submitted: native.submitted - offset,
      presented: native.presented - offset,
      target: native.target - offset,
    }
    const interval = this.last ? frame.presented - this.last.presented : undefined
    this.recordTiming(frame)
    this.last = frame
    this.lastProgress = performance.now()
    this.presented++
    this.hooks.present(frame, interval)
    if (this.presented === 1)
      this.hooks.trace(this.snapshot())
  }

  private watch() {
    if (this.hidden)
      return
    const start = this.lastProgress ?? this.firstInput ?? this.connectedAt
    if (this.mode === 'failed' || start === undefined)
      return
    const now = performance.now()
    const since = now - start
    if (since > (this.firstInput === undefined ? 15000 : 6500)) {
      this.fail(this.firstInput === undefined ? '已连接，尚未收到 WebRTC 编码视频帧' : '原生视频等待关键帧或屏幕呈现超时')
      return
    }
    if (now - this.lastKey > 1200 && (this.mode === 'waiting-idr' || since > 1600)) {
      this.lastKey = now
      if (this.mode === 'native')
        this.retry('presentStalled')
      else this.worker.postMessage('key')
    }
  }

  private fail(reason: string) {
    if (this.disposed || this.mode === 'failed')
      return
    this.mode = 'failed'
    this.reason = reason
    this.packets.length = 0
    this.worker.postMessage('stop')
    this.hooks.trace(this.snapshot())
    void this.closeNative()
    this.hooks.failed(reason)
  }

  private closeNative() {
    return invoke('mac_hybrid_close', { epoch: this.epoch }).catch(() => {})
  }

  private pushWindow(bucket: number[], value: number) {
    if (!Number.isFinite(value))
      return
    bucket.push(Math.max(0, value))
    if (bucket.length > TIMING_WINDOW)
      bucket.shift()
  }

  private recordTiming(frame: NativePresent) {
    this.pushWindow(this.ingressToDecodeStartMs, frame.decodeStart - frame.ingress)
    this.pushWindow(this.decodeMs, frame.decoded - frame.decodeStart)
    this.pushWindow(this.decodeToSubmitMs, frame.submitted - frame.decoded)
    this.pushWindow(this.submitToPresentMs, frame.presented - frame.submitted)
    this.pushWindow(this.ingressToPresentMs, frame.presented - frame.ingress)
  }

  private timingSummary(): HybridTimingSummary | undefined {
    const samples = this.ingressToPresentMs.length
    if (!samples)
      return undefined
    return {
      samples,
      ingressToDecodeStartP50: percentile(this.ingressToDecodeStartMs, 0.5),
      ingressToDecodeStartP95: percentile(this.ingressToDecodeStartMs, 0.95),
      decodeP50: percentile(this.decodeMs, 0.5),
      decodeP95: percentile(this.decodeMs, 0.95),
      decodeToSubmitP50: percentile(this.decodeToSubmitMs, 0.5),
      decodeToSubmitP95: percentile(this.decodeToSubmitMs, 0.95),
      submitToPresentP50: percentile(this.submitToPresentMs, 0.5),
      submitToPresentP95: percentile(this.submitToPresentMs, 0.95),
      ingressToPresentP50: percentile(this.ingressToPresentMs, 0.5),
      ingressToPresentP95: percentile(this.ingressToPresentMs, 0.95),
    }
  }

  snapshot(): HybridObservation {
    return {
      epoch: this.epoch,
      mode: this.mode,
      received: this.received,
      decoded: this.decoded,
      skipped: this.workerSkipped + this.queueDrops,
      recoveries: this.recoveries,
      presented: this.presented,
      undisplayed: this.undisplayed,
      sourceWidth: this.sourceWidth ?? this.last?.width,
      sourceHeight: this.sourceHeight ?? this.last?.height,
      submittedCount: this.submittedCount,
      replacedCount: this.replacedCount,
      reason: this.reason,
      clockRttMs: this.clock?.rtt,
      audioClock: this.phase.mode,
      clockResets: this.phase.resets,
      timingMs: this.timingSummary(),
      last: this.last,
    }
  }

  destroy() {
    if (this.disposed)
      return
    this.disposed = true
    clearInterval(this.timer)
    navigator.mediaDevices?.removeEventListener('devicechange', this.audioChanged)
    window.removeEventListener('pagehide', this.onHide)
    if (typeof document !== 'undefined' && typeof document.removeEventListener === 'function')
      document.removeEventListener('visibilitychange', this.onVisibility)
    this.worker.terminate()
    this.packets.length = 0
    this.hooks.trace(this.snapshot())
    void this.closeNative()
  }
}
