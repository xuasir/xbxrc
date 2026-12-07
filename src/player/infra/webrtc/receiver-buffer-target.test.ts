import { describe, expect, it } from 'vitest'
import { ReceiverBufferTargetController } from './receiver-buffer-target'

describe('standard audio receiver buffer target', () => {
  it('uses the same controller for the selected video track and preserves audio ownership', () => {
    const audio = { track: { id: 'selected', kind: 'audio', readyState: 'live' }, jitterBufferTarget: 40 }
    const video = { track: { id: 'selected', kind: 'video', readyState: 'live' }, jitterBufferTarget: 80 }
    const receivers = [audio, video] as unknown as RTCRtpReceiver[]
    const controller = new ReceiverBufferTargetController(() => receivers, 'video')
    expect(controller.set(0, 'selected')).toMatchObject({ status: 'applied', targetMs: 0, previousTargetMs: 80 })
    expect(audio.jitterBufferTarget).toBe(40)
    expect(video.jitterBufferTarget).toBe(0)
    expect(controller.set(0, 'missing').status).toBe('unsupported')
    expect(controller.restore()).toMatchObject({ status: 'applied', targetMs: 80 })
    expect(video.jitterBufferTarget).toBe(80)
  })

  it('targets the selected audio receiver, verifies the hint and restores its original value', () => {
    const receiver = { track: { id: 'selected', kind: 'audio', readyState: 'live' }, jitterBufferTarget: null } as unknown as RTCRtpReceiver & { jitterBufferTarget: number | null }
    const other = { track: { id: 'other', kind: 'audio', readyState: 'live' }, jitterBufferTarget: 100 } as unknown as typeof receiver
    const controller = new ReceiverBufferTargetController(() => [other, receiver])
    expect(controller.snapshot('selected')).toEqual({ supported: true, targetMs: null, trackId: 'selected' })
    expect(controller.set(40, 'selected')).toEqual({ status: 'applied', targetMs: 40, previousTargetMs: null })
    expect(other.jitterBufferTarget).toBe(100)
    expect(controller.restore()).toMatchObject({ status: 'applied', targetMs: null, previousTargetMs: 40 })
    expect(receiver.jitterBufferTarget).toBeNull()
  })

  it('reports unsupported/readback rejection and preserves the existing receiver value', () => {
    const track = { id: 'selected', kind: 'audio', readyState: 'live' }
    const unsupported = new ReceiverBufferTargetController(() => [{ track } as RTCRtpReceiver])
    expect(unsupported.set(40, 'selected').status).toBe('unsupported')
    const rejected = { track, get jitterBufferTarget() {
      return 80
    }, set jitterBufferTarget(_value: number) {} } as unknown as RTCRtpReceiver
    const controller = new ReceiverBufferTargetController(() => [rejected])
    expect(controller.set(40, 'selected').status).toBe('failed')
    expect(controller.snapshot('selected').targetMs).toBe(80)
    expect(controller.set(40, 'retired').status).toBe('unsupported')
  })
})
