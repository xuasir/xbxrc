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
export interface HybridObservation {
  epoch: number
  mode: HybridMode
  received: number
  decoded: number
  skipped: number
  recoveries: number
  presented: number
  undisplayed: number
  reason?: string
  clockRttMs?: number
  audioClock: 'arrival' | 'audio-relative'
  clockResets: number
  last?: NativePresent
}
