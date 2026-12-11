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
  gpuCompleted?: number
  presented: number
  target: number
  formatEpoch?: number
  effectEpoch?: number
  displayClockEpoch?: number
  srActive?: number
  allocatedTextureBytes?: number
}

export interface NativeVideoRenderConfigPayload {
  format?: string
  sharpness: number
  sharpenStrength?: number
  processing?: 'usm' | 'cas'
  saturation: number
  contrast: number
  brightness: number
  debanding: boolean
  superResolutionEnabled?: boolean
  superResolutionAlgorithm?: 'auto' | 'fsr1'
  superResolutionOutputWidth?: number
  superResolutionOutputHeight?: number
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
  srBackend?: 'off' | 'metalfx' | 'fsr1'
  allocatedTextureBytes?: number
  timingMs?: HybridTimingSummary
  last?: NativePresent
}

/** 统一跨平台原生混合视频开关（同时兼容旧环境变量 `VITE_MAC_HYBRID`）。 */
export function isNativeHybridEnabled(): boolean {
  return import.meta.env.VITE_NATIVE_HYBRID === '1' || import.meta.env.VITE_MAC_HYBRID === '1'
}
