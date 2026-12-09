import { describe, expect, it, vi } from 'vitest'
import { createWebglColorTarget } from './webgl-color-target'

function context(float16 = true) {
  return {
    TEXTURE_2D: 1,
    FRAMEBUFFER: 2,
    FRAMEBUFFER_COMPLETE: 3,
    RGBA: 4,
    RGBA16F: 5,
    HALF_FLOAT: 6,
    UNSIGNED_BYTE: 7,
    COLOR_ATTACHMENT0: 8,
    createTexture: vi.fn(() => ({})),
    createFramebuffer: vi.fn(() => ({})),
    getExtension: vi.fn(() => float16 ? {} : null),
    bindTexture: vi.fn(),
    bindFramebuffer: vi.fn(),
    framebufferTexture2D: vi.fn(),
    texParameteri: vi.fn(),
    texImage2D: vi.fn<(...args: unknown[]) => void>(),
    checkFramebufferStatus: vi.fn(() => 3),
    deleteTexture: vi.fn(),
    deleteFramebuffer: vi.fn(),
  }
}

describe('intermediate color target admission', () => {
  it.each([true, false])('uses supported precision and caches extension checks: float16 %s', (supported) => {
    const gl = context(supported)
    for (let i = 0; i < 2; i++) {
      const target = createWebglColorTarget(gl as unknown as WebGL2RenderingContext, 32, 18)
      expect(target.precision).toBe(supported ? 'float16' : 'unorm8')
      expect(target.width).toBe(32)
      expect(target.height).toBe(18)
      expect(target.allocatedBytes).toBe(32 * 18 * (supported ? 8 : 4))
    }
    expect(gl.getExtension).toHaveBeenCalledTimes(1)
    expect(gl.texImage2D).toHaveBeenLastCalledWith(1, 0, supported ? 5 : 4, 32, 18, 0, 4, supported ? 6 : 7, null)
    expect(gl.bindFramebuffer).toHaveBeenLastCalledWith(2, null)
  })

  it('keeps the same resources when half-float FBO admission falls back and caches the result', () => {
    const gl = context()
    gl.checkFramebufferStatus.mockReturnValueOnce(0)
    const first = createWebglColorTarget(gl as unknown as WebGL2RenderingContext, 32, 18)
    const second = createWebglColorTarget(gl as unknown as WebGL2RenderingContext, 64, 36)
    expect(first.precision).toBe('unorm8')
    expect(second.precision).toBe('unorm8')
    expect(gl.createTexture).toHaveBeenCalledTimes(2)
    expect(gl.texImage2D.mock.calls.map(call => call[2])).toEqual([5, 4, 4])
    expect(gl.deleteTexture).not.toHaveBeenCalled()
  })

  it('releases both resources after complete admission failure', () => {
    const gl = context()
    gl.checkFramebufferStatus.mockReturnValue(0)
    expect(() => createWebglColorTarget(gl as unknown as WebGL2RenderingContext, 32, 18)).toThrow('FramebufferIncomplete')
    expect(gl.deleteTexture).toHaveBeenCalledTimes(1)
    expect(gl.deleteFramebuffer).toHaveBeenCalledTimes(1)
    expect(gl.bindFramebuffer).toHaveBeenLastCalledWith(2, null)
  })

  it('cleans up a partial allocation', () => {
    const gl = context()
    gl.createFramebuffer.mockReturnValue(null as unknown as object)
    expect(() => createWebglColorTarget(gl as unknown as WebGL2RenderingContext, 32, 18)).toThrow('AllocationFailed')
    expect(gl.deleteTexture).toHaveBeenCalledTimes(1)
    expect(gl.deleteFramebuffer).not.toHaveBeenCalled()
  })
})
