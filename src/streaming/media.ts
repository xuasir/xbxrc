import type { LatencySummary } from '../shared/latency-window'

export interface RendererTiming {
  duration: LatencySummary
  upload: LatencySummary
  submit: LatencySummary
  interval: LatencySummary
  receiveToSubmit?: LatencySummary
  readToSubmit?: LatencySummary
}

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

export interface StreamPlaybackStats {
  rendererObservationSkewMs?: number
  audioPlayback?: AudioPlaybackObservation
  resolutionFeedbackState?: 'disabled' | 'active' | 'awaiting-metadata' | 'metadata-unavailable'

  inboundVideoFps?: number
  decodeFps?: number
  statsVideoGeneration?: number
  statsSampleId?: string
  statsPeerGeneration?: number
  statsSampledAtMs?: number
  statsSampleAgeMs?: number
  statsObservationState?: 'fresh' | 'stale' | 'unavailable'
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
  rendererKind?: 'metal'
  rendererFrameSource?: 'initializing' | 'main-thread' | 'worker' | 'presentation'
  rendererTargetFps?: number
  rendererLatestVideoSequence?: number
  rendererSubmittedVideoSequence?: number
  rendererSubmittedFramesTotal?: number
  rendererCaptureFramesTotal?: number
  renderDrawDurationMsAvg?: number
  renderUploadDurationMsAvg?: number
  renderSubmitDurationMsAvg?: number
  rendererTiming?: RendererTiming
  rendererBurstDropCount?: number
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

export interface StreamStats extends StreamPlaybackStats {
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
  renderPipelineType?: 'metal'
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
