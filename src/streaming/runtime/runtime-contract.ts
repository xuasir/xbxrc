import type { StreamStats } from '../../player'
import type { RendererFallbackReason } from '../../player/domain/media'
import type { ColorPreset, FrameGenerationPreset, FrameGenerationResolution } from '../../shared/config/render-controls'
import type {
  DisplayOptionsValue,
  RuntimeLaunchSpec,
  StreamRenderProjection,
} from '../types'
import type { ConnectionRecoveryOperation } from './connection-recovery'

export type StreamRuntimePhase
  = | 'binding'
    | 'exchangingOffer'
    | 'gatheringIce'
    | 'exchangingIce'
    | 'connecting'
    | 'reconnecting'

export type StreamPresentationMilestone
  = | 'idle'
    | 'connected'
    | 'mediaReady'
    | 'degraded'
    | 'failed'
    | 'closed'

export type StreamRuntimeReconnectReason = 'network-lost' | 'ice-failed' | 'media-stalled'

export interface StreamRenderState {
  engine: 'passthrough' | 'compatibility' | null
  superResolution: boolean
  superResolutionActive?: boolean
  frameGeneration?: boolean
  sharpening?: 'clear' | 'soft'
  style?: ColorPreset | 'custom'
  warning?: 'performance'
  pending: boolean
  fallbackReason?: RendererFallbackReason
}

export interface RuntimeDisplayState {
  displayOptions: DisplayOptionsValue
  render: StreamRenderProjection
  /** 与 display_options 分离的实验性超分开关（来自 stream config）。 */
  superResolutionExperimental?: boolean
  frameGenerationEnabled?: boolean
  frameGenerationPreset?: FrameGenerationPreset
  frameGenerationResolution?: FrameGenerationResolution
}

export type RuntimeEvent
  = | { type: 'phaseChanged', phase: StreamRuntimePhase }
    | { type: 'connectionStateChanged', state: RTCPeerConnectionState }
    | {
      type: 'presentationMilestoneChanged'
      milestone: StreamPresentationMilestone
      connectedAtMs?: number | null
      mediaReadyAtMs?: number | null
      stage?: string | null
    }
    | { type: 'microphoneStateChanged', capturing: boolean, paused: boolean }
    | { type: 'frameReady', fresh?: boolean }
    | { type: 'renderStateChanged', state: StreamRenderState }
    | { type: 'titleInfoChanged', titleIdHex: string, titleId: number | null }
    | { type: 'systemUiTransaction', id: string, target: string, content: string }
    | { type: 'error', error: unknown }

/**
 * runtime 对 UI/host 只暴露一层最小协议：
 * 下行是 launch/stop/命令；上行统一走 subscribe(event)。
 */
export interface RuntimePort {
  launch: (spec: RuntimeLaunchSpec, operation?: ConnectionRecoveryOperation) => Promise<void>
  stop: (reason?: string) => Promise<void>
  requestReconnect: (reason: StreamRuntimeReconnectReason, operation?: ConnectionRecoveryOperation) => Promise<void>
  applyDisplayState: (state: RuntimeDisplayState) => void
  setAudioVolume: (value: number) => void
  setMicrophoneEnabled: (enabled: boolean) => Promise<boolean>
  pressHome: (durationMs: number) => void
  snapshotStats: () => Promise<StreamStats>
  /** webrtc-direct：下一帧渲染后读回；rust-owned 返回 null。 */
  captureRenderedFrame: () => Promise<HTMLCanvasElement | null>
  /** 纯原生模式：零 Base64 在 Rust 进程内直接捕获编码 PNG 并写入本地相册。 */
  saveRenderedScreenshot?: (input: { titleName: string, xboxTitleId?: string }) => Promise<boolean>
  /** 纯原生模式：通过 MessageChannel 回复虚拟键盘文本输入事务或发送文本。 */
  sendText?: (text: string, transactionId?: string) => Promise<boolean>
  /** 纯原生模式：通过 MessageChannel 回复 SystemUI 事务。 */
  sendTransaction?: (id: string, data: Record<string, unknown>) => Promise<boolean>
  retryRendering?: () => void
  subscribe: (listener: (event: RuntimeEvent) => void) => () => void
}
