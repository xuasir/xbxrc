export type StreamingEngineMode = 'native'

export interface RuntimeFeatureCapabilities {
  nativeMedia: boolean
  nativeVideo?: boolean
  nativeGamepad: boolean
  nativeRtc?: boolean
  pureNativeAvailable?: boolean
  engineSwitchAllowed?: boolean
  requestedEngine?: StreamingEngineMode
  effectiveEngine?: StreamingEngineMode
  fallbackReason?: string | null
}

export const NATIVE_FEATURES: RuntimeFeatureCapabilities = {
  nativeMedia: true,
  nativeVideo: true,
  nativeGamepad: true,
  nativeRtc: true,
  pureNativeAvailable: true,
  engineSwitchAllowed: false,
  requestedEngine: 'native',
  effectiveEngine: 'native',
  fallbackReason: null,
}
