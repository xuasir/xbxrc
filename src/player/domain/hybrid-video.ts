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
  /** 0 = 真实原帧（进入 Xbox 反馈与 FPS），1 = 生成中间帧（仅进入本地显示统计与 Gen FPS） */
  frameKind?: number
  fgWorkHeight?: number
  fgGpuMs?: number
  fgSceneCut?: number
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
  frameGenerationEnabled?: boolean
  frameGenerationPreset?: 'lowLatency' | 'balanced' | 'smooth'
  frameGenerationResolution?: 'auto' | '540p' | '720p' | '1080p'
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
  originalPresented: number
  generatedPresented: number
  undisplayed: number
  sourceWidth?: number
  sourceHeight?: number
  submittedCount?: number
  originalSubmittedCount?: number
  replacedCount?: number
  reason?: string
  clockRttMs?: number
  audioClock: 'arrival' | 'audio-relative'
  clockResets: number
  srBackend?: 'off' | 'metalfx' | 'fsr1'
  allocatedTextureBytes?: number
  fgWorkHeight?: number
  fgGpuMs?: number
  fgSceneCutCount?: number
  originalDecodeToPresentMeanMs?: number
  timingMs?: HybridTimingSummary
  last?: NativePresent
}

/** 统一跨平台原生混合视频开关（同时兼容旧环境变量 `VITE_MAC_HYBRID`）。 */
export function isNativeHybridEnabled(): boolean {
  return import.meta.env.VITE_NATIVE_HYBRID === '1' || import.meta.env.VITE_MAC_HYBRID === '1'
}
