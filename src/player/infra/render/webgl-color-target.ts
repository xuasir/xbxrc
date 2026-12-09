export interface WebglColorTarget {
  texture: WebGLTexture
  framebuffer: WebGLFramebuffer
  precision: 'float16' | 'unorm8'
  width: number
  height: number
  allocatedBytes: number
}

const float16Support = new WeakMap<WebGL2RenderingContext, boolean>()

/** 重建/缩放中间量保留亚码值精度；能力与 FBO 准入绑定当前 context。 */
export function createWebglColorTarget(gl: WebGL2RenderingContext, width: number, height: number): WebglColorTarget {
  const texture = gl.createTexture()
  const framebuffer = gl.createFramebuffer()
  if (!texture || !framebuffer) {
    if (texture)
      gl.deleteTexture(texture)
    if (framebuffer)
      gl.deleteFramebuffer(framebuffer)
    throw new Error('colorTargetAllocationFailed')
  }
  try {
    gl.bindTexture(gl.TEXTURE_2D, texture)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer)
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
    let supportsFloat16 = float16Support.get(gl)
    if (supportsFloat16 === undefined) {
      supportsFloat16 = typeof gl.RGBA16F === 'number' && typeof gl.HALF_FLOAT === 'number'
        && Boolean(gl.getExtension?.('EXT_color_buffer_float'))
      float16Support.set(gl, supportsFloat16)
    }
    if (supportsFloat16) {
      // WebGL2 的半浮点纹理支持 LINEAR；扩展提供颜色目标可渲染能力。
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, width, height, 0, gl.RGBA, gl.HALF_FLOAT, null)
      if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE)
        return { texture, framebuffer, precision: 'float16', width, height, allocatedBytes: width * height * 8 }
      float16Support.set(gl, false)
    }
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null)
    const status = gl.checkFramebufferStatus(gl.FRAMEBUFFER)
    if (status !== gl.FRAMEBUFFER_COMPLETE)
      throw new Error(`colorTargetFramebufferIncomplete:${status}`)
    return { texture, framebuffer, precision: 'unorm8', width, height, allocatedBytes: width * height * 4 }
  }
  catch (error) {
    gl.deleteFramebuffer(framebuffer)
    gl.deleteTexture(texture)
    throw error
  }
  finally {
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
  }
}
