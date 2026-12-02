import { afterEach, describe, expect, it, vi } from 'vitest'
import { WebglAsyncCapture } from './webgl-async-capture'

function fixture() {
  vi.useFakeTimers()
  vi.spyOn(performance, 'now').mockImplementation(() => Date.now())
  let status = 2
  const gl = { PIXEL_PACK_BUFFER: 1, PIXEL_PACK_BUFFER_BINDING: 2, STREAM_READ: 3, RGBA: 4, UNSIGNED_BYTE: 5, SYNC_GPU_COMMANDS_COMPLETE: 6, ALREADY_SIGNALED: 1, CONDITION_SATISFIED: 3, TIMEOUT_EXPIRED: 2, WAIT_FAILED: 4, createBuffer: vi.fn(() => ({})), bindBuffer: vi.fn(), bufferData: vi.fn(), readPixels: vi.fn(), fenceSync: vi.fn(() => ({})), clientWaitSync: vi.fn(() => status), getParameter: vi.fn((): WebGLBuffer | null => null), getBufferSubData: vi.fn((_target, _offset, pixels: Uint8ClampedArray) => pixels.set([1, 2, 3, 4, 5, 6, 7, 8])), deleteBuffer: vi.fn(), deleteSync: vi.fn(), flush: vi.fn() }
  return { gl, capture: new WebglAsyncCapture(), ready: () => {
    status = 1
  } }
}
afterEach(() => {
  vi.restoreAllMocks()
  vi.useRealTimers()
})

describe('asynchronous screenshot readback', () => {
  it('releases a failed fence or disposed readback while preserving pixel-pack binding', async () => {
    for (const disposed of [false, true]) {
      const f = fixture()
      const binding = {} as WebGLBuffer
      f.gl.getParameter.mockReturnValue(binding)
      const pending = f.capture.read(f.gl as unknown as WebGL2RenderingContext, 1, 2)
      expect(f.gl.bindBuffer).toHaveBeenLastCalledWith(f.gl.PIXEL_PACK_BUFFER, binding)
      if (disposed) {
        f.capture.dispose()
      }
      else {
        f.gl.clientWaitSync.mockReturnValue(f.gl.WAIT_FAILED)
        vi.advanceTimersByTime(4)
      }
      expect(await pending).toBeNull()
      expect(f.capture.snapshot()).toMatchObject({ gpuObjects: 0, pending: 0, failures: Number(!disposed) })
      expect(vi.getTimerCount()).toBe(0)
    }
  })

  it('submits PBO in the draw turn, waits with zero timeout and flips one pixel buffer', async () => {
    const f = fixture()
    const pending = f.capture.read(f.gl as unknown as WebGL2RenderingContext, 1, 2)
    expect(f.gl.readPixels.mock.calls[0]?.at(-1)).toBe(0)
    expect(f.gl.getBufferSubData).toHaveBeenCalledTimes(0)
    vi.advanceTimersByTime(4)
    expect(f.gl.clientWaitSync).toHaveBeenCalledWith(expect.anything(), 0, 0)
    f.ready()
    vi.advanceTimersByTime(4)
    expect(Array.from((await pending)!.pixels)).toEqual([5, 6, 7, 8, 1, 2, 3, 4])
    expect(f.capture.snapshot()).toMatchObject({ pending: 0, allocatedBytes: 0, gpuObjects: 0, completed: 1 })
    expect(vi.getTimerCount()).toBe(0)
  })

  it('cancels and expires the single in-flight readback with all GPU objects released', async () => {
    for (const cancelled of [true, false]) {
      const f = fixture()
      const abort = new AbortController()
      const pending = f.capture.read(f.gl as unknown as WebGL2RenderingContext, 1, 2, abort.signal)
      expect(await f.capture.read(f.gl as unknown as WebGL2RenderingContext, 1, 2)).toBeNull()
      if (cancelled)
        abort.abort()
      else vi.advanceTimersByTime(260)
      expect(await pending).toBeNull()
      expect(f.gl.deleteBuffer).toHaveBeenCalledOnce()
      expect(f.gl.deleteSync).toHaveBeenCalledOnce()
      expect(f.capture.snapshot()).toMatchObject({ pending: 0, gpuObjects: 0, allocatedBytes: 0, timeouts: Number(!cancelled) })
      expect(vi.getTimerCount()).toBe(0)
    }
  })
})
