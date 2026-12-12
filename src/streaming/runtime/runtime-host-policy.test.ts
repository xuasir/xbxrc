import { describe, expect, it } from 'vitest'
import { decideRecoveryArbiter, DEFAULT_RECOVERY_ARBITER_WINDOW_MS, shouldRecoverMediaConnection } from './runtime-host-policy'

describe('runtime-host-policy', () => {
  it('suppresses duplicated recovery facts within gate window', () => {
    const observedAtMs = 1_000
    const first = decideRecoveryArbiter({
      factKey: 'mediaHealth',
      observedAtMs,
      windowMs: DEFAULT_RECOVERY_ARBITER_WINDOW_MS,
      gate: {},
    })
    expect(first.allowed).toBe(true)

    const second = decideRecoveryArbiter({
      factKey: 'mediaHealth',
      observedAtMs: observedAtMs + 500,
      windowMs: DEFAULT_RECOVERY_ARBITER_WINDOW_MS,
      gate: first.nextGate,
    })
    expect(second.allowed).toBe(false)
    expect(second.suppressedBy).toBe('factWindow')
  })

  it('suppresses duplicated reason within gate window', () => {
    const first = decideRecoveryArbiter({
      factKey: 'transportConnectionState:failed',
      reason: 'network-lost',
      observedAtMs: 2_000,
      windowMs: DEFAULT_RECOVERY_ARBITER_WINDOW_MS,
      gate: {},
    })
    expect(first.allowed).toBe(true)

    const second = decideRecoveryArbiter({
      factKey: 'mediaHealth',
      reason: 'network-lost',
      observedAtMs: 2_800,
      windowMs: DEFAULT_RECOVERY_ARBITER_WINDOW_MS,
      gate: first.nextGate,
    })
    expect(second.allowed).toBe(false)
    expect(second.suppressedBy).toBe('reasonWindow')
  })
})

describe('connection recovery fault domain', () => {
  it('keeps fresh ingress, decoded frames and display stalls in their local domains', () => {
    for (const supply of [{ hasInboundProgress: true }, { inboundVideoFps: 60 }, { decodeFps: 60 }, { packetAgeMs: 100 }]) {
      expect(shouldRecoverMediaConnection({ connectionState: 'connected', controlChannelState: 'open', hasInboundProgress: false, ...supply })).toBe(false)
    }
  })
  it('allows transport failure, prolonged media loss and failed control channels', () => {
    for (const failure of [{ connectionState: 'failed' as const }, { controlChannelState: 'closed' }, { packetAgeMs: 15_000 }]) {
      expect(shouldRecoverMediaConnection({ connectionState: 'connected', controlChannelState: 'open', hasInboundProgress: false, ...failure })).toBe(true)
    }
  })
})
