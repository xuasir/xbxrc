import type { RendererRuntimeConfig } from '../../domain/media'
import type { WebGLFrameProcessor } from './webgl-frame-processor'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { NativeVideoRenderer, SuperResolutionWebGL2Renderer, WebGL2VideoRenderer } from './Renderers'
import { CAS_GAIN_MAX, CAS_NOISE_FLOOR, CAS_RING_PAD } from './sharpening-tuning'

function createRendererConfig(partial?: Partial<RendererRuntimeConfig>): RendererRuntimeConfig {
  return {
    enabled: true,
    sharpness: 4,
    sharpenStrength: 60,
    shaderPreset: 'clarityL2',
    pipelineType: 'auto',
    processing: 'usm',
    processingMode: 'quality',
    brightness: 105,
    contrast: 110,
    saturation: 95,
    targetFps: 60,
    mode: 'webgl2',
    format: 'Contain',
    ...partial,
  }
}

function decodedFixture(video: HTMLVideoElement) {
  let controller!: ReadableStreamDefaultController<VideoFrame>
  const readable = new ReadableStream<VideoFrame>({
    start(value) { controller = value },
  })
  vi.stubGlobal('MediaStreamTrackProcessor', class { readonly readable = readable })
  video.srcObject = { getVideoTracks: () => [{ readyState: 'live', muted: true, clone: () => ({ stop: vi.fn() }) }] } as unknown as MediaStream
  return {
    push: async () => {
      const frame = { timestamp: 0, displayWidth: video.videoWidth, displayHeight: video.videoHeight, close: vi.fn(), copyTo: vi.fn(() => {
        throw new Error('CPU pixel copy forbidden in realtime supply')
      }) } as unknown as VideoFrame
      controller.enqueue(frame)
      await Promise.resolve()
      await Promise.resolve()
      return frame
    },
  }
}

describe('renderers', () => {
  const originalDocument = globalThis.document
  const originalHTMLVideoElement = globalThis.HTMLVideoElement
  const originalRAF = globalThis.requestAnimationFrame
  const originalCancelRAF = globalThis.cancelAnimationFrame

  afterEach(() => {
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    globalThis.document = originalDocument
    globalThis.HTMLVideoElement = originalHTMLVideoElement
    globalThis.requestAnimationFrame = originalRAF
    globalThis.cancelAnimationFrame = originalCancelRAF
  })

  it('applies video pipeline filters and marks dataset', () => {
    const styleNode = { id: '', textContent: '', remove: vi.fn() }
    const appended: unknown[] = []
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'style') {
          return styleNode
        }
        return { style: {} }
      },
      documentElement: {
        appendChild: (node: unknown) => {
          appended.push(node)
        },
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement

    const renderer = new NativeVideoRenderer(createRendererConfig())
    renderer.attach(video)
    renderer.update({ saturation: 120 })

    expect(video.dataset.renderPipeline).toBe('video')
    expect(styleNode.textContent).toContain(`video[data-render-filter="${video.dataset.renderFilter}"]`)
    expect(styleNode.textContent).toContain('saturate(120%)')
    expect(styleNode.textContent).not.toContain('url(')
    expect(appended).toEqual([styleNode])
    renderer.destroy()
    expect(styleNode.remove).toHaveBeenCalled()
  })

  it('initializes webgl2 pipeline and supports update/destroy lifecycle', async () => {
    const gl = {
      getContextAttributes: vi.fn(() => ({ alpha: false })),
      getError: vi.fn(() => 0),
      NO_ERROR: 0,
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      drawingBufferWidth: 1920,
      drawingBufferHeight: 1080,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => true),
      getShaderInfoLog: vi.fn(() => ''),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      uniform1i: vi.fn(),
      getUniformLocation: vi.fn(() => ({})),
      uniform2f: vi.fn(),
      uniform1f: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      drawArrays: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGB: 14,
      RGBA: 19,
      UNSIGNED_BYTE: 15,
      TRIANGLES: 16,
      COMPILE_STATUS: 17,
      LINK_STATUS: 18,
    }
    const canvasNode = {
      width: 1920,
      height: 1080,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
      videoWidth = 1920
      videoHeight = 1080
      frameCallback: (() => void) | null = null
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        this.frameCallback = callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    const decoded = decodedFixture(video)
    globalThis.requestAnimationFrame = vi.fn(() => 1)
    globalThis.cancelAnimationFrame = vi.fn()

    const renderer = new WebGL2VideoRenderer(createRendererConfig({
      processing: 'cas',
      sharpness: 3,
      targetFps: 45,
    }))
    await renderer.attach(video)
    const processor = Reflect.get(renderer, 'player') as WebGLFrameProcessor<HTMLCanvasElement>
    expect(processor.snapshotResources().plan).toMatchObject({ passes: 1, programKey: 'main:usm:1to1:deb0:col1', cachedPrograms: 1, intermediateTarget: { precision: 'none', allocatedBytes: 0 } })
    const uniformLookups = gl.getUniformLocation.mock.calls.length
    const frame = await decoded.push()
    // 同 variant 仅调整锐度/亮度不触发重编译与 uniform 重查。
    renderer.update({ sharpness: 6, targetFps: 30, brightness: 120 })
    expect(gl.getUniformLocation).toHaveBeenCalledTimes(uniformLookups)
    // 开启去色带按需编译专用 variant，切回原配置命中缓存不重编译。
    renderer.update({ debanding: true })
    expect(processor.snapshotResources().plan).toMatchObject({ programKey: 'main:usm:1to1:deb1:col1', cachedPrograms: 2, programCompilations: 2 })
    renderer.update({ debanding: false })
    expect(processor.snapshotResources().plan).toMatchObject({ programKey: 'main:usm:1to1:deb0:col1', cachedPrograms: 2, programCompilations: 2 })
    for (let i = 0; i < 10; i++) expect(processor.snapshotContext().contextAttributes?.alpha).toBe(false)
    expect(gl.getContextAttributes).toHaveBeenCalledTimes(1)
    const lost = canvasNode.addEventListener.mock.calls.find(([event]) => event === 'webglcontextlost')?.[1] as EventListener
    const restored = canvasNode.addEventListener.mock.calls.find(([event]) => event === 'webglcontextrestored')?.[1] as EventListener
    lost({ preventDefault: vi.fn() } as unknown as Event)
    expect(processor.snapshotContext().contextAttributes).toBeNull()
    gl.getContextAttributes.mockReturnValue({ alpha: true })
    restored({} as Event)
    for (let i = 0; i < 10; i++) expect(processor.snapshotContext().contextAttributes?.alpha).toBe(true)
    expect(gl.getContextAttributes).toHaveBeenCalledTimes(2)
    renderer.destroy()
    expect(processor.snapshotContext().contextAttributes).toBeNull()

    expect(video.dataset.renderPipeline).toBe('webgl2')
    expect((video as unknown as LocalVideoElement).insertAdjacentElement).toHaveBeenCalled()
    // 等尺寸只准备当前主pass；映射shader按实际需要准备。
    expect(gl.uniform1f).toHaveBeenCalled()
    expect(gl.texImage2D).toHaveBeenCalledWith(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, frame)
    expect(frame.copyTo).toHaveBeenCalledTimes(0)
    expect(canvasNode.remove).toHaveBeenCalled()
    expect(canvasNode.addEventListener).toHaveBeenCalled()
    expect(canvasNode.removeEventListener).toHaveBeenCalled()
  })

  it('uses present target backing size while keeping source upload size', async () => {
    const gl = {
      getError: vi.fn(() => 0),
      NO_ERROR: 0,
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      drawingBufferWidth: 2880,
      drawingBufferHeight: 1620,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => true),
      getShaderInfoLog: vi.fn(() => ''),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      uniform1i: vi.fn(),
      getUniformLocation: vi.fn(() => ({})),
      uniform2f: vi.fn(),
      uniform1f: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      drawArrays: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGB: 14,
      RGBA: 19,
      UNSIGNED_BYTE: 15,
      TRIANGLES: 16,
      COMPILE_STATUS: 17,
      LINK_STATUS: 18,
    }
    const canvasNode = {
      width: 1920,
      height: 1080,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
      videoWidth = 1920
      videoHeight = 1080
      frameCallback: (() => void) | null = null
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        this.frameCallback = callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    const decoded = decodedFixture(video)

    const config = {
      ...createRendererConfig(),
      renderOutputWidth: 2880,
      renderOutputHeight: 1620,
      renderViewportWidth: 1920,
      renderViewportHeight: 1080,
    } as RendererRuntimeConfig & {
      renderOutputWidth: number
      renderOutputHeight: number
      renderViewportWidth: number
      renderViewportHeight: number
    }

    const renderer = new WebGL2VideoRenderer(config)
    await renderer.attach(video)
    const frame = await decoded.push()

    expect(canvasNode.width).toBe(2880)
    expect(canvasNode.height).toBe(1620)
    expect(gl.texImage2D).toHaveBeenCalledWith(
      gl.TEXTURE_2D,
      0,
      gl.RGBA,
      gl.RGBA,
      gl.UNSIGNED_BYTE,
      frame,
    )
    expect(video.videoWidth).toBe(1920)
    expect(video.videoHeight).toBe(1080)
    renderer.destroy()
  })

  it('sharpens at source resolution before upscaling when present target differs', async () => {
    const gl = {
      getError: vi.fn(() => 0),
      NO_ERROR: 0,
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      drawingBufferWidth: 2880,
      drawingBufferHeight: 1620,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => true),
      getShaderInfoLog: vi.fn(() => ''),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      deleteTexture: vi.fn(),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      uniform1i: vi.fn(),
      getUniformLocation: vi.fn(() => ({})),
      uniform2f: vi.fn(),
      uniform1f: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      drawArrays: vi.fn(),
      createFramebuffer: vi.fn(() => ({})),
      bindFramebuffer: vi.fn(),
      framebufferTexture2D: vi.fn(),
      checkFramebufferStatus: vi.fn(() => 36053),
      deleteFramebuffer: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGB: 14,
      RGBA: 19,
      UNSIGNED_BYTE: 15,
      TRIANGLES: 16,
      COMPILE_STATUS: 17,
      LINK_STATUS: 18,
      FRAMEBUFFER: 20,
      COLOR_ATTACHMENT0: 21,
      FRAMEBUFFER_COMPLETE: 36053,
    }
    const canvasNode = {
      width: 1920,
      height: 1080,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
      videoWidth = 1920
      videoHeight = 1080
      frameCallback: (() => void) | null = null
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        this.frameCallback = callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    const decoded = decodedFixture(video)

    const renderer = new WebGL2VideoRenderer({
      ...createRendererConfig(),
      renderOutputWidth: 2880,
      renderOutputHeight: 1620,
      renderViewportWidth: 1920,
      renderViewportHeight: 1080,
    } as RendererRuntimeConfig)
    await renderer.attach(video)
    await decoded.push()

    // 两个 pass：① 源尺寸 1:1 锐化进 FBO ② 升采样 + 色彩上屏。
    expect(gl.drawArrays).toHaveBeenCalledTimes(2)
    expect(gl.viewport).toHaveBeenCalledWith(0, 0, 1920, 1080)
    expect(gl.viewport).toHaveBeenCalledWith(0, 0, 2880, 1620)
    expect(gl.bindFramebuffer).toHaveBeenCalledWith(gl.FRAMEBUFFER, expect.anything())
    expect(gl.bindFramebuffer).toHaveBeenCalledWith(gl.FRAMEBUFFER, null)
    // 锐化 pass 不能重复做色彩变换，否则会与呈现 pass 叠加。
    expect(gl.uniform1i).toHaveBeenCalledWith(expect.anything(), 0)
    renderer.destroy()
  })

  it('throws when webgl2 shader compilation fails', async () => {
    const gl = {
      getError: vi.fn(() => 0),
      NO_ERROR: 0,
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      drawingBufferWidth: 1280,
      drawingBufferHeight: 720,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => false),
      getShaderInfoLog: vi.fn(() => 'compile-error'),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      uniform1i: vi.fn(),
      getUniformLocation: vi.fn(() => ({})),
      uniform2f: vi.fn(),
      uniform1f: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      drawArrays: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGB: 14,
      RGBA: 19,
      UNSIGNED_BYTE: 15,
      TRIANGLES: 16,
      COMPILE_STATUS: 17,
      LINK_STATUS: 18,
    }
    const canvasNode = {
      width: 1280,
      height: 720,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
      videoWidth = 1280
      videoHeight = 720
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        void callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    decodedFixture(video)

    const renderer = new WebGL2VideoRenderer(createRendererConfig())
    await expect(renderer.attach(video)).rejects.toThrow(/CompileFailed/)
    renderer.destroy()
  })

  it('maps shader preset and sharpen strength to shader params', async () => {
    const gl = {
      getError: vi.fn(() => 0),
      NO_ERROR: 0,
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      drawingBufferWidth: 1920,
      drawingBufferHeight: 1080,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => true),
      getShaderInfoLog: vi.fn(() => ''),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      uniform1i: vi.fn(),
      getUniformLocation: vi.fn((_program: WebGLProgram, name: string) => name),
      uniform2f: vi.fn(),
      uniform1f: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      drawArrays: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGB: 14,
      RGBA: 19,
      UNSIGNED_BYTE: 15,
      TRIANGLES: 16,
      COMPILE_STATUS: 17,
      LINK_STATUS: 18,
    }
    const canvasNode = {
      width: 1920,
      height: 1080,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    class LocalVideoElement {
      dataset: Record<string, string> = {}
      videoWidth = 1920
      videoHeight = 1080
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        void callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    decodedFixture(video)

    const renderer = new WebGL2VideoRenderer(createRendererConfig({
      shaderPreset: 'clarityL3',
      sharpenStrength: 80,
    }))
    await renderer.attach(video)
    expect(gl.uniform1f).toHaveBeenCalledWith('sharpenFactor', 0.8)
    const fragment = gl.shaderSource.mock.calls.map(call => call[1] as string).find(source => source.includes('const float CAS_GAIN_MAX'))!
    for (const [name, expected] of Object.entries({ CAS_GAIN_MAX, CAS_RING_PAD, CAS_NOISE_FLOOR })) {
      const value = fragment.match(new RegExp(`const float ${name} = ([0-9.]+);`))?.[1]
      expect(Number(value), name).toBeCloseTo(expected, 5)
    }
    expect(fragment).not.toContain('USM_NOISE_FLOOR')
    renderer.destroy()
  })

  it('preserves an oversized source at native dimensions and applies shared sharpening once', async () => {
    const gl = {
      getParameter: vi.fn((parameter: number) => parameter === 0x0D3A ? new Int32Array([16384, 16384]) : 16384),
      MAX_TEXTURE_SIZE: 0x0D33,
      MAX_VIEWPORT_DIMS: 0x0D3A,
      viewport: vi.fn(),
      createShader: vi.fn(() => ({})),
      shaderSource: vi.fn(),
      compileShader: vi.fn(),
      deleteShader: vi.fn(),
      detachShader: vi.fn(),
      getShaderParameter: vi.fn(() => true),
      getShaderInfoLog: vi.fn(() => ''),
      createProgram: vi.fn(() => ({})),
      attachShader: vi.fn(),
      linkProgram: vi.fn(),
      deleteProgram: vi.fn(),
      getProgramParameter: vi.fn(() => true),
      getProgramInfoLog: vi.fn(() => ''),
      useProgram: vi.fn(),
      createBuffer: vi.fn(() => ({})),
      bindBuffer: vi.fn(),
      deleteBuffer: vi.fn(),
      bufferData: vi.fn(),
      enableVertexAttribArray: vi.fn(),
      vertexAttribPointer: vi.fn(),
      createTexture: vi.fn(() => ({})),
      deleteTexture: vi.fn(),
      bindTexture: vi.fn(),
      pixelStorei: vi.fn(),
      texParameteri: vi.fn(),
      texImage2D: vi.fn(),
      texSubImage2D: vi.fn(),
      createFramebuffer: vi.fn(() => ({})),
      deleteFramebuffer: vi.fn(),
      bindFramebuffer: vi.fn(),
      framebufferTexture2D: vi.fn(),
      checkFramebufferStatus: vi.fn(() => 18),
      getUniformLocation: vi.fn(() => ({})),
      drawArrays: vi.fn(),
      getError: vi.fn(() => 0),
      activeTexture: vi.fn(),
      uniform1i: vi.fn(),
      uniform1f: vi.fn(),
      uniform2f: vi.fn(),
      uniform4fv: vi.fn(),
      VERTEX_SHADER: 1,
      FRAGMENT_SHADER: 2,
      ARRAY_BUFFER: 3,
      STATIC_DRAW: 4,
      FLOAT: 5,
      TEXTURE_2D: 6,
      UNPACK_FLIP_Y_WEBGL: 7,
      TEXTURE_WRAP_S: 8,
      TEXTURE_WRAP_T: 9,
      CLAMP_TO_EDGE: 10,
      TEXTURE_MIN_FILTER: 11,
      TEXTURE_MAG_FILTER: 12,
      LINEAR: 13,
      RGBA: 14,
      RGB: 6407,
      UNSIGNED_BYTE: 15,
      FRAMEBUFFER: 16,
      COLOR_ATTACHMENT0: 17,
      FRAMEBUFFER_COMPLETE: 18,
      COMPILE_STATUS: 19,
      LINK_STATUS: 20,
      TRIANGLES: 21,
      NO_ERROR: 0,
      TEXTURE0: 22,
    }
    const canvasNode = {
      width: 1920,
      height: 1080,
      style: { position: '', inset: '', width: '', height: '', pointerEvents: '', opacity: '', objectFit: '', margin: '' },
      isConnected: true,
      remove: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      getContext: vi.fn(() => gl),
    }
    globalThis.document = {
      createElement: (tag: string) => {
        if (tag === 'canvas') {
          return canvasNode
        }
        return { style: {} }
      },
    } as unknown as Document

    // 用持有对象而不是裸 let：TS 会把只在方法里赋值的 `let` 收窄成 `null`，
    // 导致 `callback?.()` 被判定为「类型 never 不可调用」。
    const videoFrameMarker: { callback: (() => void) | null } = { callback: null }
    class LocalVideoElement {
      dataset: Record<string, string> = {}
      // 1440p 源，输出档位 1080p —— 触发 noUpscale 分支。
      videoWidth = 2560
      videoHeight = 1440
      insertAdjacentElement = vi.fn()
      requestVideoFrameCallback(callback: () => void): number {
        videoFrameMarker.callback = callback
        return 1
      }

      cancelVideoFrameCallback(_id: number): void {}
    }
    globalThis.HTMLVideoElement = LocalVideoElement as unknown as typeof HTMLVideoElement
    const rafCallbacks = new Map<number, FrameRequestCallback>()
    let nextRafId = 1
    globalThis.requestAnimationFrame = vi.fn((callback: FrameRequestCallback) => {
      const id = nextRafId++
      rafCallbacks.set(id, callback)
      return id
    })
    globalThis.cancelAnimationFrame = vi.fn((id: number) => {
      rafCallbacks.delete(id)
    })
    const video = new LocalVideoElement() as unknown as HTMLVideoElement
    const decoded = decodedFixture(video)

    const renderer = new SuperResolutionWebGL2Renderer(createRendererConfig({
      superResolutionEnabled: true,
      superResolutionOutputWidth: 1920,
      superResolutionOutputHeight: 1080,
      targetFps: 60,
    }))
    await renderer.attach(video)
    gl.drawArrays.mockClear()

    await decoded.push()
    const nextRaf = [...rafCallbacks.entries()].sort((a, b) => a[0] - b[0])[0]
    if (nextRaf !== undefined) {
      const [id, callback] = nextRaf
      rafCallbacks.delete(id)
      callback(0)
    }

    // 等尺寸共享锐化 直接提交至源尺寸画布。
    expect(canvasNode.width).toBe(2560)
    expect(canvasNode.height).toBe(1440)
    expect(gl.drawArrays).toHaveBeenCalledTimes(1)
    // 源尺寸保真呈现必须是色彩恒等（100/100/100），避免和 RCAS 叠加两次色彩变换。
    // 配置里 brightness/contrast/saturation = 105/110/95，只有 RCAS 那趟才会用它们。
    const colorValues = gl.uniform1f.mock.calls
      .map(call => call[1])
      .filter(value => value === 100 || value === 105 || value === 110 || value === 95)
    expect(colorValues.filter(value => value !== 100)).toEqual([105, 110, 95])
    renderer.destroy()
  })
})
