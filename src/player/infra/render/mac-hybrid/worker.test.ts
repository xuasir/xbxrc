import type { WorkerNotice } from './worker'
import { afterEach, expect, it, vi } from 'vitest'

afterEach(() => {
  vi.unstubAllGlobals()
})

it('只交付原生 IDR 及后续原帧，重取 IDR、SSRC 更换、故障和停止期间保持独占', async () => {
  vi.resetModules()
  const notices: WorkerNotice[] = []
  vi.stubGlobal('postMessage', (notice: WorkerNotice) => notices.push(notice))
  vi.stubGlobal('onmessage', undefined)
  vi.stubGlobal('onrtctransform', undefined)
  await import('./worker')

  let input!: ReadableStreamDefaultController<RTCEncodedVideoFrame>
  const transform = {
    options: { epoch: 13, origin: performance.timeOrigin },
    readable: new ReadableStream<RTCEncodedVideoFrame>({ start(controller) { input = controller } }),
    get writable(): never { throw new Error('接收器尝试进入浏览器视频链') },
    sendKeyFrameRequest: vi.fn(async () => {}),
  }
  const worker = globalThis as unknown as {
    onrtctransform: (event: { transformer: typeof transform }) => Promise<void>
    onmessage: (event: { data: string }) => void
  }
  const command = (data: string) => worker.onmessage({ data })
  const session = worker.onrtctransform({ transformer: transform })
  const send = (rtp: number, nals: number[], ssrc = 5, valid = true) => {
    input.enqueue({
      data: new Uint8Array(nals.flatMap(nal => [0, 0, 1, nal, 0xAA])).buffer,
      getMetadata: () => ({ rtpTimestamp: valid ? rtp : undefined, synchronizationSource: ssrc, mimeType: 'video/H264' }),
    } as RTCEncodedVideoFrame)
  }
  function packets() {
    return notices.filter(event => event.kind === 'packet').map(event => new DataView(event.packet))
  }
  send(100, [0x41])
  send(200, [0x67, 0x68])
  send(300, [0x65])
  await vi.waitFor(() => expect(notices).toContainEqual({ kind: 'firstInput' }))
  expect(packets()).toHaveLength(0)
  command('ready')
  send(400, [0x41])
  await vi.waitFor(() => expect(packets()).toHaveLength(2))
  command('credit')
  command('credit')
  command('retry')
  send(500, [0x41])
  send(600, [0x65])
  await vi.waitFor(() => expect(packets()).toHaveLength(3))
  command('credit')
  send(700, [0x65], 6)
  send(0, [0x67, 0x68, 0x65], 6)
  await vi.waitFor(() => expect(packets()).toHaveLength(4))
  send(800, [0x41], 6, false)
  send(900, [0x65], 6)
  await vi.waitFor(() => expect(notices.some(n => n.kind === 'failure')).toBe(true))
  command('stop')
  send(1000, [0x65], 6)
  input.close()
  await session
  expect(packets().map(v => [v.getUint32(4, true), v.getUint32(8, true), v.getUint32(12, true)])).toEqual([
    [300, 5, 1],
    [400, 5, 0],
    [600, 5, 1],
    [0, 6, 1],
  ])
  expect(notices.filter(n => n.kind === 'wait').map(n => n.reason)).toEqual(['decoderReset', 'ssrcChanged'])
  expect(transform.sendKeyFrameRequest).toHaveBeenCalled()
})
