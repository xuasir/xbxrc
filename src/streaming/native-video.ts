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
