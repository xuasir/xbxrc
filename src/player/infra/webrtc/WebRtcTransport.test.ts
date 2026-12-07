import { afterEach, expect, it, vi } from 'vitest'
import { WebRtcTransport } from './WebRtcTransport'

afterEach(() => vi.unstubAllGlobals())

function videoFixture(receiver: RTCRtpReceiver) {
  class Peer extends EventTarget {
    receivers = [receiver]
    close = vi.fn()
    addTransceiver = vi.fn()
    getTransceivers = () => []
    getReceivers = () => this.receivers
  }
  vi.stubGlobal('RTCPeerConnection', Peer)
  const transport = new WebRtcTransport()
  const peer = transport.bind()
  const emit = (target = peer, track = receiver.track) => target.ontrack?.({ streams: [{}], track } as unknown as RTCTrackEvent)
  return { transport, peer, emit, setReceivers: (values: RTCRtpReceiver[]) => {
    (transport.getPeer() as unknown as Peer).receivers = values
  } }
}

it('requests minimum video buffering before handing off the selected track and restores on replacement/close', () => {
  const receiver = { track: { id: 'video-one', kind: 'video', readyState: 'live' }, jitterBufferTarget: 80 } as unknown as RTCRtpReceiver & { jitterBufferTarget: number | null }
  const f = videoFixture(receiver)
  const observed: Array<number | null> = []
  f.transport.on('track', () => observed.push(receiver.jitterBufferTarget))
  f.emit()
  expect(observed).toEqual([0])
  expect(f.transport.snapshotVideoBufferTarget()).toMatchObject({ supported: true, status: 'applied', requestedTargetMs: 0, targetMs: 0 })
  const next = { track: { id: 'video-two', kind: 'video', readyState: 'live' }, jitterBufferTarget: null } as unknown as typeof receiver
  f.setReceivers([receiver, next])
  f.emit(f.peer, next.track)
  expect(receiver.jitterBufferTarget).toBe(80)
  expect(next.jitterBufferTarget).toBe(0)
  f.transport.close()
  expect(next.jitterBufferTarget).toBeNull()
})

it('keeps video playback available when buffering hints are missing or rejected', () => {
  for (const rejected of [false, true]) {
    const track = { id: 'video', kind: 'video', readyState: 'live' } as MediaStreamTrack
    const receiver = rejected
      ? {
          track,
          get jitterBufferTarget() { return 80 },
          set jitterBufferTarget(_value: number) { throw new Error('unsupported setter') },
        }
      : { track }
    const f = videoFixture(receiver as RTCRtpReceiver)
    const forwarded = vi.fn()
    f.transport.on('track', forwarded)
    expect(() => f.emit()).not.toThrow()
    expect(forwarded).toHaveBeenCalledOnce()
    expect(f.transport.snapshotVideoBufferTarget().status).toBe(rejected ? 'failed' : 'unsupported')
    f.transport.close()
  }
})

it('isolates retired video callbacks while a new peer owns its buffer target', async () => {
  const first = { track: { id: 'old-video', kind: 'video', readyState: 'live' }, jitterBufferTarget: 80 } as unknown as RTCRtpReceiver & { jitterBufferTarget: number | null }
  const f = videoFixture(first)
  f.emit()
  let finish!: () => void
  const barrier = new Promise<void>((resolve) => {
    finish = resolve
  })
  f.transport.close(barrier)
  expect(first.jitterBufferTarget).toBe(80)
  const peer = f.transport.bind()
  const next = { track: { id: 'new-video', kind: 'video', readyState: 'live' }, jitterBufferTarget: 40 } as unknown as typeof first
  f.setReceivers([next])
  f.emit(peer, next.track)
  f.emit()
  finish()
  await barrier
  expect(next.jitterBufferTarget).toBe(0)
  expect(f.transport.snapshotVideoBufferTarget().trackId).toBe('new-video')
  f.transport.close()
  expect(next.jitterBufferTarget).toBe(40)
})

it('forwards end-of-candidates to the peer with its media binding', async () => {
  const addIceCandidate = vi.fn(async () => {})
  vi.stubGlobal('RTCPeerConnection', class extends EventTarget {
    addIceCandidate = addIceCandidate
    addTransceiver = vi.fn()
    getTransceivers = () => []
  })
  const transport = new WebRtcTransport()
  transport.bind()
  await transport.addIceCandidate({ candidate: 'a=end-of-candidates', sdpMid: 'video', sdpMLineIndex: 1 })
  expect(addIceCandidate).toHaveBeenCalledExactlyOnceWith({ candidate: '', sdpMid: 'video', sdpMLineIndex: 1 })
})

it('retires a captured peer after the input barrier while a new peer stays active', async () => {
  const peers: Array<{ close: ReturnType<typeof vi.fn> }> = []
  vi.stubGlobal('RTCPeerConnection', class extends EventTarget {
    close = vi.fn()
    addTransceiver = vi.fn()
    getTransceivers = () => []
    constructor() {
      super()
      peers.push(this)
    }
  })
  const transport = new WebRtcTransport()
  transport.bind()
  let complete!: () => void
  const barrier = new Promise<void>((resolve) => {
    complete = resolve
  })
  transport.close(barrier)
  expect(peers[0]!.close).not.toHaveBeenCalled()
  const current = transport.bind()
  complete()
  await barrier
  expect(peers[0]!.close).toHaveBeenCalledTimes(1)
  expect(peers[1]!.close).not.toHaveBeenCalled()
  expect(transport.getPeer()).toBe(current)
  transport.close()
})

it('disowns a transferred channel before Window cleanup uses its methods', () => {
  const channel = { close: vi.fn(() => {
    throw new Error('detached channel')
  }) }
  const close = vi.fn()
  vi.stubGlobal('RTCPeerConnection', class extends EventTarget {
    close = close
    addTransceiver = vi.fn()
    getTransceivers = () => []
    createDataChannel = () => channel
  })
  const transport = new WebRtcTransport()
  transport.bind()
  const created = transport.createDataChannel('input', {})
  transport.releaseDataChannel('input', created)
  transport.close()
  expect(channel.close).not.toHaveBeenCalled()
  expect(close).toHaveBeenCalledTimes(1)
})
