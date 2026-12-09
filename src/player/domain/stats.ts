export interface FpsStats {
  video: number
  input: number
  metadata: number
}

export interface InputPacketStats {
  packetBytes: number
  metadataFrames: number
  gamepadFrames: number
  pointerFrames: number
  mouseFrames: number
  keyboardFrames: number
  /** Worker 合并快照携带实际发送包计数，沿既有 FPS 语义消费。 */
  inputPackets?: number
  metadataPackets?: number
}

export interface NetworkStats {
  roundTripTime: string
  packetLoss: string
  frameLoss: string
  jitter: string
  bitrate: string
}

export interface DecodeStats {
  fps: number
  decode: string
  resolution: string
}

export interface BrowserWebRtcCodecSample {
  id?: string
  payloadType?: number | string
  mimeType?: string
  clockRate?: number
  channels?: number
  sdpFmtpLine?: string
}

export interface BrowserWebRtcInboundVideoSample {
  id: string
  mid?: string
  ssrc?: number
  trackIdentifier?: string
  remoteId?: string
  playoutId?: string
  rtxSsrc?: number
  packetsReceived?: number
  packetsLost?: number
  packetsDiscarded?: number
  bytesReceived?: number
  headerBytesReceived?: number
  retransmittedPacketsReceived?: number
  retransmittedBytesReceived?: number
  fecPacketsReceived?: number
  fecPacketsDiscarded?: number
  fecBytesReceived?: number
  framesReceived?: number
  framesDecoded?: number
  keyFramesDecoded?: number
  framesDropped?: number
  framesRendered?: number
  framesAssembledFromMultiplePackets?: number
  framesPerSecond?: number
  pliCount?: number
  firCount?: number
  nackCount?: number
  jitter?: number
  jitterBufferDelay?: number
  jitterBufferTargetDelay?: number
  jitterBufferMinimumDelay?: number
  jitterBufferEmittedCount?: number
  totalDecodeTime?: number
  totalProcessingDelay?: number
  totalInterFrameDelay?: number
  totalSquaredInterFrameDelay?: number
  totalAssemblyTime?: number
  freezeCount?: number
  totalFreezesDuration?: number
  pauseCount?: number
  totalPausesDuration?: number
  qpSum?: number
  estimatedPlayoutTimestamp?: number
  lastPacketReceivedTimestamp?: number
  decoderImplementation?: string
  powerEfficientDecoder?: boolean
  frameWidth?: number
  frameHeight?: number
  codecId?: string
}

export interface BrowserWebRtcInboundAudioSample {
  id: string
  mid?: string
  ssrc?: number
  trackIdentifier?: string
  codecId?: string
  packetsReceived?: number
  packetsLost?: number
  bytesReceived?: number
  jitter?: number
  jitterBufferDelay?: number
  jitterBufferTargetDelay?: number
  jitterBufferMinimumDelay?: number
  jitterBufferEmittedCount?: number
  totalSamplesReceived?: number
  concealedSamples?: number
  silentConcealedSamples?: number
  concealmentEvents?: number
  insertedSamplesForDeceleration?: number
  removedSamplesForAcceleration?: number
  audioLevel?: number
  totalAudioEnergy?: number
  estimatedPlayoutTimestamp?: number
  lastPacketReceivedTimestamp?: number
}

export interface BrowserAudioStatsDelta {
  elapsedMs: number
  packetsReceivedDelta?: number
  packetsLostDelta?: number
  bytesReceivedDelta?: number
  jitterBufferDelayDelta?: number
  jitterBufferTargetDelayDelta?: number
  jitterBufferMinimumDelayDelta?: number
  jitterBufferEmittedCountDelta?: number
  totalSamplesReceivedDelta?: number
  concealedSamplesDelta?: number
  concealmentEventsDelta?: number
  insertedSamplesForDecelerationDelta?: number
  removedSamplesForAccelerationDelta?: number
}

export interface BrowserAudioRecoveryWindow {
  coverageMs: number
  sampleCount: number
  maxSampleGapMs: number
  concealedRatio?: number
  maxConcealedRatio?: number
}

export interface BrowserAudioStatsSummary {
  supported: boolean
  sampledAtMs: number
  coverageMs: number
  progressObserved?: boolean
  bitrateKbps?: number
  samplesPerSecond?: number
  jitterBufferMs?: number
  jitterBufferTargetMs?: number
  jitterBufferMinimumMs?: number
  concealedRatio?: number
  concealmentEventsDelta?: number
  packetsReceivedTotal?: number
  samplesReceivedTotal?: number
  concealedSamplesTotal?: number
  insertedSamplesTotal?: number
  removedSamplesTotal?: number
  insertedSamplesDelta?: number
  removedSamplesDelta?: number
  playoutDeltaMs?: number
  playoutEstimateState: 'available' | 'unavailable'
  resetReason?: string
  recoveryWindow?: BrowserAudioRecoveryWindow
}

export interface BrowserWebRtcCandidatePairSample {
  id: string
  state?: string
  selected?: boolean
  nominated?: boolean
  currentRoundTripTime?: number
  totalRoundTripTime?: number
  availableOutgoingBitrate?: number
  availableIncomingBitrate?: number
  bytesSent?: number
  bytesReceived?: number
  packetsSent?: number
  packetsReceived?: number
  requestsSent?: number
  requestsReceived?: number
  responsesSent?: number
  responsesReceived?: number
  consentRequestsSent?: number
  packetsDiscardedOnSend?: number
  bytesDiscardedOnSend?: number
  lastPacketSentTimestamp?: number
  lastPacketReceivedTimestamp?: number
  localCandidateId?: string
  remoteCandidateId?: string
  localCandidate?: BrowserWebRtcIceCandidateSample
  remoteCandidate?: BrowserWebRtcIceCandidateSample
}

export interface BrowserWebRtcIceCandidateSample {
  id: string
  candidateType?: string
  protocol?: string
  relayProtocol?: string
  addressFamily?: 'ipv4' | 'ipv6' | 'unknown'
}

export interface BrowserWebRtcTransportSample {
  id: string
  selectedCandidatePairId?: string
  selectedCandidatePairChanges?: number
  iceState?: string
  iceRole?: string
  dtlsState?: string
  dtlsRole?: string
  dtlsCipher?: string
  srtpCipher?: string
  tlsVersion?: string
  bytesSent?: number
  bytesReceived?: number
  packetsSent?: number
  packetsReceived?: number
}

export interface BrowserWebRtcStatsDelta {
  elapsedMs?: number
  packetsReceivedDelta?: number
  packetsLostDelta?: number
  packetsDiscardedDelta?: number
  bytesReceivedDelta?: number
  headerBytesReceivedDelta?: number
  retransmittedPacketsReceivedDelta?: number
  retransmittedBytesReceivedDelta?: number
  framesDecodedDelta?: number
  framesReceivedDelta?: number
  keyFramesDecodedDelta?: number
  framesDroppedDelta?: number
  framesRenderedDelta?: number
  framesAssembledFromMultiplePacketsDelta?: number
  pliCountDelta?: number
  firCountDelta?: number
  nackCountDelta?: number
  jitterBufferDelayDelta?: number
  jitterBufferTargetDelayDelta?: number
  jitterBufferMinimumDelayDelta?: number
  jitterBufferEmittedCountDelta?: number
  totalDecodeTimeDelta?: number
  totalProcessingDelayDelta?: number
  totalInterFrameDelayDelta?: number
  totalSquaredInterFrameDelayDelta?: number
  totalAssemblyTimeDelta?: number
  freezeCountDelta?: number
  totalFreezesDurationDelta?: number
  pauseCountDelta?: number
  totalPausesDurationDelta?: number
  qpSumDelta?: number
}

export interface BrowserReceiveArrivalObservation {
  state: 'unknown' | 'receiving' | 'video-idle' | 'media-idle' | 'transport-idle'
  resetReason?: 'initial' | 'generationReset' | 'counterReset' | 'samplingGap' | 'missingIdentity'
  transportSource?: 'transport' | 'candidate-pair'
  elapsedMs?: number
  videoPacketsDelta?: number
  audioPacketsDelta?: number
  inboundPacketsDelta?: number
  inboundBytesDelta?: number
  outboundBytesDelta?: number
  videoPacketAgeMs?: number
  audioPacketAgeMs?: number
  pairPacketAgeMs?: number
  videoIdleMs?: number
  audioIdleMs?: number
  inboundIdleMs?: number
}

export interface BrowserWebRtcStatsSample {
  sampleId?: string
  peerGeneration?: number
  collectionStartedAtMs?: number
  collectionDurationMs?: number
  deltaResetReason?: string
  sampledAtMs: number
  connectionState: RTCPeerConnectionState
  selectedCodec?: BrowserWebRtcCodecSample
  inboundVideo?: BrowserWebRtcInboundVideoSample
  inboundAudio?: BrowserWebRtcInboundAudioSample
  selectedAudioCodec?: BrowserWebRtcCodecSample
  audioDelta?: BrowserAudioStatsDelta
  audioDeltaResetReason?: string
  selectedCandidatePair?: BrowserWebRtcCandidatePairSample
  transport?: BrowserWebRtcTransportSample
  delta?: BrowserWebRtcStatsDelta
  receiveArrival?: BrowserReceiveArrivalObservation
}

export interface BrowserStatsWindowSummary {
  sampleCount: number
  durationMs: number
  lossAvg?: number
  jitterMsAvg?: number
  rttMsAvg?: number
  decodeFpsAvg?: number
  presentAgeMsAvg?: number
  lossCoverageMs?: number
  rttCoverageMs?: number
  jitterCoverageMs?: number
  rendererCoverageMs?: number
  receivedCoverageMs?: number
  decodeCoverageMs?: number
  videoCoverageMs?: number
  callbackCoverageMs?: number
  jitterBufferCoverageMs?: number
  inboundFpsAvg?: number
  videoPresentFpsAvg?: number
  callbackFpsAvg?: number
  rendererSubmitFpsAvg?: number
  rendererSubmitAgeMsAvg?: number
  renderDrawDurationMsAvg?: number
  renderUploadDurationMsAvg?: number
  renderSubmitDurationMsAvg?: number
  jitterBufferMsAvg?: number
  jitterBufferMsFirst?: number
  jitterBufferMsLast?: number
  decodeDurationMsAvg?: number
  processingDelayMsAvg?: number
  repairPacketsPerSecondAvg?: number
}

export type BrowserWebRtcSdpStage
  = | 'localOfferBeforePatch'
    | 'localOfferAfterPatch'
    | 'remoteAnswer'

export interface BrowserWebRtcH264PayloadSummary {
  payloadType: string
  rtpmap?: string
  fmtp?: string
  profileLevelId?: string
  packetizationMode?: string
  spropParameterSetsPresent: boolean
  rtcpFeedback: Array<string>
}

export interface BrowserWebRtcSdpObservation {
  stage: BrowserWebRtcSdpStage
  length: number
  hasAudio: boolean
  hasVideo: boolean
  hasApplication: boolean
  h264Payloads: Array<BrowserWebRtcH264PayloadSummary>
  videoHeaderExtensions: Array<string>
  videoSsrcs: Array<string>
  videoImageAttributes?: Array<string>
  videoImageConstraints?: Array<{
    payloadType?: string
    allPayloads: boolean
    direction: 'send' | 'recv'
    minWidth: number
    maxWidth: number
    minHeight: number
    maxHeight: number
  }>
}

export interface BrowserWebRtcReceiverSnapshot {
  kind?: string
  trackId?: string
  trackReadyState?: MediaStreamTrackState
  trackMuted?: boolean
  codecPayloadTypes: Array<number>
  codecMimeTypes: Array<string>
  codecFmtpLines: Array<string>
  headerExtensionUris: Array<string>
  rtcpCname?: string
  rtcpReducedSize?: boolean
}

export interface BrowserWebRtcTransceiverSnapshot {
  mid: string | null
  direction: RTCRtpTransceiverDirection
  currentDirection: RTCRtpTransceiverDirection | null
  receiver?: BrowserWebRtcReceiverSnapshot
}

export interface BrowserWebRtcPeerSnapshot {
  transceivers: Array<BrowserWebRtcTransceiverSnapshot>
  receivers: Array<BrowserWebRtcReceiverSnapshot>
}

export type BrowserWebRtcTimelineEventKind
  = | 'peerBound'
    | 'connectionStateChanged'
    | 'iceConnectionStateChanged'
    | 'iceGatheringStateChanged'
    | 'signalingStateChanged'
    | 'trackReceived'
    | 'localDescriptionSet'
    | 'remoteAnswerSet'
    | 'firstInboundPacket'
    | 'firstDecoded'
    | 'firstKeyframeDecoded'
    | 'firstPresented'

export interface BrowserWebRtcTimelineEvent {
  kind: BrowserWebRtcTimelineEventKind
  observedAtMs: number
  elapsedSinceBindMs?: number
  elapsedSinceConnectedMs?: number
  connectionState?: RTCPeerConnectionState
  iceConnectionState?: RTCIceConnectionState
  iceGatheringState?: RTCIceGatheringState
  signalingState?: RTCSignalingState
  trackKind?: 'audio' | 'video'
  sdpStage?: BrowserWebRtcSdpStage
  selectedProfileLevelId?: string
  selectedPayloadType?: string
  selectedMimeType?: string
  inboundVideo?: BrowserWebRtcInboundVideoSample
  selectedCodec?: BrowserWebRtcCodecSample
  peerSnapshot?: BrowserWebRtcPeerSnapshot
  presentedFrames?: number
  mediaTime?: number
}
