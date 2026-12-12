export type StreamingEngineMode = 'browser' | 'native'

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

export const BROWSER_ONLY_FEATURES: RuntimeFeatureCapabilities = {
  nativeMedia: false,
  nativeVideo: false,
  nativeGamepad: false,
  nativeRtc: false,
  pureNativeAvailable: false,
  engineSwitchAllowed: false,
  requestedEngine: 'browser',
  effectiveEngine: 'browser',
  fallbackReason: null,
}

export function resolveEffectiveEngine(features?: RuntimeFeatureCapabilities | null): StreamingEngineMode {
  if (features?.effectiveEngine === 'native' && features.pureNativeAvailable !== false) {
    return 'native'
  }
  return 'browser'
}
