import { describe, expect, it } from 'vitest'
import { compactAudio } from '../../streaming/runtime/playback-health'
import { productionTraceEvents, projectProductionTracePayload } from './production-trace-contract'
import contract from './production-trace-contract.json'
import fixtures from './production-trace.fixture.json'

describe('shared production evidence contract', () => {
  it('retains scoped buffer actions, cadence clocks and released capture resources', () => {
    expect(projectProductionTracePayload('audioPlaybackStateObserved', { bufferRecoveryPhase: 'catchingUp', bufferRecoveryEffect: 'improved', bufferAction: 'reduce', bufferActionId: 3, bufferHintSupported: true, bufferHintTargetMs: 40, bufferActionResult: 'applied' })).toMatchObject({ bufferRecoveryPhase: 'catchingUp', bufferRecoveryEffect: 'improved', bufferAction: 'reduce', bufferActionId: 3, bufferHintTargetMs: 40, bufferActionResult: 'applied' })
    expect(projectProductionTracePayload('browserPlaybackHealthObserved', { frameSupply: { sourceFpsClock: 'rtpTimestamp' }, audio: { bufferRecoveryPhase: 'targetHeld' } })).toMatchObject({ frameSupply: { sourceFpsClock: 'rtpTimestamp' }, audio: { bufferRecoveryPhase: 'targetHeld' } })
    expect(projectProductionTracePayload('renderExecutionStopped', { captureReadback: { mode: 'pbo', pending: 0, gpuObjects: 0, allocatedBytes: 0, completed: 1 } })).toMatchObject({ captureReadback: { mode: 'pbo', pending: 0, gpuObjects: 0, allocatedBytes: 0, completed: 1 } })
  })

  it('retains target buffering and compensation deltas in production audio health', () => {
    const audio = compactAudio({ audioStats: { supported: true, sampledAtMs: 1000, coverageMs: 250, jitterBufferMs: 270, jitterBufferTargetMs: 260, jitterBufferMinimumMs: 240, insertedSamplesDelta: 0, removedSamplesDelta: 120, playoutEstimateState: 'unavailable' } })
    expect(projectProductionTracePayload('browserPlaybackHealthObserved', { audio })).toMatchObject({ audio: { audioStats: { coverageMs: 250, jitterBufferMs: 270, jitterBufferTargetMs: 260, jitterBufferMinimumMs: 240, insertedSamplesDelta: 0, removedSamplesDelta: 120 } } })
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
