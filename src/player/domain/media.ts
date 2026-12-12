import type { LatencySummary } from '../../shared/latency-window'
import type { RenderExecutionObservation } from '../infra/render/render-observation'
import type { BrowserAudioStatsSummary, BrowserStatsWindowSummary } from './stats'

export interface DecodedFrameClockObservation {
  state: 'calibrated' | 'expired' | 'uncalibrated'
  probes?: number
  samples: number
  rejected: number
  offsetMs?: number
  uncertaintyMs?: number
  ageMs?: number
}

export interface FrameSupplyAnomaly {
  sequence: number
  atMs: number
  startup: boolean
  reasons: string[]
  times: number[]
  offsetMs?: number
  uncertaintyMs?: number
  severityMs?: number
  mainThread?: MainThreadSupplyObservation
}

export interface MainThreadSupplyObservation {
  readerScope: 'main-thread' | 'worker'
  observedAtEpochMs: number
  taskState: 'unavailable' | 'observing' | 'failed' | 'stopped'
  dispatchSamples: number
  dispatchSpanMs?: number
  dispatchMaxMs?: number
  dispatchLowerBoundMs?: number
  uncertaintyMs?: number
  longTaskCount: number
  longTaskOverlapMs: number
  longTasks: Array<{ atMs: number, durationMs: number }>
}

export interface FrameSupplyPeak extends FrameSupplyAnomaly {
  windowStartMs: number
  windowEndMs: number
  closed: boolean
}

export interface FrameSupplyDiagnosticsObservation {
  count: number
  suppressed: number
  taskState: 'unavailable' | 'observing' | 'failed' | 'stopped'
  samples: Array<FrameSupplyAnomaly & { longTasks: Array<{ atMs: number, durationMs: number }> }>
  peaks?: Array<FrameSupplyPeak & { longTasks: Array<{ atMs: number, durationMs: number }> }>
}

export interface RendererTiming {
  duration: LatencySummary
  upload: LatencySummary
  submit: LatencySummary
  interval: LatencySummary
  receiveToSubmit?: LatencySummary
  readToSubmit?: LatencySummary
}

export interface DecodedFrameSupplyObservation {
  schemaVersion: 1
  readerGeneration?: number
  clockDomain: 'performanceEpoch'
  observedAtMs: number
  receivedMessages: number
  deliveredFrames: number
  staleFrameDropCount: number
  invalidClockCount: number
  unknownClockCount?: number
  adjustedClockCount?: number
  invalidClockReasons?: Record<string, number>
  clock?: DecodedFrameClockObservation
  diagnostics?: FrameSupplyDiagnosticsObservation
  ackDeliveryStatus?: 'valid' | 'uncertaintyClamped' | 'uncalibrated' | 'invalid'
  framePixelFormat?: VideoPixelFormat | null
  frameTimestampUs?: number
  timestampOrder?: {
    checked: number
    duplicates: number
    regressions: number
    maxRegressionUs?: number
    lastRegression?: [sequence: number, previousTimestampUs: number, timestampUs: number]
  }
  frameDurationUs?: number | null
  budgetQualification?: { source: 'timestamp' | 'duration' | 'unknown', samples: number, qualified: boolean }
  mediaAge?: { state: 'unknown' | 'warming' | 'relative', lowerBoundMs?: number, catchup?: boolean, timestampUs?: number, observedAtMs: number }
  mediaAgeDropCount?: number
  deliveryBudgetMs: number
  workerReadFrames: number
  workerSentFrames: number
  workerOverwriteCount: number
  workerAckCount: number
  lastReadSequence?: number
  receiveAgeMs?: number
  workerObservationAgeMs?: number
  timing: Record<'readWait' | 'pendingWait' | 'transfer' | 'consume' | 'receiveInterval' | 'ackRoundTrip' | 'ackDelivery', LatencySummary>
}

export interface RendererExecutionPlanObservation {
  programKey: string
  passes: 1 | 2
  uploadStrategy: 'texImage2D'
  videoImportY?: 'upload' | 'sample'
  cachedPrograms: number
  programCompilations: number
  intermediateTarget: {
    precision: 'none' | 'float16' | 'unorm8'
    width: number
    height: number
    allocatedBytes: number
  }
}

export interface RendererGpuTiming {
  source: 'EXT_disjoint_timer_query_webgl2'
  scope?: 'glCommandRange'
  stage?: 'full' | 'drawOnly'
  state: 'unavailable' | 'ready' | 'pending' | 'disjoint' | 'failed'
  sampledAtMs?: number
  disjointCount: number
  queryCount: number
  duration: LatencySummary
  completion?: {
    source: 'webglFenceCompletionBounds'
    state: 'unavailable' | 'ready' | 'pending' | 'failed' | 'stopped'
    fenceCount: number
    completed: number
    timeouts: number
    insertionCpuMaxMs?: number
    failureReason?: 'driver' | 'overBudget'
    latest?: { submittedAtMs: number, insertedAtMs?: number, observedAtMs: number, lowerBoundMs: number, upperBoundMs?: number, polls: number, generation?: number, sampleId?: number, submission?: number, videoGeneration?: number, frameSequence?: number, requestedAtMs?: number, insertionDispatchMs?: number, pollDispatchMaxMs?: number, outcome?: 'completed' | 'timeout' }
    upperBound: LatencySummary
  }
}

export interface MediaDiagnosticsOptions {
  videoPixels?: boolean
}

export type VideoFit = 'Contain' | 'Stretch' | 'Zoom' | string

export type RendererFallbackReason = 'performance' | 'unsupported' | 'failed'

export type VideoFrameTrackingSource = 'videoFrameCallback' | 'animationFrame' | 'timeupdate' | 'decodedFrame'

export type VideoFrameSourceFpsUnavailableReason
  = | 'mediaTimeMissing'
    | 'nonNativeObservation'
    | 'nativeCounterUnchanged'
    | 'nativeCounterReset'
    | 'noPriorMediaTime'
    | 'mediaTimeDeltaTooSmall'
    | 'mediaTimeDeltaTooLarge'
    | 'sourceFpsOutOfRange'

export interface PresentedVideoFrameMetadata {
  videoGeneration?: number
  localSequence?: number
  observedAtMs?: number
  newFrame?: boolean
  presentedFrames?: number
  callbackIntervalMs?: number
  presentedFramesDelta?: number
  mediaTimeDeltaSec?: number
  expectedDisplayLeadMs?: number
  rawSourceFpsEstimate?: number
  sourceFpsEstimate?: number
  sourceFpsClock?: 'mediaTime' | 'rtpTimestamp'
  sourceFrameIntervalMs?: number
  sourceFpsUnavailableReason?: VideoFrameSourceFpsUnavailableReason
  trackingSource?: VideoFrameTrackingSource | 'metalPresented'
  /** 原生帧生成启用时区分真实原帧与插值生成帧；缺省视为 original。 */
  frameKind?: 'original' | 'generated'
  droppedLike: boolean
}

export interface RendererPresentTarget {
  outputWidth: number
  outputHeight: number
  viewportWidthCss: number
  viewportHeightCss: number
  displayWidthCss: number
  displayHeightCss: number
  devicePixelRatio: number
  fullscreen: boolean
  refreshRateHz?: number
  sourceWidth: number
  sourceHeight: number
}

/** 仅描述 renderer attach 所需的最小合同；策略字段留在 RendererRuntimeConfig。 */
export interface RendererAttachSpec {
  kind: 'video' | 'webgl2' | 'webgl2_sr'
  targetFps: number
  format: VideoFit
  brightness: number
  contrast: number
  saturation: number
  processing?: 'usm' | 'cas'
  processingMode?: 'quality' | 'performance'
  shaderPreset?: 'clarityL0' | 'clarityL1' | 'clarityL2' | 'clarityL3'
  sharpenStrength?: number
  presentTarget?: RendererPresentTarget
  sr?: {
    outputWidth: number
    outputHeight: number
    rcasStops: number
  }
}

/** 将 attach 合同合并进 runtime config，供 WebGL / SR renderer 读取尺寸与管线字段。 */
export function mergeRendererConfigWithAttachSpec(
  config: RendererRuntimeConfig,
  attach: RendererAttachSpec,
): RendererRuntimeConfig {
  const pipelineType: RendererRuntimeConfig['pipelineType'] = attach.kind === 'video' ? 'video' : 'webgl2'
  const mode: RendererRuntimeConfig['mode'] = attach.kind === 'video' ? 'native' : 'webgl2'
  return {
    ...config,
    targetFps: attach.targetFps,
    format: attach.format,
    brightness: attach.brightness,
    contrast: attach.contrast,
    saturation: attach.saturation,
    processing: attach.processing ?? config.processing,
    processingMode: attach.processingMode ?? config.processingMode,
    shaderPreset: attach.shaderPreset ?? config.shaderPreset,
    sharpness: attach.kind === 'video' ? 0 : config.sharpness,
    sharpenStrength: attach.kind === 'video' ? 0 : attach.sharpenStrength ?? config.sharpenStrength,
    debanding: attach.kind !== 'video' && config.debanding === true,
    pipelineType,
    mode,
    superResolutionEnabled: attach.kind === 'webgl2_sr',
    superResolutionOutputWidth: attach.sr?.outputWidth,
    superResolutionOutputHeight: attach.sr?.outputHeight,
    superResolutionRcasStops: attach.sr?.rcasStops,
    renderOutputWidth: attach.presentTarget?.outputWidth,
    renderOutputHeight: attach.presentTarget?.outputHeight,
    renderViewportWidth: attach.presentTarget?.viewportWidthCss,
    renderViewportHeight: attach.presentTarget?.viewportHeightCss,
    renderDisplayWidth: attach.presentTarget?.displayWidthCss,
    renderDisplayHeight: attach.presentTarget?.displayHeightCss,
    renderDevicePixelRatio: attach.presentTarget?.devicePixelRatio,
    renderDisplayFullscreen: attach.presentTarget?.fullscreen,
    renderDisplayRefreshHz: attach.presentTarget?.refreshRateHz,
    renderSourceWidth: attach.presentTarget?.sourceWidth,
    renderSourceHeight: attach.presentTarget?.sourceHeight,
  }
}

export function deriveRendererAttachSpec(config: RendererRuntimeConfig): RendererAttachSpec {
  let base: 'video' | 'webgl2' = 'video'
  if (!config.enabled) {
    base = 'video'
  }
  else if (config.pipelineType === 'video') {
    base = 'video'
  }
  else if (config.pipelineType === 'webgl2') {
    base = 'webgl2'
  }
  else {
    base = config.mode === 'webgl2' ? 'webgl2' : 'video'
  }
  const kind: RendererAttachSpec['kind'] = base === 'webgl2'
    && config.superResolutionEnabled === true
    && config.superResolutionInactiveAfterFailure !== true
    ? 'webgl2_sr'
    : base
  const sr = kind === 'webgl2_sr'
    && config.superResolutionOutputWidth !== undefined
    && config.superResolutionOutputHeight !== undefined
    ? {
        outputWidth: config.superResolutionOutputWidth,
        outputHeight: config.superResolutionOutputHeight,
        rcasStops: config.superResolutionRcasStops ?? 0.88,
      }
    : undefined
  return {
    kind,
    targetFps: config.targetFps,
    format: config.format,
    brightness: config.brightness,
    contrast: config.contrast,
    saturation: config.saturation,
    processing: config.processing,
    processingMode: config.processingMode,
    shaderPreset: config.shaderPreset,
    sharpenStrength: config.sharpenStrength,
    presentTarget: config.renderOutputWidth !== undefined
      && config.renderOutputHeight !== undefined
      && config.renderViewportWidth !== undefined
      && config.renderViewportHeight !== undefined
      && config.renderDisplayWidth !== undefined
      && config.renderDisplayHeight !== undefined
      && config.renderDevicePixelRatio !== undefined
      && config.renderDisplayFullscreen !== undefined
      && config.renderSourceWidth !== undefined
      && config.renderSourceHeight !== undefined
      ? {
          outputWidth: config.renderOutputWidth,
          outputHeight: config.renderOutputHeight,
          viewportWidthCss: config.renderViewportWidth,
          viewportHeightCss: config.renderViewportHeight,
          displayWidthCss: config.renderDisplayWidth,
          displayHeightCss: config.renderDisplayHeight,
          devicePixelRatio: config.renderDevicePixelRatio,
          fullscreen: config.renderDisplayFullscreen,
          refreshRateHz: config.renderDisplayRefreshHz,
          sourceWidth: config.renderSourceWidth,
          sourceHeight: config.renderSourceHeight,
        }
      : undefined,
    sr,
  }
}

export interface AudioRuntimeConfig {
  volume: number
  enableAudioControl: boolean
  requestedChannelCount?: 1 | 2
}

export interface AudioPlaybackFormat {
  requestedChannelCount: 1 | 2
  effectiveChannelCount: 1 | 2
  source: 'trackSettings' | 'senderHint' | 'requested'
  mid?: string
  payloadType?: number
  codecChannelCount?: number
  sourceChannelCount?: 1 | 2
  senderStereo?: boolean
}

export interface AudioPlaybackObservation {
  generation: number
  observedAtMs: number
  state: 'idle' | 'starting' | 'ready' | 'waiting' | 'paused' | 'blocked' | 'ended' | 'failed'
  route: 'direct' | 'web-audio'
  contextState?: AudioContextState
  trackState?: MediaStreamTrackState
  trackMuted?: boolean
  trackIdentifier?: string
  elementPaused?: boolean
  format?: AudioPlaybackFormat
  outputChannelCount?: number
  channelFallbackReason?: string
  intentionallySilent: boolean
  recoveryAttempts: number
  recoveryReason?: string
  errorKind?: string
}

export interface RendererRuntimeConfig {
  enabled: boolean
  /** 内部单变量候选；设备定标前默认沿上传翻转与既有准入。 */
  renderVideoImportY?: 'upload' | 'sample'
  renderAdmission?: 'baseline' | 'gpu-pressure'
  /** 内部执行域覆盖；auto 在真实 Worker 能力探测成功后使用直接帧链。 */
  renderExecution?: 'auto' | 'main' | 'worker'
  /** 已提交管线持有的回退原因，供普通指标栏显示。 */
  renderFallbackReason?: RendererFallbackReason
  sharpness: number
  sharpenStrength?: number
  debanding?: boolean
  /** clarity 预设仅映射本地锐化强度与算法，不代表 FSR 超分链路。 */
  shaderPreset?: 'clarityL0' | 'clarityL1' | 'clarityL2' | 'clarityL3'
  pipelineType: 'video' | 'webgl2' | 'auto'
  /** 当前仅支持 USM/CAS 锐化后处理。 */
  processing: 'usm' | 'cas'
  processingMode: 'quality' | 'performance'
  brightness: number
  contrast: number
  saturation: number
  targetFps: number
  mode: 'native' | 'webgl2'
  format: VideoFit
  /** 用户意图：开启后优先走独立 SR renderer，性能保护与技术回退独立保留意图。 */
  superResolutionEnabled?: boolean
  superResolutionAlgorithm?: 'fsr1'
  superResolutionOutputTier?: '720p' | '1080p' | '1440p' | '2160p'
  superResolutionConfiguredTargetTier?: string
  superResolutionOutputWidth?: number
  superResolutionOutputHeight?: number
  /**
   * 直接传给 FSR1 `FsrRcasCon` 的 sharpness stops。
   * 值越大越柔和；0.88 为当前串流实验默认档。
   */
  superResolutionRcasStops?: number
  /** 兼容旧启动投影的算法字段；增强故障使用默认渲染。 */
  superResolutionFallbackProcessing?: 'usm' | 'cas'
  /** 本会话内 SR attach 失败后置位，阻止再次选用 SR renderer。 */
  superResolutionInactiveAfterFailure?: boolean
  frameGenerationEnabled?: boolean
  frameGenerationPreset?: 'lowLatency' | 'balanced' | 'smooth'
  frameGenerationResolution?: 'auto' | '540p' | '720p' | '1080p'
  renderOutputWidth?: number
  renderOutputHeight?: number
  renderViewportWidth?: number
  renderViewportHeight?: number
  renderDisplayWidth?: number
  renderDisplayHeight?: number
  renderDevicePixelRatio?: number
  renderDisplayFullscreen?: boolean
  renderDisplayRefreshHz?: number
  renderSourceWidth?: number
  renderSourceHeight?: number
  /**
   * 仅客户端注入：SR 在 attach 成功后绘制期仍失败（如持续 GL 错误）时回调，
   * 由 PlaybackService 切回 Video 默认渲染，仅在客户端使用。
   */
  superResolutionRuntimeDegradeNotifier?: (reason: string) => void
  /** 播放资源所有者注入的首帧与硬故障通知。 */
  rendererFrameReadyNotifier?: () => void
  rendererRuntimeFailureNotifier?: (reason: string) => void
  rendererExecutionNotifier?: (reason: string, resources: import('../infra/render/render-observation').RendererResources) => void
}

/** 浏览器共享快照与五段帧链；控制、面板与导出使用同一合同。 */
export interface BrowserPlaybackStats {
  hybridVideo?: import('./hybrid-video').HybridObservation
  rendererExecution?: RenderExecutionObservation
  rendererObservationSkewMs?: number
  audioPlayback?: AudioPlaybackObservation
  audioStats?: BrowserAudioStatsSummary
  resolutionFeedbackState?: 'disabled' | 'active' | 'awaiting-metadata' | 'metadata-unavailable'

  inboundVideoFps?: number
  decodeFps?: number
  statsVideoGeneration?: number
  statsSampleId?: string
  statsPeerGeneration?: number
  statsSampledAtMs?: number
  statsSampleAgeMs?: number
  statsObservationState?: 'fresh' | 'stale' | 'unavailable'
  browserStatsWindows?: { short: BrowserStatsWindowSummary, long: BrowserStatsWindowSummary }
  qualityControlMode?: 'assessment-only' | 'sender' | 'sdp'
  qualityRequestedBitrateKbps?: number
  qualityNegotiatedBitrateKbps?: number
  qualityActionResult?: 'applied' | 'unsupported' | 'failed'
  networkPacketLossRatio?: number
  networkJitterMs?: number
  networkRttMs?: number
  jitterBufferMs?: number
  statsCandidatePairId?: string
  videoPresentFps?: number
  genFps?: number
  frameLatencyMs?: number
  fgWorkHeight?: number
  fgGpuMs?: number
  videoPresentFramesTotal?: number
  videoCallbacksTotal?: number
  callbackGapCountTotal?: number
  presentedFramesJumpCountTotal?: number
  maxCallbackIntervalMs?: number
  maxPresentedFramesDelta?: number
  videoPresentAgeMs?: number
  callbackFps?: number
  rendererSubmitFps?: number
  rendererSubmitAgeMs?: number
  rendererSubmitAgeObservedAtMs?: number
  rendererGeneration?: number
  rendererKind?: 'video' | 'webgl2' | 'webgl2_sr' | 'metal'
  rendererFrameSource?: 'initializing' | 'main-thread' | 'worker' | 'presentation'
  rendererDecodedFrameSupply?: DecodedFrameSupplyObservation
  rendererTargetFps?: number
  rendererLatestVideoSequence?: number
  rendererSubmittedVideoSequence?: number
  rendererSubmittedFramesTotal?: number
  rendererCaptureFramesTotal?: number
  renderDrawDurationMsAvg?: number
  renderUploadDurationMsAvg?: number
  renderSubmitDurationMsAvg?: number
  rendererTiming?: RendererTiming
  rendererFirstUpload?: import('../infra/render/render-observation').RendererFirstUploadObservation
  rendererBurstDropCount?: number
  rendererGpuTiming?: RendererGpuTiming
  rendererPlan?: RendererExecutionPlanObservation
  rendererAdmission?: import('../infra/render/render-admission').RenderAdmissionObservation
  processingDelayMs?: number
  renderActualOutputWidth?: number
  renderActualOutputHeight?: number
  renderActualMode?: 'upscale' | 'passthrough'
  networkRttBaselineMs?: number
  networkRttDeltaMs?: number
  networkPolicyReason?: string
  qualityActionEffect?: 'improved' | 'neutral' | 'degraded' | 'unknown'
  renderActionEffect?: 'improved' | 'neutral' | 'degraded' | 'unknown'
  statsCollectionDurationMs?: number
  rendererLatestOverwriteCount?: number
  rendererRateLimitDropCount?: number
  rendererSubmitFailureCount?: number
  rendererDuplicateDrawCount?: number
  rendererGpuErrorChecks?: number
}

export interface StreamStats extends BrowserPlaybackStats {
  resolution: string
  rtt: string
  fps: number
  streamLifecyclePhase?: string
  presentationMilestone?: string
  connectedMilestoneElapsedMs?: number
  mediaReadyMilestoneElapsedMs?: number
  presentationFailedStage?: string
  remoteProfileBaseline?: string
  remoteProfileDynamic?: string
  remoteProfileEffectiveLabel?: string
  sessionPhase?: string
  transportStrategyProfile?: string
  recoveryStrategyProfile?: string
  /** 后端聚合展示；优先看 recoveryOwnerReason、primaryIssueChain 与 RFC 三字段。 */
  diagnosis?: string
  recoveryRfcFaultDomain?: string
  recoveryRfcStage?: string
  recoveryRfcCeiling?: string
  recoveryOwnerState?: string
  recoveryOwnerReason?: string
  videoOwnerSource?: string
  videoOwnerObservedAtMs?: number
  remoteProfileBitrateBand?: string
  videoHealth?: string
  chainHealth?: string
  presentationHealth?: string
  /** 与 videoHealth 并列的主诊断链（如 steady:healthy / display:supplyStarved） */
  primaryIssueChain?: string
  latestDecisionSummary?: string
  stallKind?: string
  inboundVideoFps?: number
  decodeFps?: number
  presentFps?: number
  pl: string
  fl: string
  jit: string
  br: string
  decode: string
  transportPath?: string
  transportCandidatePair?: string
  transportProtocol?: string
  transportAddressFamily?: 'ipv4' | 'ipv6' | 'mixed' | 'unknown'
  transportState?: string
  icePolicyMode?: 'passthrough' | 'policy'
  icePolicyDigest?: string
  videoRttSource?: string
  videoRembBps?: number
  inboundBitrateKbps?: number
  inboundVideoBitrateKbps?: number
  inboundAudioBitrateKbps?: number
  latestAudioPlayoutTimeMs?: number
  audioPlayoutLatencyMs?: number
  audioVideoPlayoutDeltaMs?: number
  actualVideoBitrateSource?: string
  videoBweMode?: string
  videoBweReason?: string
  videoTargetRembKbps?: number
  videoObservedRembKbps?: number
  bandwidthState?: 'stable' | 'warning' | 'congested' | 'recovering' | 'unknown'
  bandwidthAction?: 'none' | 'observe' | 'downshift' | 'keyframeRequest' | 'playbackRebuild' | 'decoderReset' | 'reconnect'
  recoveryEpochId?: string
  lastRecoveryActionLevel?: 'L0' | 'L1' | 'L2' | 'L3'
  lastRecoveryActionResult?: 'planned' | 'executed' | 'suppressed' | 'notSupported' | 'failed'
  recoverySuppressedBy?: 'factWindow' | 'reasonWindow' | 'cooldown' | 'budget' | 'channelUnhealthy' | 'unknown'
  recoveryBudgetRemaining?: string
  controlChannelState?: string
  lastControlChannelError?: string
  keyframeRequestSuccessRate?: number
  controlChannelOpenRatio?: number
  controlChannelBufferedTrend?: 'rising' | 'stable' | 'falling'
  controlChannelSendFailBurst?: number
  lastRecoveryActionEffect?: 'improved' | 'neutral' | 'degraded' | 'unknown'
  lastRecoveryActionEffectScore?: number
  lastRecoveryActionEffectReason?: string
  networkConfidence?: 'high' | 'low'
  decodeConfidence?: 'high' | 'low'
  recoveryCause?: 'networkCongestion' | 'decodeBackpressure' | 'renderStarvation' | 'controlChannelUnhealthy' | 'unknown'
  qualityLadderLevel?: 'L0' | 'L1' | 'L2'
  decisionDigest?: string
  firstFrameStage?: 'idle' | 'connecting' | 'firstDecoded' | 'firstPresented'
  firstFrameStageChangedAtMs?: number
  firstDecodedAtMs?: number
  firstPresentedAtMs?: number
  firstFrameGuardTriggered?: boolean
  renderBackpressure?: boolean
  renderDroppedFrames?: number
  renderCallbackGapCount?: number
  renderFrameCallbackIntervalMs?: number
  renderCallbackCountLastSample?: number
  renderCallbackGapCountLastSample?: number
  renderFrameTrackingSource?: VideoFrameTrackingSource | 'metalPresented'
  renderPresentedFramesDelta?: number
  renderPresentedFramesJumpCount?: number
  renderPresentedFramesAdvancedLastSample?: number
  renderPresentedFramesJumpCountLastSample?: number
  renderFrameMediaTimeDeltaSec?: number
  renderFrameExpectedDisplayLeadMs?: number
  renderFrameRawSourceFpsEstimate?: number
  renderFrameSourceFpsEstimate?: number
  renderFrameSourceFrameIntervalMs?: number
  renderFrameSourceFpsUnavailableReason?: VideoFrameSourceFpsUnavailableReason
  renderDroppedLikeStreak?: number
  renderCause?: 'decodeBackpressure' | 'frameDeliveryLimited' | 'renderStarvation' | 'gpuCompletionLimited' | 'renderStable' | 'unknown'
  displayDegradeLevel?: 'displayL0' | 'displayL1' | 'displayL2'
  renderDecisionDigest?: string
  senderPolicyCause?: 'networkCongestion' | 'decodeBackpressure' | 'controlChannelUnhealthy' | 'none'
  videoActualBitrateKbps?: number
  videoTwccReceiveBitrateKbps?: number
  videoTwccLossRatio?: number
  videoTwccDeliveryRatio?: number
  videoTwccFeedbackIntervalMs?: number
  twccObservationState?: string
  inboundBytesTotal?: number
  inboundVideoBytesTotal?: number
  inboundAudioBytesTotal?: number
  inboundVideoFrameCountTotal?: number
  inboundVideoRtpMarkerCountTotal?: number
  inboundVideoAccessUnitCountTotal?: number
  inboundVideoDecodeGateEmitCountTotal?: number
  inboundVideoDecodeGateContinueCountTotal?: number
  inboundVideoPacketCountTotal?: number
  latestVideoPacketArrivalRtpTimestamp?: number
  videoTrackStatus?: {
    state: string
    videoWidth?: number | null
    videoHeight?: number | null
    mimeType?: string | null
    transportState?: string
    videoBytesTotal: number
    videoPacketCountTotal: number
    audioBytesTotal: number
    observedAtMs: number
  }
  videoDecoderResetCount?: number
  videoDecoderStalled?: boolean
  videoDecoderRecoveryState?: string
  videoDecoderRecoveryEvent?: string
  videoDecoderRecoveryDetail?: string
  videoDecoderRecoveryStatus?: number
  videoDecoderRecoveryStateChangedAtMs?: number
  latestVideoDecodeOkRtpTimestamp?: number
  videoRendererStalled?: boolean
  videoRendererStallBlocksPresentation?: boolean
  packetAgeMs?: number
  decodeAgeMs?: number
  presentAgeMs?: number
  packetToDecodeMs?: number
  decodeToPresentMs?: number
  packetToPresentMs?: number
  videoDecodeInputDropCountTotal?: number
  videoDecodeOutputDropCountTotal?: number
  videoPacerSubmitCountTotal?: number
  videoPacerDropCountTotal?: number
  videoRendererSubmitCountTotal?: number
  videoRendererDropCountTotal?: number
  hostMailboxDropCountTotal?: number
  hostMailboxOverwriteCountTotal?: number
  hostMailboxEnqueueCountTotal?: number
  videoPresentDescriptorUploadMode?: string
  videoPresentDescriptorMetalImportCountTotal?: number
  videoPresentDescriptorCpuUploadCountTotal?: number
  hostMailboxSubmitEpoch?: number
  hostDisplayTickEpoch?: number
  hostFramePresentEpoch?: number
  hostMailboxLatestSubmitAtMs?: number
  latestVideoHostSubmitRtpTimestamp?: number
  submitAgeMs?: number
  displayAgeMs?: number
  hostViewGeneration?: number
  latestHostViewCreatedAtMs?: number
  lastDisplayedFrameSeq?: number
  lastDisplayedFrameRtpTimestamp?: number
  lastDisplayedAtMs?: number
  recoveryKeyframeRequestCount?: number
  recoveryDecoderResetCount?: number
  recoveryReconnectCount?: number
  recoveryHardFallbackTimerMs?: number
  recoveryHardFallbackTriggerReason?: string
  recoveryHardFallbackTimerResetReason?: string
  lastRecoveryAction?: string
  lastRecoveryActionAtMs?: number
  lastRecoveryReason?: string
  renderAdaptiveProfileDigest?: string
  renderHysteresisState?: 'steady' | 'holdDown' | 'holdUp'
  renderUpshiftBlockedReason?: string
  renderSuperResolutionEnabled?: boolean
  renderSuperResolutionActive?: boolean
  renderSuperResolutionAlgorithm?: string
  renderSuperResolutionConfiguredTarget?: string
  renderSuperResolutionOutputTarget?: string
  renderSuperResolutionRcasStops?: number
  renderSuperResolutionRcasBaseStops?: number
  renderSuperResolutionFallbackReason?: string | null
  renderSharpenMode?: string
  /** 策略层下发的锐化强度百分比（0..100），用于复盘颗粒感来源。 */
  renderSharpenStrength?: number
  renderPipelineType?: 'video' | 'webgl2' | 'webgl2_sr' | 'metal'
  renderPolicySource?: 'auto' | 'userOverride' | 'capabilityFallback' | 'srFallback' | 'localFallback'
  renderProcessing?: 'usm' | 'cas'
  renderProcessingMode?: 'quality' | 'performance'
  renderShaderPath?: 'usm' | 'cas' | 'none'
  renderFpsBudget?: number
  rendererCapabilityReason?: string
  renderDisplayWidth?: number
  renderDisplayHeight?: number
  renderDisplayFullscreen?: boolean
  renderDisplayRefreshHz?: number
  renderPresentTargetWidth?: number
  renderPresentTargetHeight?: number
  renderViewportWidth?: number
  renderViewportHeight?: number
  renderSourceWidth?: number
  renderSourceHeight?: number
  frontEndProfileBaseline?: 'homeLan' | 'homeRelay' | 'cloud'
  frontEndProfileDynamic?: 'startup' | 'steady' | 'highRtt' | 'decoderConstrained' | 'displayConstrained'
  frontEndContentFpsClass?: 'content30' | 'content60' | 'contentUnknown'
  frontEndExpectedContentFps?: number
  frontEndPolicyPreset?: string
  frontEndPolicyInputReason?: 'healthy' | 'networkLimited' | 'deliveryLimited'
  frontEndWarmupUntilMs?: number
  frontEndUpshiftBlockedReason?: string
}
