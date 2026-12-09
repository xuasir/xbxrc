import { LatencyWindow } from '../../../shared/latency-window'

export interface GpuCompletionSample {
  generation: number
  sampleId: number
  /** fence 实际覆盖到的最近一次 CPU 提交。 */
  submission: number
  videoGeneration?: number
  frameSequence?: number
  requestedAtMs: number
  submittedAtMs: number
  insertedAtMs: number
  observedAtMs: number
  insertionDispatchMs: number
  pollDispatchMaxMs: number
  lowerBoundMs: number
  upperBoundMs?: number
  polls: number
  outcome: 'completed' | 'timeout'
}

/** 单 fence、1Hz、零等待；GL 完成等待下界从实际插入时刻计算。 */
export class GpuCompletionProbe {
  private sync?: WebGLSync
  private timer?: ReturnType<typeof setTimeout>
  private nextAtMs = -Infinity
  private firstFrameAtMs?: number
  private generation = 0
  private sampleId = 0
  private submission = 0
  private coveredSubmission = 0
  private lastSubmittedAtMs = 0
  private lastVideoGeneration?: number
  private lastFrameSequence?: number
  private coveredVideoGeneration?: number
  private coveredFrameSequence?: number
  private requestedAtMs = 0
  private insertedAtMs = 0
  private insertionCpuMaxMs = 0
  private failureReason?: 'driver' | 'overBudget'
  private submittedAtMs = 0
  private lowerBoundMs = 0
  private pollPlannedAtMs = 0
  private pollDispatchMaxMs = 0
  private polls = 0
  private completed = 0
  private timeouts = 0
  private stopped = false
  private state: 'unavailable' | 'ready' | 'pending' | 'failed' | 'stopped'
  private latest?: GpuCompletionSample
  private readonly upperBound = new LatencyWindow()

  constructor(private readonly gl: WebGL2RenderingContext, private readonly now = () => performance.now(), private readonly warmupMs = 1000) {
    this.state = ['fenceSync', 'clientWaitSync', 'deleteSync', 'flush'].every(key => typeof gl[key as keyof WebGL2RenderingContext] === 'function') ? 'ready' : 'unavailable'
  }

  submit(atMs: number, videoGeneration?: number, frameSequence?: number): void {
    if (!Number.isFinite(atMs) || this.stopped)
      return
    this.submission++
    this.lastSubmittedAtMs = atMs
    this.lastVideoGeneration = videoGeneration
    this.lastFrameSequence = frameSequence
    this.firstFrameAtMs ??= atMs
    if (this.sync || this.timer !== undefined || this.state === 'unavailable' || this.state === 'failed'
      || atMs < this.firstFrameAtMs + this.warmupMs || atMs < this.nextAtMs) {
      return
    }
    this.nextAtMs = atMs + 1000
    this.requestedAtMs = atMs
    this.state = 'pending'
    // 同步绘制和 CPU ACK 返回后独立插入，记录实际覆盖范围及派发误差。
    this.timer = setTimeout(() => this.insert(), 0)
  }

  private insert(): void {
    this.timer = undefined
    if (this.stopped)
      return
    const startedAtMs = this.now()
    this.coveredSubmission = this.submission
    this.submittedAtMs = this.lastSubmittedAtMs
    this.coveredVideoGeneration = this.lastVideoGeneration
    this.coveredFrameSequence = this.lastFrameSequence
    try {
      this.sync = this.gl.fenceSync(this.gl.SYNC_GPU_COMMANDS_COMPLETE, 0) ?? undefined
      if (!this.sync) {
        this.fail()
        return
      }
      this.insertedAtMs = startedAtMs
      this.lowerBoundMs = this.polls = this.pollDispatchMaxMs = 0
      this.gl.flush()
      const insertionCpuMs = this.now() - startedAtMs
      this.insertionCpuMaxMs = Math.max(this.insertionCpuMaxMs, insertionCpuMs)
      if (insertionCpuMs > 4) {
        this.fail('overBudget')
        return
      }
      this.schedulePoll(4)
    }
    catch { this.fail() }
  }

  private schedulePoll(delayMs: number): void {
    this.pollPlannedAtMs = this.now() + delayMs
    this.timer = setTimeout(() => this.poll(), delayMs)
  }

  private poll(): void {
    this.timer = undefined
    if (this.stopped || !this.sync)
      return
    const atMs = this.now()
    this.pollDispatchMaxMs = Math.max(this.pollDispatchMaxMs, atMs - this.pollPlannedAtMs)
    try {
      const result = this.gl.clientWaitSync(this.sync, 0, 0)
      const observedAtMs = this.now()
      this.polls++
      if (observedAtMs - atMs > 4) {
        this.fail('overBudget')
        return
      }
      if (result === this.gl.ALREADY_SIGNALED || result === this.gl.CONDITION_SATISFIED) {
        this.finish(observedAtMs, 'completed')
      }
      else if (result === this.gl.WAIT_FAILED) {
        this.fail()
      }
      else {
        this.lowerBoundMs = Math.max(0, atMs - this.insertedAtMs)
        if (observedAtMs - this.insertedAtMs >= 1000 || this.polls >= 8)
          this.finish(observedAtMs, 'timeout')
        else
          this.schedulePoll(Math.min(250, 4 * 2 ** this.polls))
      }
    }
    catch { this.fail() }
  }

  private finish(observedAtMs: number, outcome: GpuCompletionSample['outcome']): void {
    const upperBoundMs = Math.max(0, observedAtMs - this.submittedAtMs)
    this.latest = { generation: this.generation, sampleId: ++this.sampleId, submission: this.coveredSubmission, videoGeneration: this.coveredVideoGeneration, frameSequence: this.coveredFrameSequence, requestedAtMs: this.requestedAtMs, submittedAtMs: this.submittedAtMs, insertedAtMs: this.insertedAtMs, observedAtMs, insertionDispatchMs: this.insertedAtMs - this.requestedAtMs, pollDispatchMaxMs: this.pollDispatchMaxMs, lowerBoundMs: this.lowerBoundMs, upperBoundMs: outcome === 'completed' ? upperBoundMs : undefined, polls: this.polls, outcome }
    if (outcome === 'completed') {
      this.upperBound.record(upperBoundMs)
      this.completed++
    }
    else { this.timeouts++ }
    this.release()
    this.state = 'ready'
  }

  /** 热路径只读取已有数字事实；派发误差和新鲜度决定反馈资格。 */
  pressureSample(atMs: number, periodMs: number): GpuCompletionSample | undefined {
    const sample = this.latest
    return sample && this.state !== 'failed' && sample.generation === this.generation
      && atMs >= sample.observedAtMs && atMs - sample.observedAtMs <= 2500
      && sample.insertionDispatchMs >= 0 && sample.insertionDispatchMs <= Math.min(20, periodMs)
      && sample.pollDispatchMaxMs <= Math.min(20, periodMs)
      ? sample
      : undefined
  }

  reset(): void {
    this.release()
    this.generation++
    this.latest = undefined
    this.firstFrameAtMs = undefined
    this.nextAtMs = -Infinity
    if (this.state === 'pending')
      this.state = 'ready'
  }

  private release(): void {
    if (this.timer !== undefined)
      clearTimeout(this.timer)
    this.timer = undefined
    const sync = this.sync
    this.sync = undefined
    if (sync)
      this.gl.deleteSync(sync)
  }

  private fail(reason: 'driver' | 'overBudget' = 'driver'): void {
    this.state = 'failed'
    this.failureReason = reason
    this.latest = undefined
    try {
      this.release()
    }
    catch { /* 驱动故障继续归 GL guard。 */ }
  }

  dispose(): void {
    this.stopped = true
    try {
      this.release()
    }
    catch { /* 退出时归还现有句柄。 */ }
    this.state = 'stopped'
  }

  snapshot() {
    return { source: 'webglFenceCompletionBounds' as const, state: this.state, generation: this.generation, fenceCount: Number(this.sync !== undefined), completed: this.completed, timeouts: this.timeouts, insertionCpuMaxMs: this.insertionCpuMaxMs, failureReason: this.failureReason, latest: this.latest ? { ...this.latest } : undefined, upperBound: this.upperBound.snapshot() }
  }
}
