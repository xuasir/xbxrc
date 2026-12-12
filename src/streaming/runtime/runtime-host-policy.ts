interface RecoveryAttemptInput {
  runtimeAvailable: boolean
  sessionId: string | null
  isTokenActive: boolean
  connectionState: RTCPeerConnectionState
}

interface RecoveryArbiterInput {
  factKey: string
  reason?: string
  observedAtMs: number
  windowMs: number
  gate: RecoveryGateState
}

interface RecoveryArbiterDecision {
  allowed: boolean
  nextGate: RecoveryGateState
  suppressedBy?: 'factWindow' | 'reasonWindow'
}

export interface RecoveryGateState {
  lastFactKey?: string
  lastReason?: string
  lastObservedAtMs?: number
}

export const DEFAULT_RECOVERY_ARBITER_WINDOW_MS = 6_000

export function shouldAttemptRecovery(input: RecoveryAttemptInput): boolean {
  return input.runtimeAvailable
    && input.sessionId !== null
    && input.isTokenActive
    && (input.connectionState === 'failed' || input.connectionState === 'closed')
}

export function decideRecoveryArbiter(input: RecoveryArbiterInput): RecoveryArbiterDecision {
  const lastObservedAtMs = input.gate.lastObservedAtMs
  const withinWindow = lastObservedAtMs !== undefined
    && input.observedAtMs - lastObservedAtMs < input.windowMs
  if (withinWindow && input.gate.lastFactKey === input.factKey) {
    return {
      allowed: false,
      nextGate: input.gate,
      suppressedBy: 'factWindow',
    }
  }
  if (
    withinWindow
    && input.reason !== undefined
    && input.reason !== ''
    && input.gate.lastReason === input.reason
  ) {
    return {
      allowed: false,
      nextGate: input.gate,
      suppressedBy: 'reasonWindow',
    }
  }
  return {
    allowed: true,
    nextGate: {
      lastFactKey: input.factKey,
      lastReason: input.reason ?? input.gate.lastReason,
      lastObservedAtMs: input.observedAtMs,
    },
  }
}

/** 连接动作使用传输与媒体供给事实；解码和显示故障继续交给所属领域恢复。 */
export function shouldRecoverMediaConnection(input: {
  connectionState: RTCPeerConnectionState
  controlChannelState: string
  hasInboundProgress: boolean
  inboundVideoFps?: number
  decodeFps?: number
  packetAgeMs?: number
}): boolean {
  if (input.connectionState === 'failed' || input.connectionState === 'closed')
    return true
  if (input.connectionState !== 'connected')
    return false
  if (input.controlChannelState === 'closed' || input.controlChannelState === 'closing')
    return true
  const supplied = input.hasInboundProgress
    || (input.inboundVideoFps ?? 0) >= 1
    || (input.decodeFps ?? 0) >= 1
    || (input.packetAgeMs !== undefined && input.packetAgeMs < 1_500)
  return !supplied
}
