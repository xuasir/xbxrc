import { describe, expect, it } from 'vitest'
import { productionTraceEvents, projectProductionTracePayload } from './production-trace-contract'
import contract from './production-trace-contract.json'
import fixtures from './production-trace.fixture.json'

describe('shared production evidence contract', () => {
  it('admits expected presentation qualification and receiver hints through the production producer', () => {
    expect(projectProductionTracePayload('resolutionFeedbackObserved', { decodeTimingSource: 'expected-presentation-proxy', rawFeedbackDeltaMs: 2966.1, frameCount: 45 })).toMatchObject({ decodeTimingSource: 'expected-presentation-proxy', rawFeedbackDeltaMs: 2966.1, frameCount: 45 })
    expect(projectProductionTracePayload('playbackObservationManifest', { capabilities: { videoBufferTarget: { supported: true, status: 'applied', requestedTargetMs: 0, targetMs: 0, trackId: 'private-track' } } })).toEqual({ productionContractVersion: 1, capabilities: { videoBufferTarget: { supported: true, status: 'applied', requestedTargetMs: 0, targetMs: 0 } } })
  })

  it('retains scoped buffer actions, cadence clocks and released capture resources', () => {
    expect(projectProductionTracePayload('audioPlaybackStateObserved', { bufferRecoveryPhase: 'catchingUp', bufferRecoveryEffect: 'improved', bufferAction: 'reduce', bufferActionId: 3, bufferHintSupported: true, bufferHintTargetMs: 40, bufferActionResult: 'applied' })).toMatchObject({ bufferRecoveryPhase: 'catchingUp', bufferRecoveryEffect: 'improved', bufferAction: 'reduce', bufferActionId: 3, bufferHintTargetMs: 40, bufferActionResult: 'applied' })
    expect(projectProductionTracePayload('browserPlaybackHealthObserved', { frameSupply: { sourceFpsClock: 'rtpTimestamp' }, audio: { bufferRecoveryPhase: 'targetHeld' } })).toMatchObject({ frameSupply: { sourceFpsClock: 'rtpTimestamp' }, audio: { bufferRecoveryPhase: 'targetHeld' } })
    expect(projectProductionTracePayload('renderExecutionStopped', { captureReadback: { mode: 'pbo', pending: 0, gpuObjects: 0, allocatedBytes: 0, completed: 1 } })).toMatchObject({ captureReadback: { mode: 'pbo', pending: 0, gpuObjects: 0, allocatedBytes: 0, completed: 1 } })
  })

  it('projects the same canonical fixtures as the Rust boundary', () => {
    for (const fixture of fixtures) {
      expect(projectProductionTracePayload(fixture.event, fixture.input)).toEqual(fixture.expected)
    }
    expect(productionTraceEvents).toEqual(contract.events)
    expect(new Set(productionTraceEvents.map(item => item.event)).size).toBe(productionTraceEvents.length)
  })
  it('keeps finite zero and rejects unsafe values before IPC', () => {
    const payload = projectProductionTracePayload('browserPlaybackAnomalySample', { decodeFps: 0, gpuMs: Number.NaN, rttMs: Infinity, sampleId: 'https://private/token', phase: 'after' })
    expect(payload).toEqual({ productionContractVersion: 1, decodeFps: 0, phase: 'after' })
  })
})
