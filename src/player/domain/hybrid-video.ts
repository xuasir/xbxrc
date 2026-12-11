export interface NativePresent {
  rtp: number
  ssrc: number
  width: number
  height: number
  decodedCount: number
  replacedCount: number
  submitCount: number
  status: number
  ingress: number
  decodeStart: number
  decoded: number
  submitted: number
  presented: number
  target: number
}
export type HybridMode = 'waiting-idr' | 'native' | 'failed'
export interface HybridTimingSummary {
  samples: number
  ingressToDecodeStartP50?: number
  ingressToDecodeStartP95?: number
  decodeP50?: number
  decodeP95?: number
  decodeToSubmitP50?: number
  decodeToSubmitP95?: number
  submitToPresentP50?: number
  submitToPresentP95?: number
  ingressToPresentP50?: number
  ingressToPresentP95?: number
}
export interface HybridObservation {
  epoch: number
  mode: HybridMode
  received: number
  decoded: number
  skipped: number
  recoveries: number
  presented: number
  undisplayed: number
  sourceWidth?: number
  sourceHeight?: number
  submittedCount?: number
  replacedCount?: number
  reason?: string
  clockRttMs?: number
  audioClock: 'arrival' | 'audio-relative'
  clockResets: number
  timingMs?: HybridTimingSummary
  last?: NativePresent
}
