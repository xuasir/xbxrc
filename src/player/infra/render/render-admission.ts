import type { GpuCompletionSample } from './gpu-completion-probe'
import type { ObservedVideoFrameMetadata } from './video-frame-source'

export type RenderAdmissionReason = 'normal' | 'gpuPressure' | 'gpuHealthy' | 'sampleUnavailable' | 'reset'
export type RenderDropReason = 'rateLimited' | 'burst' | 'pressure' | 'stale' | 'identity'
export interface RenderAdmissionObservation {
  policy: 'baseline' | 'gpu-pressure'
  mode: 'normal' | 'pressure'
  reason: RenderAdmissionReason
  generation: number
  sourcePeriodMs: number
  periodSource: 'media' | 'configured'
  admitted: number
  pressureDrops: number
  staleDrops: number
  identityDrops: number
  transitions: number
}

/** Render 执行域内的同步过滤；持帧和 ACK 继续归原有单槽链。 */
export class RenderAdmission {
  lastDropReason?: 'identity' | 'stale'
  private policy: RenderAdmissionObservation['policy'] = 'baseline'
  private mode: RenderAdmissionObservation['mode'] = 'normal'
  private reason: RenderAdmissionReason = 'reset'
  private generation = 0
  private targetFps = 60
  private sourcePeriodMs?: number
  private videoGeneration?: number
  private readerGeneration?: number
  private frameLinkEpoch?: number
  private sequence?: number
  private timestampUs?: number
  private candidateAtMs?: number
  private sourceWidth = 0
  private sourceHeight = 0
  private pixelFormat?: VideoPixelFormat | null
  private sampleId?: number
  private sampleGeneration?: number
  private highSamples = 0
  private healthySamples = 0
  private enteredAtMs = 0
  private credit = 1
  private creditAtMs?: number
  private admitted = 0
  private pressureDrops = 0
  private staleDrops = 0
  private identityDrops = 0
  private transitions = 0

  get enabled(): boolean { return this.policy === 'gpu-pressure' }
  get periodMs(): number { return this.sourcePeriodMs ?? 1000 / Math.max(1, this.targetFps) }

  configure(policy: RenderAdmissionObservation['policy'], targetFps: number): boolean {
    const nextFps = Number.isFinite(targetFps) ? Math.max(0, targetFps) : 60
    if (policy === this.policy && nextFps === this.targetFps)
      return false
    this.policy = policy
    this.targetFps = nextFps
    this.reset()
    return true
  }

  reset(): void {
    this.generation++
    this.sourcePeriodMs = undefined
    this.videoGeneration = this.sequence = this.timestampUs = this.candidateAtMs = undefined
    this.readerGeneration = this.frameLinkEpoch = undefined
    this.sourceWidth = this.sourceHeight = 0
    this.pixelFormat = undefined
    this.clearPressure('reset')
  }

  /** 源代次、尺寸/格式、时间跳变和长暂停共同退役旧压力资格。 */
  prepare(atMs: number, metadata: ObservedVideoFrameMetadata | undefined, frame: VideoFrame | undefined): boolean {
    if (!this.enabled)
      return false
    const timestampUs = frame?.timestamp ?? (metadata?.mediaTime === undefined ? undefined : metadata.mediaTime * 1e6)
    const sourceChanged = (this.videoGeneration !== undefined && metadata?.videoGeneration !== this.videoGeneration)
      || (this.readerGeneration !== undefined && metadata?.readerGeneration !== this.readerGeneration)
      || (this.frameLinkEpoch !== undefined && metadata?.frameLinkEpoch !== this.frameLinkEpoch)
      || (this.sourceWidth > 0 && frame !== undefined && (frame.displayWidth !== this.sourceWidth || frame.displayHeight !== this.sourceHeight || frame.format !== this.pixelFormat))
    const discontinuous = (this.timestampUs !== undefined && timestampUs !== undefined
      && (timestampUs < this.timestampUs || timestampUs - this.timestampUs >= 100000))
    || (this.candidateAtMs !== undefined && (atMs < this.candidateAtMs || atMs - this.candidateAtMs > 1500))
    const changed = sourceChanged || discontinuous
    if (changed)
      this.reset()
    this.videoGeneration = metadata?.videoGeneration
    this.readerGeneration = metadata?.readerGeneration
    this.frameLinkEpoch = metadata?.frameLinkEpoch
    this.candidateAtMs = atMs
    this.timestampUs = timestampUs !== undefined && Number.isFinite(timestampUs) ? timestampUs : undefined
    this.sourceWidth = frame?.displayWidth ?? 0
    this.sourceHeight = frame?.displayHeight ?? 0
    this.pixelFormat = frame?.format
    // 源周期直接消费 Reader 已完成的资格判断，热路径只读取数字事实。
    const sourcePeriodMs = metadata?.sourcePeriodMs
    this.sourcePeriodMs = sourcePeriodMs !== undefined && Number.isFinite(sourcePeriodMs) && sourcePeriodMs > 5 && sourcePeriodMs < 100 ? sourcePeriodMs : undefined
    return changed
  }

  fresh(atMs: number, epochOriginMs: number, metadata?: ObservedVideoFrameMetadata): boolean {
    this.lastDropReason = undefined
    if (!this.enabled)
      return true
    if (metadata && this.sequence !== undefined && metadata.localSequence <= this.sequence) {
      this.identityDrops++
      this.lastDropReason = 'identity'
      return false
    }
    this.sequence = metadata?.localSequence
    const readAt = metadata?.readFinishedAtEpochMs
    const uncertainty = metadata?.clockUncertaintyMs
    const budgetMs = metadata?.deliveryBudgetMs
    // 复用 Reader 校准与预算，只释放已经越过预算的年龄下界。
    if (readAt !== undefined && uncertainty !== undefined && budgetMs !== undefined
      && Number.isFinite(readAt) && Number.isFinite(uncertainty) && Number.isFinite(budgetMs) && Number.isFinite(epochOriginMs) && Number.isFinite(atMs)
      && uncertainty >= 0 && budgetMs > 0 && epochOriginMs + atMs - readAt - uncertainty > budgetMs) {
      this.staleDrops++
      this.lastDropReason = 'stale'
      return false
    }
    return true
  }

  private clearPressure(reason: RenderAdmissionReason): void {
    if (this.mode === 'pressure')
      this.transitions++
    this.mode = 'normal'
    this.reason = reason
    this.highSamples = this.healthySamples = 0
    this.sampleId = this.sampleGeneration = undefined
    this.credit = 1
    this.creditAtMs = undefined
  }

  admit(atMs: number, sample?: GpuCompletionSample): boolean {
    if (!this.enabled) {
      this.admitted++
      return true
    }
    if (!sample || atMs < sample.observedAtMs || atMs - sample.observedAtMs > 2500) {
      this.clearPressure('sampleUnavailable')
    }
    else if (sample.sampleId !== this.sampleId || sample.generation !== this.sampleGeneration) {
      if (this.sampleGeneration !== undefined && sample.generation !== this.sampleGeneration)
        this.clearPressure('reset')
      this.sampleId = sample.sampleId
      this.sampleGeneration = sample.generation
      this.highSamples = sample.lowerBoundMs > this.periodMs * 2 ? this.highSamples + 1 : 0
      this.healthySamples = sample.outcome === 'completed' && sample.lowerBoundMs <= this.periodMs ? this.healthySamples + 1 : 0
      if (this.mode === 'normal' && this.highSamples >= 2) {
        this.mode = 'pressure'
        this.reason = 'gpuPressure'
        this.enteredAtMs = atMs
        this.credit = 1
        this.creditAtMs = undefined
        this.transitions++
      }
      else if (this.mode === 'pressure' && atMs - this.enteredAtMs >= 1000 && this.healthySamples >= 3) {
        this.clearPressure('gpuHealthy')
      }
    }
    if (this.mode === 'pressure') {
      const gap = this.creditAtMs === undefined ? this.periodMs : atMs - this.creditAtMs
      this.creditAtMs = atMs
      // 半周期相位容差覆盖正常抖动，额度最多一帧；长停顿后即时推进。
      this.credit = Math.min(1, this.credit + Math.max(0, gap) / this.periodMs)
      if (this.credit + 0.5 + 1e-6 < 1) {
        this.pressureDrops++
        return false
      }
      this.credit--
    }
    this.admitted++
    return true
  }

  snapshot(): RenderAdmissionObservation {
    return { policy: this.policy, mode: this.mode, reason: this.reason, generation: this.generation, sourcePeriodMs: this.periodMs, periodSource: this.sourcePeriodMs === undefined ? 'configured' : 'media', admitted: this.admitted, pressureDrops: this.pressureDrops, staleDrops: this.staleDrops, identityDrops: this.identityDrops, transitions: this.transitions }
  }
}
