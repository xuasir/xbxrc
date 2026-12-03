import { describe, expect, it } from 'vitest'
import { AudioBufferTargetController } from './audio-buffer-target'

describe('standard audio receiver buffer target', () => {
  it('targets the selected audio receiver, verifies the hint and restores its original value', () => {
    const receiver = { track: { id: 'selected', kind: 'audio', readyState: 'live' }, jitterBufferTarget: null } as unknown as RTCRtpReceiver & { jitterBufferTarget: number | null }
    const other = { track: { id: 'other', kind: 'audio', readyState: 'live' }, jitterBufferTarget: 100 } as unknown as typeof receiver
    const controller = new AudioBufferTargetController(() => [other, receiver])
    expect(controller.snapshot('selected')).toEqual({ supported: true, targetMs: null, trackId: 'selected' })
    expect(controller.set(40, 'selected')).toEqual({ status: 'applied', targetMs: 40, previousTargetMs: null })
    expect(other.jitterBufferTarget).toBe(100)
    expect(controller.restore()).toMatchObject({ status: 'applied', targetMs: null, previousTargetMs: 40 })
    expect(receiver.jitterBufferTarget).toBeNull()
  })

  it('reports unsupported/readback rejection and preserves the existing receiver value', () => {
    const track = { id: 'selected', kind: 'audio', readyState: 'live' }
    const unsupported = new AudioBufferTargetController(() => [{ track } as RTCRtpReceiver])
    expect(unsupported.set(40, 'selected').status).toBe('unsupported')
    const rejected = { track, get jitterBufferTarget() {
      return 80
    }, set jitterBufferTarget(_value: number) {} } as unknown as RTCRtpReceiver
    const controller = new AudioBufferTargetController(() => [rejected])
    expect(controller.set(40, 'selected').status).toBe('failed')
    expect(controller.snapshot('selected').targetMs).toBe(80)
    expect(controller.set(40, 'retired').status).toBe('unsupported')
  })
})
