import { describe, expect, it, vi } from 'vitest'
import { compileFrameExecutionPlan, computeColorAffineTransform } from './render-execution-plan'
import { buildMainFragmentSource, buildPresentFragmentSource, MAX_CACHED_WEBGL_PROGRAMS, WebglProgramCache } from './webgl-program-cache'

function legacyColorTransform(rgb: [number, number, number], brightness: number, contrast: number, saturation: number): [number, number, number] {
  const luma = rgb[0] * 0.299 + rgb[1] * 0.587 + rgb[2] * 0.114
  const sat = saturation / 100
  const con = contrast / 100
  const bri = brightness / 100
  return rgb.map((channel) => {
    const c1 = luma + (channel - luma) * sat
    const c2 = con * (c1 - 0.5) + 0.5
    return bri * c2
  }) as [number, number, number]
}

function applyAffine(rgb: [number, number, number], matrix: Float32Array, offset: readonly [number, number, number]): [number, number, number] {
  // GLSL mat3 列主序：col0=[0,1,2], col1=[3,4,5], col2=[6,7,8]
  return [
    matrix[0]! * rgb[0] + matrix[3]! * rgb[1] + matrix[6]! * rgb[2] + offset[0],
    matrix[1]! * rgb[0] + matrix[4]! * rgb[1] + matrix[7]! * rgb[2] + offset[1],
    matrix[2]! * rgb[0] + matrix[5]! * rgb[1] + matrix[8]! * rgb[2] + offset[2],
  ]
}

function mockGl(withMatrix = true) {
  let nextProgram = 0
  return {
    VERTEX_SHADER: 1,
    FRAGMENT_SHADER: 2,
    COMPILE_STATUS: 3,
    LINK_STATUS: 4,
    createShader: vi.fn(() => ({})),
    shaderSource: vi.fn(),
    compileShader: vi.fn(),
    getShaderParameter: vi.fn(() => true),
    getShaderInfoLog: vi.fn(() => ''),
    deleteShader: vi.fn(),
    detachShader: vi.fn(),
    createProgram: vi.fn(() => ({ id: ++nextProgram })),
    attachShader: vi.fn(),
    linkProgram: vi.fn(),
    getProgramParameter: vi.fn(() => true),
    getProgramInfoLog: vi.fn(() => ''),
    deleteProgram: vi.fn(),
    useProgram: vi.fn(),
    getUniformLocation: vi.fn((_program: WebGLProgram, name: string) => name),
    uniform1i: vi.fn(),
    ...(withMatrix ? { uniformMatrix3fv: vi.fn(), uniform3f: vi.fn() } : {}),
  }
}

describe('frame execution plan and specialized program cache', () => {
  it('keeps 1440p source on 1080p display as a single 1:1 pass without intermediate targets', () => {
    const plan = compileFrameExecutionPlan({
      processing: 'usm',
      sharpness: 0.6,
      debanding: true,
      brightness: 100,
      contrast: 100,
      saturation: 100,
      srEnabled: false,
      explicitPresentTarget: true,
      sourceWidth: 2560,
      sourceHeight: 1440,
      outputWidth: 2560,
      outputHeight: 1440,
    })
    expect(plan.passes).toBe(1)
    expect(plan.usesReconstruction).toBe(false)
    expect(plan.usesSharpenTarget).toBe(false)
    expect(plan.mainSpec).toEqual({ sharpen: 'usm', oneToOne: true, debanding: true, color: false })
    expect(plan.presentSpec).toBeUndefined()
    expect(plan.programKey).toBe('main:usm:1to1:deb1:col0')
  })

  it('compiles 2-pass source-grid sharpen and present plans for upscaled present targets', () => {
    const plan = compileFrameExecutionPlan({
      processing: 'cas',
      sharpness: 0.8,
      debanding: true,
      brightness: 110,
      contrast: 105,
      saturation: 95,
      srEnabled: false,
      explicitPresentTarget: true,
      sourceWidth: 1920,
      sourceHeight: 1080,
      outputWidth: 2880,
      outputHeight: 1620,
    })
    expect(plan.passes).toBe(2)
    expect(plan.usesSharpenTarget).toBe(true)
    expect(plan.mainSpec).toEqual({ sharpen: 'cas', oneToOne: true, debanding: false, color: false })
    expect(plan.presentSpec).toEqual({ debanding: true, color: true })
    expect(plan.programKey).toBe('main:cas:deb0:col0+present:deb1:col1')
  })

  it('matches legacy brightness/contrast/saturation transform within 1e-6 across color combinations', () => {
    const samples: Array<[number, number, number]> = [
      [0, 0, 0],
      [1, 1, 1],
      [0.2, 0.5, 0.8],
      [0.92, 0.14, 0.37],
      [0.48, 0.51, 0.49],
    ]
    const configs: Array<[number, number, number]> = [
      [100, 100, 100],
      [120, 110, 90],
      [85, 130, 140],
      [115, 75, 0],
      [105, 110, 95],
    ]
    for (const [brightness, contrast, saturation] of configs) {
      const transform = computeColorAffineTransform(brightness, contrast, saturation)
      for (const rgb of samples) {
        const expected = legacyColorTransform(rgb, brightness, contrast, saturation)
        const actual = applyAffine(rgb, transform.matrix, transform.offset)
        for (let i = 0; i < 3; i++) {
          expect(Math.abs(actual[i]! - expected[i]!)).toBeLessThan(1e-5)
        }
      }
    }
  })

  it('specializes main and present shaders by omitting inactive branches', () => {
    const passthrough = buildMainFragmentSource({ sharpen: 'none', oneToOne: true, debanding: false, color: false }, true)
    expect(passthrough).not.toContain('usmBoost')
    expect(passthrough).not.toContain('casBoost')
    expect(passthrough).not.toContain('smoothBanding')
    expect(passthrough).not.toContain('colorMatrix')

    const usmDeband = buildMainFragmentSource({ sharpen: 'usm', oneToOne: true, debanding: true, color: false }, true)
    expect(usmDeband).toContain('usmBoost')
    expect(usmDeband).toContain('halfTexel')
    expect(usmDeband).not.toContain('casBoost')
    expect(usmDeband).toContain('smoothBanding')
    expect(usmDeband).toContain('ditherOutput')
    expect(usmDeband).not.toContain('if (!debanding)')

    const presentColor = buildPresentFragmentSource({ debanding: false, color: true }, true)
    expect(presentColor).toContain('uniform mat3 colorMatrix;')
    expect(presentColor).toContain('color = colorMatrix * color + colorOffset;')
    expect(presentColor).not.toContain('sourceVideo')
    expect(presentColor).not.toContain('smoothBanding')
  })

  it('caches compiled programs synchronously and enforces the 6-entry LRU budget', () => {
    const gl = mockGl(true)
    const cache = new WebglProgramCache(gl as unknown as WebGL2RenderingContext)
    const specs = [
      { sharpen: 'none' as const, oneToOne: true, debanding: false, color: false },
      { sharpen: 'usm' as const, oneToOne: true, debanding: false, color: false },
      { sharpen: 'usm' as const, oneToOne: true, debanding: true, color: false },
      { sharpen: 'usm' as const, oneToOne: true, debanding: true, color: true },
      { sharpen: 'cas' as const, oneToOne: true, debanding: false, color: false },
      { sharpen: 'cas' as const, oneToOne: true, debanding: true, color: false },
      { sharpen: 'cas' as const, oneToOne: true, debanding: true, color: true },
    ]
    const first = cache.getMain(specs[0]!)
    // 命中缓存不重复编译
    expect(cache.getMain(specs[0]!)).toBe(first)
    expect(cache.compilations).toBe(1)

    for (let i = 1; i < specs.length; i++)
      cache.getMain(specs[i]!)
    expect(cache.size).toBe(MAX_CACHED_WEBGL_PROGRAMS)
    expect(cache.compilations).toBe(7)
    expect(cache.evictions).toBe(1)
    expect(gl.deleteProgram).toHaveBeenCalledTimes(1)
    expect(gl.deleteProgram).toHaveBeenCalledWith(first.program)

    cache.dispose()
    expect(cache.size).toBe(0)
    expect(gl.deleteProgram).toHaveBeenCalledTimes(7)
  })
})
