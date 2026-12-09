import type { MediaDiagnosticsOptions, VideoFrameTrackingSource } from '../../domain/media'
import type { DecodedFrameDelivery, DecodedFrameFallback } from './decoded-video-frame-reader'
import type { FrameIdentityReason } from './video-frame-identity-observation'
import type { PixelObservationInput } from './video-frame-pixel-observation'
import { DecodedVideoFrameReader } from './decoded-video-frame-reader'
import { finiteIdentityValue, identityValueState, VideoFrameIdentityObservation } from './video-frame-identity-observation'
import { VideoFramePixelObservation } from './video-frame-pixel-observation'

export interface ObservedVideoFrameMetadata extends Partial<VideoFrameCallbackMetadata> {
  newFrame: boolean
  localSequence: number
  videoGeneration: number
  presentedFramesDelta?: number
  trackingSource: VideoFrameTrackingSource
  receivedAtMs?: number
  readFinishedAtEpochMs?: number
  clockUncertaintyMs?: number
  deliveryBudgetMs?: number
  sourcePeriodMs?: number
  readerGeneration?: number
  frameLinkEpoch?: number
}

type FrameRequest = (atMs: number, metadata?: ObservedVideoFrameMetadata) => void
const sources = new WeakMap<HTMLVideoElement, VideoFrameSource>()
let videoGeneration = 0
const NATIVE_COUNTER_CREDIT_WINDOW_MS = 1000

interface VideoFrameCounter {
  source: 'playbackQuality' | 'webkit'
  frames: number
  playbackQualityTotalFrames?: number
  playbackQualityDroppedFrames?: number
  webkitTotalFrames?: number
  webkitDroppedFrames?: number
}

function readWebkitFrameCounter(video: HTMLVideoElement): VideoFrameCounter | undefined {
  try {
    const webkit = video as HTMLVideoElement & { webkitDecodedFrameCount?: number, webkitDroppedFrameCount?: number }
    const total = webkit.webkitDecodedFrameCount
    const dropped = webkit.webkitDroppedFrameCount ?? 0
    if (total !== undefined && Number.isFinite(total) && Number.isFinite(dropped))
      return { source: 'webkit', frames: Math.max(0, total - dropped), webkitTotalFrames: total, webkitDroppedFrames: dropped }
  }
  catch {
    // 计数读取失败仍由有效 native 身份供帧。
  }
}

/** 浏览器已呈现计数可在 RVFC 合批期间继续推进。 */
function readVideoFrameCounter(video: HTMLVideoElement): VideoFrameCounter | undefined {
  let qualityFrames: number | undefined
  let playbackQualityTotalFrames: number | undefined
  let playbackQualityDroppedFrames: number | undefined
  try {
    const quality = video.getVideoPlaybackQuality?.()
    if (quality && Number.isFinite(quality.totalVideoFrames) && Number.isFinite(quality.droppedVideoFrames)) {
      qualityFrames = Math.max(0, quality.totalVideoFrames - quality.droppedVideoFrames)
      playbackQualityTotalFrames = quality.totalVideoFrames
      playbackQualityDroppedFrames = quality.droppedVideoFrames
    }
  }
  catch {
    // 部分 WebView 只有 WebKit 计数可用，继续沿同一帧源读取。
  }
  if (qualityFrames !== undefined && qualityFrames > 0)
    return { source: 'playbackQuality', frames: qualityFrames, playbackQualityTotalFrames, playbackQualityDroppedFrames }
  const webkit = readWebkitFrameCounter(video)
  if (webkit)
    return { ...webkit, playbackQualityTotalFrames, playbackQualityDroppedFrames }
  return qualityFrames === undefined ? undefined : { source: 'playbackQuality', frames: qualityFrames, playbackQualityTotalFrames, playbackQualityDroppedFrames }
}

/** 同一 video 的原始 metadata 和最新帧轮询共用帧身份、消费者与取消代际。 */
class VideoFrameSource {
  private readonly pending = new Map<number, { callback: FrameRequest, render?: boolean, onFailure?: (reason: DecodedFrameFallback) => void }>()
  private decodedReader?: DecodedVideoFrameReader
  private externalDecodedRenderers = 0
  private decodedFrame?: VideoFrame
  private renderFrame?: ObservedVideoFrameMetadata
  private renderSequence = 0
  private nextRequest = 0
  private frameSequence = 0
  private lastPresentedFrames?: number
  private lastMediaTime?: number
  private counter?: VideoFrameCounter
  private counterSource?: VideoFrameCounter['source']
  private uncountedNativeFrames = 0
  private nativeCreditStartedAtMs?: number
  private counterProgressAtMs?: number
  private expiredNativeFramesTotal = 0
  private nativeCreditWindowExpirationCount = 0
  private polledFramesSinceNative = 0
  private epoch = 0
  private nativeHandle?: number
  private animationHandle?: number
  private presentationWatchdog?: ReturnType<typeof setTimeout>
  private lastNativeCallbackAtMs?: number
  private nativeStalled = false
  private timeUpdateBound = false
  private nativeCallbackCount = 0
  private polledFrameCount = 0
  private readonly identityObservation = new VideoFrameIdentityObservation()
  private readonly pixelObservation: VideoFramePixelObservation
  private pixelDiagnosticsEnabled = false
  private diagnosticRtpTimestamp?: number
  readonly videoGeneration = ++videoGeneration
  lastFrame?: ObservedVideoFrameMetadata
  get lastRenderFrame(): ObservedVideoFrameMetadata | undefined {
    return this.renderFrame
  }

  get renderSource(): VideoFrame | undefined {
    return this.decodedFrame
  }

  get renderSize() {
    return { width: this.decodedFrame?.displayWidth ?? 0, height: this.decodedFrame?.displayHeight ?? 0 }
  }

  get renderSupply() {
    return { renderFrameSource: this.decodedReader?.mode ?? 'presentation', renderFrameFallbackReason: this.decodedReader?.fallbackReason, decodedFramesReceived: this.decodedReader?.receivedFrames ?? 0, decodedFrameSupply: this.decodedReader?.snapshot() }
  }

  private readonly onTimeUpdate = () => {
    this.observe(performance.now(), 'timeupdate')
    this.schedule()
  }

  snapshotResources() {
    return { videoGeneration: this.videoGeneration, renderFrameSource: this.decodedReader?.mode ?? 'presentation', renderFrameFallbackReason: this.decodedReader?.fallbackReason, decodedFramesReceived: this.decodedReader?.receivedFrames ?? 0, decodedFrameReaders: Number(this.decodedReader !== undefined && this.decodedReader.mode !== 'presentation'), retainedDecodedFrames: Number(this.decodedFrame !== undefined), renderFrameTimestampUs: this.decodedFrame?.timestamp, frameRequests: this.pending.size, framePreparationRequests: 0, nativeFrameCallbacks: Number(this.nativeHandle !== undefined), animationCallbacks: Number(this.animationHandle !== undefined), localSequence: this.frameSequence, frameCounterSource: this.counterSource, nativeCallbackCount: this.nativeCallbackCount, polledFrameCount: this.polledFrameCount, uncountedNativeFrames: this.uncountedNativeFrames, expiredNativeFramesTotal: this.expiredNativeFramesTotal, nativeCreditWindowExpirationCount: this.nativeCreditWindowExpirationCount, nativeCounterCreditWindowMs: NATIVE_COUNTER_CREDIT_WINDOW_MS, ...this.pixelObservation.snapshotResources() }
  }

  snapshotDiagnostics(options?: MediaDiagnosticsOptions) {
    // 常规trace只开启数值取证；像素导入与shader准备由显式诊断请求启用。
    if (options?.videoPixels !== undefined && options.videoPixels !== this.pixelDiagnosticsEnabled) {
      this.pixelDiagnosticsEnabled = options.videoPixels
      if (!options.videoPixels)
        this.pixelObservation.reset()
    }
    return { videoGeneration: this.videoGeneration, localSequence: this.frameSequence, ...this.identityObservation.snapshot(), videoPixels: { ...this.pixelObservation.snapshot(), enabled: this.pixelDiagnosticsEnabled } }
  }

  constructor(private readonly video: HTMLVideoElement) {
    this.pixelObservation = new VideoFramePixelObservation(video, input => this.pixelIdentityCurrent(input))
    this.counter = readVideoFrameCounter(video)
    this.counterSource = this.counter?.source
    if (typeof video.requestVideoFrameCallback !== 'function')
      this.lastMediaTime = video.currentTime
  }

  request(callback: FrameRequest): number {
    const id = ++this.nextRequest
    this.pending.set(id, { callback })
    this.schedule()
    return id
  }

  /** 外部 Render Worker 的直接供给沿用原 RVFC 观察节拍。 */
  retainExternalDecodedRenderer(): () => void {
    this.externalDecodedRenderers++
    this.schedule()
    let active = true
    return () => {
      if (active) {
        active = false
        this.externalDecodedRenderers--
        this.schedule()
      }
    }
  }

  requestRender(callback: FrameRequest, onFailure?: (reason: DecodedFrameFallback) => void): number {
    const id = ++this.nextRequest
    this.pending.set(id, { callback, render: true, onFailure })
    if (!this.decodedReader) {
      this.renderSequence = Math.max(this.renderSequence, this.lastFrame?.localSequence ?? 0)
      // 构造时的能力失败延后通知，确保reader归属与消费者句柄已登记。
      const reader = new DecodedVideoFrameReader(this.video, (frame, delivery) => this.observeDecoded(frame, delivery), (reason) => {
        queueMicrotask(() => {
          if (this.decodedReader === reader)
            this.failRenderRequests(reason)
        })
      })
      this.decodedReader = reader
    }
    else if (this.decodedReader.fallbackReason) {
      const reader = this.decodedReader
      queueMicrotask(() => {
        if (this.decodedReader === reader && reader.fallbackReason)
          this.failRenderRequests(reader.fallbackReason)
      })
    }
    this.schedule()
    return id
  }

  private failRenderRequests(reason: DecodedFrameFallback): void {
    this.releaseDecodedFrame()
    const requests = [...this.pending.entries()].filter(([, request]) => request.render)
    for (const [id] of requests)
      this.pending.delete(id)
    for (const [, request] of requests) {
      try {
        request.onFailure?.(reason)
      }
      catch (error) {
        if (typeof reportError === 'function')
          reportError(error)
      }
    }
    this.schedule()
  }

  private observeDecoded(frame: VideoFrame, delivery: DecodedFrameDelivery): void {
    if (![...this.pending.values()].some(request => request.render)) {
      frame.close()
      return
    }
    // 每次reader交付拥有独立帧身份；WebKit实机timestamp可持续为0，仅作诊断。
    const previous = this.decodedFrame
    this.decodedFrame = frame
    const metadata: ObservedVideoFrameMetadata = { newFrame: true, trackingSource: 'decodedFrame', localSequence: ++this.renderSequence, videoGeneration: this.videoGeneration, mediaTime: frame.timestamp / 1e6, ...delivery }
    this.renderFrame = metadata
    this.notify(performance.now(), metadata)
    previous?.close()
  }

  private releaseDecodedFrame(): void {
    this.decodedFrame?.close()
    this.decodedFrame = undefined
    this.renderFrame = undefined
  }

  cancel(id: number): void {
    this.pending.delete(id)
    if (![...this.pending.values()].some(request => request.render)) {
      this.decodedReader?.dispose()
      this.decodedReader = undefined
      this.releaseDecodedFrame()
    }
    if (this.pending.size === 0)
      this.cancelScheduled()
  }

  private pixelIdentityCurrent(input: PixelObservationInput): boolean {
    const counter = readVideoFrameCounter(this.video)
    return this.pending.size > 0 && input.epoch === this.epoch
      && input.localSequence === this.frameSequence && input.nativeCallbackCount === this.nativeCallbackCount
      && counter?.source === input.counterSource && counter?.frames === input.counterFrames
  }

  private cancelScheduled(): void {
    this.cancelPresentationCallbacks()
    // 消费者中断后从当前帧恢复，抵扣资格只覆盖连续观察期间。
    this.uncountedNativeFrames = this.polledFramesSinceNative = 0
    this.nativeCreditStartedAtMs = this.counterProgressAtMs = undefined
    this.identityObservation.resetTimingBaseline()
    this.pixelObservation.reset()
    this.pixelDiagnosticsEnabled = false
    this.epoch++
  }

  private cancelPresentationCallbacks(): void {
    if (this.nativeHandle !== undefined)
      this.video.cancelVideoFrameCallback?.(this.nativeHandle)
    if (this.animationHandle !== undefined)
      cancelAnimationFrame(this.animationHandle)
    if (this.timeUpdateBound) {
      this.video.removeEventListener?.('timeupdate', this.onTimeUpdate)
      this.timeUpdateBound = false
    }
    this.nativeHandle = this.animationHandle = undefined
    if (this.presentationWatchdog !== undefined)
      clearTimeout(this.presentationWatchdog)
    this.presentationWatchdog = undefined
    this.lastNativeCallbackAtMs = undefined
    this.nativeStalled = false
  }

  private schedule(): void {
    if (this.pending.size === 0) {
      this.cancelScheduled()
      return
    }
    if (![...this.pending.values()].some(request => !request.render) && !this.pixelDiagnosticsEnabled && this.decodedReader?.mode !== 'initializing') {
      this.cancelPresentationCallbacks()
      return
    }
    const epoch = this.epoch
    const direct = this.externalDecodedRenderers > 0 || (this.decodedReader !== undefined && this.decodedReader.mode !== 'presentation')
    if (typeof this.video.requestVideoFrameCallback === 'function') {
      if (direct && this.presentationWatchdog === undefined) {
        this.lastNativeCallbackAtMs ??= performance.now()
        this.presentationWatchdog = setTimeout(() => {
          this.presentationWatchdog = undefined
          if (epoch !== this.epoch)
            return
          this.nativeStalled = performance.now() - (this.lastNativeCallbackAtMs ?? performance.now()) >= 250
          this.schedule()
        }, 250)
      }
      if (this.nativeHandle === undefined) {
        this.nativeHandle = this.video.requestVideoFrameCallback((atMs, metadata) => {
          if (epoch !== this.epoch)
            return
          this.nativeHandle = undefined
          // 外部Worker和内置Reader共用回调事实，看门狗按最近实际到达计龄。
          if (direct)
            this.lastNativeCallbackAtMs = performance.now()
          this.nativeStalled = false
          if (direct && this.animationHandle !== undefined) {
            cancelAnimationFrame(this.animationHandle)
            this.animationHandle = undefined
          }
          this.nativeCallbackCount++
          this.observe(atMs, 'videoFrameCallback', metadata)
          this.schedule()
        })
      }
    }
    else if (!this.timeUpdateBound) {
      this.video.addEventListener?.('timeupdate', this.onTimeUpdate)
      this.timeUpdateBound = true
    }
    const needsPolling = !direct || typeof this.video.requestVideoFrameCallback !== 'function' || this.nativeStalled
    if (!needsPolling && this.animationHandle !== undefined) {
      cancelAnimationFrame(this.animationHandle)
      this.animationHandle = undefined
    }
    if (needsPolling && this.animationHandle === undefined && typeof requestAnimationFrame === 'function') {
      this.animationHandle = requestAnimationFrame((atMs) => {
        if (epoch !== this.epoch)
          return
        this.animationHandle = undefined
        this.observe(atMs, 'animationFrame')
        this.schedule()
      })
    }
  }

  private observe(atMs: number, trackingSource: VideoFrameTrackingSource, metadata?: VideoFrameCallbackMetadata): void {
    if (this.pending.size === 0)
      return
    const callbackEnteredAtMs = this.identityObservation.enabled ? performance.now() : undefined
    const counter = readVideoFrameCounter(this.video)
    this.counterSource = counter?.source
    const sameCounter = counter?.source === this.counter?.source
    const uncountedNativeBefore = this.uncountedNativeFrames
    const polledAdvanceBefore = this.polledFramesSinceNative
    const previousMediaTime = this.lastMediaTime
    const counterDelta = counter && sameCounter && this.counter && counter.frames >= this.counter.frames
      ? counter.frames - this.counter.frames
      : undefined
    const counterReset = Boolean(counter && (!sameCounter || (this.counter && counter.frames < this.counter.frames)))
    const nativeReset = metadata?.presentedFrames !== undefined && this.lastPresentedFrames !== undefined && metadata.presentedFrames < this.lastPresentedFrames
    if (counterReset || nativeReset) {
      this.uncountedNativeFrames = 0
      this.polledFramesSinceNative = 0
      this.nativeCreditStartedAtMs = undefined
      this.counterProgressAtMs = atMs
    }
    const nativeDelta = metadata?.presentedFrames !== undefined && this.lastPresentedFrames !== undefined
      ? metadata.presentedFrames >= this.lastPresentedFrames ? metadata.presentedFrames - this.lastPresentedFrames : 1
      : undefined
    const mediaTime = metadata?.mediaTime ?? (typeof this.video.requestVideoFrameCallback === 'function' ? undefined : this.video.currentTime)
    const advance = counter && counter.frames > 0 ? counterDelta ?? 1 : 0
    this.counterProgressAtMs ??= atMs
    const counterProgressAgeMs = atMs - this.counterProgressAtMs
    const counterWindowExpired = counterProgressAgeMs > NATIVE_COUNTER_CREDIT_WINDOW_MS
    const nativeCreditWindowExpired = counterWindowExpired
      || (this.nativeCreditStartedAtMs !== undefined && atMs - this.nativeCreditStartedAtMs > NATIVE_COUNTER_CREDIT_WINDOW_MS)
    const expiredNativeFrames = nativeCreditWindowExpired ? this.uncountedNativeFrames : 0
    if (nativeCreditWindowExpired) {
      this.uncountedNativeFrames = 0
      this.nativeCreditStartedAtMs = undefined
      this.expiredNativeFramesTotal += expiredNativeFrames
      this.nativeCreditWindowExpirationCount += Number(expiredNativeFrames > 0)
    }
    if (advance > 0)
      this.counterProgressAtMs = atMs
    const credited = Math.min(advance, this.uncountedNativeFrames)
    this.uncountedNativeFrames -= credited
    if (this.uncountedNativeFrames === 0)
      this.nativeCreditStartedAtMs = undefined
    const counterAdvance = advance - credited
    let presentedFramesDelta = counter ? counterAdvance : undefined
    let newFrame = counterAdvance > 0
    let nativeNewFrame = false
    let nativeFrames = 0
    let nativeAdvance = 0
    let creditedPollFrames = 0
    let expiredPollFrames = 0
    if (trackingSource === 'videoFrameCallback') {
      nativeNewFrame = metadata?.presentedFrames !== undefined
        ? this.lastPresentedFrames === undefined || (nativeDelta ?? 0) > 0
        : mediaTime === undefined || this.lastMediaTime === undefined || mediaTime !== this.lastMediaTime
      // 轮询交付额度只覆盖相邻有效 native 身份之间的窗口。
      // 每次新身份结算后释放剩余额度；首次计数只代表当前一帧。
      nativeFrames = nativeNewFrame ? nativeDelta ?? (metadata?.presentedFrames === 0 ? 0 : 1) : 0
      creditedPollFrames = Math.min(nativeFrames, this.polledFramesSinceNative)
      nativeAdvance = nativeFrames - creditedPollFrames
      if (nativeNewFrame) {
        expiredPollFrames = this.polledFramesSinceNative - creditedPollFrames
        this.polledFramesSinceNative = 0
      }
      // 播放计数长期停滞或余额跨窗时重新对齐，资格只承接短时晚到批次。
      if (this.counter && (!counterWindowExpired || advance > 0) && (this.lastFrame !== undefined || this.counter.frames === 0)) {
        this.uncountedNativeFrames += Math.max(0, nativeAdvance - counterAdvance)
        if (this.uncountedNativeFrames > 0)
          this.nativeCreditStartedAtMs ??= atMs
      }
      presentedFramesDelta = Math.max(counterAdvance, nativeAdvance)
      newFrame ||= nativeAdvance > 0 || (nativeNewFrame && this.lastFrame === undefined)
    }
    else if (counter) {
      // 只有实际轮询交付建立额度，RVFC 入口读取计数只更新基线。
      this.polledFramesSinceNative += counterAdvance
    }
    else {
      newFrame = counter === undefined && mediaTime !== undefined && Number.isFinite(mediaTime) && mediaTime !== this.lastMediaTime
    }
    if (this.identityObservation.enabled) {
      const nativeState = identityValueState(metadata?.presentedFrames, this.lastPresentedFrames)
      const mediaTimeState = identityValueState(mediaTime, previousMediaTime)
      const reason: FrameIdentityReason = newFrame
        ? counterAdvance > 0 ? 'counterAdvanced' : nativeAdvance > 0 ? 'nativeAdvanced' : nativeNewFrame ? 'initialNativeFrame' : 'mediaTimeAdvanced'
        : trackingSource === 'videoFrameCallback'
          ? nativeNewFrame && nativeFrames > 0 && nativeAdvance === 0 ? 'pollAlreadyDelivered' : metadata?.presentedFrames !== undefined ? 'nativeCounterUnchanged' : mediaTime === undefined ? 'identityUnavailable' : 'mediaTimeUnchanged'
          : advance > 0 && credited >= advance ? 'nativeAlreadyDelivered' : counter ? 'counterUnchanged' : mediaTime === undefined ? 'identityUnavailable' : 'mediaTimeUnchanged'
      this.identityObservation.count(trackingSource, newFrame, reason, nativeState === 'unchanged' && mediaTimeState === 'advanced')
      const timing = this.identityObservation.recordTiming(trackingSource, atMs, callbackEnteredAtMs!, counterDelta, counterProgressAgeMs, counterReset)
      if (this.identityObservation.shouldSample(atMs, newFrame)) {
        // 主计数复用本次读取；备用 WebKit 计数只在既有有界 dev 采样读取。
        const webkit = counter?.source === 'webkit' ? counter : counter?.source === 'playbackQuality' && counter.frames > 0 ? readWebkitFrameCounter(this.video) : undefined
        const pairedCounters = this.identityObservation.pairCounters(performance.now(), {
          playbackQualityTotalFrames: finiteIdentityValue(counter?.playbackQualityTotalFrames),
          playbackQualityDroppedFrames: finiteIdentityValue(counter?.playbackQualityDroppedFrames),
          playbackQualityFrames: finiteIdentityValue(counter?.playbackQualityTotalFrames !== undefined && counter?.playbackQualityDroppedFrames !== undefined
            ? Math.max(0, counter.playbackQualityTotalFrames - counter.playbackQualityDroppedFrames)
            : undefined),
          webkitTotalFrames: finiteIdentityValue(webkit?.webkitTotalFrames),
          webkitDroppedFrames: finiteIdentityValue(webkit?.webkitDroppedFrames),
          webkitFrames: finiteIdentityValue(webkit?.frames),
        })
        this.identityObservation.capture({
          atMs,
          ...timing,
          pairedCounters,
          trackingSource,
          newFrame,
          reason,
          localSequence: this.frameSequence + Number(newFrame),
          nativePresentedFrames: finiteIdentityValue(metadata?.presentedFrames),
          previousNativePresentedFrames: finiteIdentityValue(this.lastPresentedFrames),
          nativeDelta: finiteIdentityValue(nativeDelta),
          rawNativeDelta: finiteIdentityValue(metadata?.presentedFrames !== undefined && this.lastPresentedFrames !== undefined ? metadata.presentedFrames - this.lastPresentedFrames : undefined),
          nativeState,
          mediaTime: finiteIdentityValue(mediaTime),
          previousMediaTime: finiteIdentityValue(previousMediaTime),
          mediaTimeDelta: finiteIdentityValue(mediaTime !== undefined && previousMediaTime !== undefined ? mediaTime - previousMediaTime : undefined),
          mediaTimeState,
          presentationTime: finiteIdentityValue(metadata?.presentationTime),
          expectedDisplayTime: finiteIdentityValue(metadata?.expectedDisplayTime),
          rtpTimestamp: finiteIdentityValue(metadata?.rtpTimestamp),
          previousRtpTimestamp: finiteIdentityValue(this.diagnosticRtpTimestamp),
          rtpTimestampState: identityValueState(metadata?.rtpTimestamp, this.diagnosticRtpTimestamp),
          counterSource: counter?.source,
          counterFrames: finiteIdentityValue(counter?.frames),
          previousCounterFrames: finiteIdentityValue(this.counter?.frames),
          previousCounterSource: this.counter?.source,
          counterDelta: finiteIdentityValue(counterDelta),
          counterReset,
          nativeReset,
          counterAdvance: finiteIdentityValue(counterAdvance),
          nativeAdvance: finiteIdentityValue(nativeAdvance),
          creditedNativeFrames: finiteIdentityValue(credited),
          expiredNativeFrames,
          nativeCreditWindowExpired,
          counterProgressAgeMs: finiteIdentityValue(counterProgressAgeMs),
          presentedFramesDelta: finiteIdentityValue(presentedFramesDelta),
          uncountedNativeBefore: finiteIdentityValue(uncountedNativeBefore),
          uncountedNativeAfter: finiteIdentityValue(this.uncountedNativeFrames),
          polledAdvanceBefore: finiteIdentityValue(polledAdvanceBefore),
          polledAdvanceAfter: finiteIdentityValue(this.polledFramesSinceNative),
          creditedPollFrames,
          expiredPollFrames,
        })
      }
      if (trackingSource === 'videoFrameCallback')
        this.diagnosticRtpTimestamp = metadata?.rtpTimestamp
    }
    // 暂时缺证保留上一计数基线，恢复后继续抵扣已由 RVFC 交付的帧。
    this.counter = counter ?? this.counter
    if (metadata?.presentedFrames !== undefined)
      this.lastPresentedFrames = metadata.presentedFrames
    if (mediaTime !== undefined)
      this.lastMediaTime = mediaTime
    const pixelInput: PixelObservationInput | undefined = this.pixelDiagnosticsEnabled
      ? { enteredAtMs: callbackEnteredAtMs!, trackingSource, newFrame, localSequence: this.frameSequence + Number(newFrame), nativeCallbackCount: this.nativeCallbackCount, counterSource: counter?.source, counterFrames: counter?.frames, counterReset: counterReset || nativeReset, counterPaired: advance > 0 && credited === advance, epoch: this.epoch }
      : undefined
    // 重复轮询保持等待；原始 RVFC metadata 继续交给协议与诊断消费者。
    if (!newFrame && trackingSource !== 'videoFrameCallback') {
      if (pixelInput)
        this.pixelObservation.observe(pixelInput)
      return
    }
    if (newFrame && trackingSource === 'animationFrame')
      this.polledFrameCount++
    const observed: ObservedVideoFrameMetadata = { ...metadata, mediaTime, presentedFramesDelta, trackingSource, newFrame, localSequence: this.frameSequence += Number(newFrame), videoGeneration: this.videoGeneration }
    this.notify(atMs, observed)
    // 先交付最新候选，再采集低频像素；消费者关闭后保持取消代际。
    if (pixelInput && this.pending.size > 0 && pixelInput.epoch === this.epoch)
      this.pixelObservation.observe(pixelInput)
  }

  private notify(atMs: number, observed: ObservedVideoFrameMetadata): void {
    const decoded = observed.trackingSource === 'decodedFrame'
    if (observed.newFrame && !decoded) {
      this.decodedReader?.observeMediaProgress()
      this.lastFrame = observed
    }
    for (const id of [...this.pending.keys()]) {
      const request = this.pending.get(id)
      if (!request || decoded !== Boolean(request.render))
        continue
      this.pending.delete(id)
      try {
        request.callback(atMs, observed)
      }
      catch (error) {
        if (typeof reportError === 'function')
          reportError(error)
      }
    }
  }
}

export function getVideoFrameSource(video: HTMLVideoElement): VideoFrameSource {
  let source = sources.get(video)
  if (!source) {
    source = new VideoFrameSource(video)
    sources.set(video, source)
  }
  return source
}
