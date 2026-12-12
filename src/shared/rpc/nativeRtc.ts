export type NativeRtcConnectionState = 'new' | 'connecting' | 'connected' | 'disconnected' | 'failed' | 'closed'
export type NativeRtcDataChannelState = 'connecting' | 'open' | 'closing' | 'closed'
export type NativeRtcDataChannelKind = 'input' | 'control' | 'chat' | 'message'

export interface NativeRtcCapabilitiesResult {
  backendName: string
  libwebrtcLinked: boolean
  controlsDefaultConservative: boolean
  supportedTargets: string[]
}

export interface NativeRtcStartParams {
  sessionId: string
  channel?: string
  viewportWidth?: number
  viewportHeight?: number
  autoSignal?: boolean
  remoteAnswerSdp?: string
}

export interface NativeRtcStartResult {
  sessionId: string
  backendName: string
  localOfferSdp: string
  remoteAnswerApplied: boolean
  connectionState: NativeRtcConnectionState
}

export interface NativeRtcCloseParams {
  sessionId?: string
}

export interface NativeRtcCloseResult {
  closed: boolean
  sessionId: string | null
}

export interface NativeRtcUpdateControlsParams {
  videoJitterMinDelayMs?: number | null
  audioJitterMinDelayMs?: number | null
  microphoneEnabled?: boolean
  audioMuted?: boolean
  audioVolume?: number
}

export interface NativeRtcXboxChannelsSnapshot {
  input: NativeRtcDataChannelState
  control: NativeRtcDataChannelState
  chat: NativeRtcDataChannelState
  message: NativeRtcDataChannelState
  messageHandshakeSent: boolean
  messageHandshakeAcked: boolean
  controlAuthorized: boolean
  inputBootstrapped: boolean
}

export interface NativeRtcAudioPlayoutTelemetry {
  recordingActive: boolean
  muted: boolean
  volume: number
  playoutDelayMs?: number | null
}

export interface NativeRtcStatsSnapshot {
  videoFramesReceived: number
  videoFramesDecoded: number
  videoFramesDropped: number
  videoKeyFramesDecoded: number
  videoPliCount: number
  videoNackCount: number
  videoFirCount: number
  videoBytesReceived: number
  audioBytesReceived: number
  videoPacketsLost: number
  videoJitterMs: number
  currentRttMs: number | null
  availableIncomingBitrateBps: number | null
  videoBitrateKbps?: number | null
  audioPlayout: NativeRtcAudioPlayoutTelemetry
}

export interface NativeRtcRecoveryLedgerSummary {
  cleanAnchorCommitted: boolean
  displayStable: boolean
  recoveryCount: number
  lastRecoveryReason?: string | null
}

export interface NativeRtcHealthSnapshot {
  connectionState: NativeRtcConnectionState
  stats: NativeRtcStatsSnapshot
  recovery: NativeRtcRecoveryLedgerSummary
}

export interface NativeRtcSnapshotResult {
  activeSessionId: string | null
  backendName: string
  health: NativeRtcHealthSnapshot | null
  channels: NativeRtcXboxChannelsSnapshot | null
  videoFramesForwarded: number
  droppedExpiredFeedback: number
  currentTitleId: string | null
}

export type NativeRtcHostEvent
  = | { kind: 'connectionStateChanged', sessionId: string, state: NativeRtcConnectionState }
    | { kind: 'dataChannelStateChanged', sessionId: string, channel: NativeRtcDataChannelKind, state: NativeRtcDataChannelState }
    | { kind: 'healthSnapshot', sessionId: string, health: NativeRtcHealthSnapshot, channels: NativeRtcXboxChannelsSnapshot, videoFramesForwarded: number }
    | { kind: 'titleInfoChanged', sessionId: string, titleIdHex: string, titleId: number | null }
    | { kind: 'systemUiTransaction', sessionId: string, id: string, target: string, content: string }
    | { kind: 'warning', sessionId: string, code: string, message: string }
    | { kind: 'sessionClosed', sessionId: string }
