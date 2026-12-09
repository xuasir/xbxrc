import type { MainProgramSpec, PresentProgramSpec } from './render-execution-plan'
import { DEBANDING_SPECIALIZED_GLSL } from './debanding-shader'
import { createFullscreenVertexShader } from './fullscreen-triangle'
import { mainProgramKey, presentProgramKey } from './render-execution-plan'
import {
  CAS_CHROMA_BLEND,
  CAS_DETAIL_NOISE_FLOOR,
  CAS_EDGE_WEIGHT,
  CAS_GAIN_MAX,
  CAS_GATE_RAMP,
  CAS_NOISE_FLOOR,
  CAS_RING_BLEND,
  CAS_RING_PAD,
  SHARPEN_DETAIL_GRADIENT_FLOOR,
  SHARPEN_DETAIL_GRADIENT_FULL,
  USM_DETAIL_NOISE_FLOOR,
  USM_GAIN_SCALE,
  USM_NOISE_FLOOR,
} from './sharpening-tuning'

export const MAX_CACHED_WEBGL_PROGRAMS = 6

/** 邻域坐标保持标准 FBO 方向，仅在视频采样入口映射到上传纹理。 */
function mapVideoSampling(source: string, samplers: string[]): string {
  for (const sampler of samplers)
    source = source.replaceAll(`texture(${sampler},`, `sampleVideo(${sampler},`)
  return source.replace('out vec4 fragColor;', `vec4 sampleVideo(highp sampler2D image, vec2 uv) {
  return texture(image, vec2(uv.x, 1.0 - uv.y));
}
out vec4 fragColor;`).replace('precision highp float;', `precision highp float;
vec4 sampleVideo(highp sampler2D image, vec2 uv);`)
}

export interface CachedMainProgram {
  readonly key: string
  readonly program: WebGLProgram
  readonly useColorMatrix: boolean
  readonly outputResolution: WebGLUniformLocation | null
  readonly sourceTexelSize: WebGLUniformLocation | null
  readonly sharpenFactor: WebGLUniformLocation | null
  readonly brightness: WebGLUniformLocation | null
  readonly contrast: WebGLUniformLocation | null
  readonly saturation: WebGLUniformLocation | null
  readonly colorMatrix: WebGLUniformLocation | null
  readonly colorOffset: WebGLUniformLocation | null
}

export interface CachedPresentProgram {
  readonly key: string
  readonly program: WebGLProgram
  readonly useColorMatrix: boolean
  readonly outputResolution: WebGLUniformLocation | null
  readonly sourceTexelSize: WebGLUniformLocation | null
  readonly brightness: WebGLUniformLocation | null
  readonly contrast: WebGLUniformLocation | null
  readonly saturation: WebGLUniformLocation | null
  readonly colorMatrix: WebGLUniformLocation | null
  readonly colorOffset: WebGLUniformLocation | null
}

type CachedEntry = CachedMainProgram | CachedPresentProgram

const SHARPEN_GATE_GLSL = `
const float CAS_GATE_RAMP = ${CAS_GATE_RAMP.toFixed(4)};
const float CAS_RING_PAD = ${CAS_RING_PAD.toFixed(4)};
const float CAS_RING_BLEND = ${CAS_RING_BLEND.toFixed(4)};
const float CAS_CHROMA_BLEND = ${CAS_CHROMA_BLEND.toFixed(4)};
const float SHARPEN_DETAIL_GRADIENT_FLOOR = ${SHARPEN_DETAIL_GRADIENT_FLOOR.toFixed(6)};
const float SHARPEN_DETAIL_GRADIENT_FULL = ${SHARPEN_DETAIL_GRADIENT_FULL.toFixed(6)};
float sharpenGate(float residualLuma, vec2 gradient, vec3 range, float noiseFloor, float detailNoiseFloor) {
  float directionalContrast = abs(gradient.x) + abs(gradient.y);
  float structure = smoothstep(SHARPEN_DETAIL_GRADIENT_FLOOR, SHARPEN_DETAIL_GRADIENT_FULL, directionalContrast)
    * clamp(directionalContrast / max(dot(range, LUMINOSITY_FACTOR), noiseFloor), 0.0, 1.0);
  float floorVal = mix(noiseFloor, detailNoiseFloor, structure);
  return smoothstep(floorVal, floorVal * CAS_GATE_RAMP, abs(residualLuma));
}
`

function buildUsmGlsl(oneToOne: boolean): string {
  const sampling = oneToOne
    ? `
  vec2 halfTexel = texel * 0.5;
  vec3 a = texture(data, uv + halfTexel * vec2(-1.0, 1.0)).rgb;
  vec3 c = texture(data, uv + halfTexel * vec2(1.0, 1.0)).rgb;
  vec3 g = texture(data, uv + halfTexel * vec2(-1.0, -1.0)).rgb;
  vec3 i = texture(data, uv + halfTexel * vec2(1.0, -1.0)).rgb;
  vec3 blur = (a + c + g + i) * 0.25;
  vec3 neighborhoodMin = min(center, min(min(a, c), min(g, i)));
  vec3 neighborhoodMax = max(center, max(max(a, c), max(g, i)));
  vec2 gradient = 0.5 * vec2(dot(c + i - a - g, LUMINOSITY_FACTOR), dot(a + c - g - i, LUMINOSITY_FACTOR));`
    : `
  vec3 b = texture(data, uv + texel * vec2(0.0, 1.0)).rgb;
  vec3 d = texture(data, uv + texel * vec2(-1.0, 0.0)).rgb;
  vec3 f = texture(data, uv + texel * vec2(1.0, 0.0)).rgb;
  vec3 h = texture(data, uv + texel * vec2(0.0, -1.0)).rgb;
  vec3 a = texture(data, uv + texel * vec2(-1.0, 1.0)).rgb;
  vec3 c = texture(data, uv + texel * vec2(1.0, 1.0)).rgb;
  vec3 g = texture(data, uv + texel * vec2(-1.0, -1.0)).rgb;
  vec3 i = texture(data, uv + texel * vec2(1.0, -1.0)).rgb;
  vec3 blur = ((a + c + g + i) + (b + d + f + h) * 2.0 + center * 4.0) / 16.0;
  vec3 neighborhoodMin = min(center, min(min(min(a, c), min(g, i)), min(min(b, d), min(f, h))));
  vec3 neighborhoodMax = max(center, max(max(max(a, c), max(g, i)), max(max(b, d), max(f, h))));
  vec2 gradient = 0.5 * vec2(dot(f - d, LUMINOSITY_FACTOR), dot(b - h, LUMINOSITY_FACTOR));`
  return `
const float USM_GAIN_SCALE = ${USM_GAIN_SCALE.toFixed(4)};
const float USM_NOISE_FLOOR = ${USM_NOISE_FLOOR.toFixed(6)};
const float USM_DETAIL_NOISE_FLOOR = ${USM_DETAIL_NOISE_FLOOR.toFixed(6)};
vec3 usmBoost(vec2 uv, vec3 center) {
  vec2 texel = sourceTexelSize;${sampling}
  vec3 residual = center - blur;
  float residualLuma = dot(residual, LUMINOSITY_FACTOR);
  vec3 range = neighborhoodMax - neighborhoodMin;
  float gate = sharpenGate(residualLuma, gradient, range, USM_NOISE_FLOOR, USM_DETAIL_NOISE_FLOOR);
  residual = mix(residual, vec3(residualLuma), CAS_CHROMA_BLEND);
  vec3 outColor = center + residual * (clamp(sharpenFactor, 0.0, 1.0) * USM_GAIN_SCALE * gate);
  vec3 lo = neighborhoodMin - range * CAS_RING_PAD - 1e-4;
  vec3 hi = neighborhoodMax + range * CAS_RING_PAD + 1e-4;
  outColor = mix(outColor, clamp(outColor, lo, hi), CAS_RING_BLEND);
  return clamp(outColor, 0.0, 1.0);
}
`
}

const CAS_GLSL = `
const float CAS_EDGE_WEIGHT = ${CAS_EDGE_WEIGHT.toFixed(4)};
const float CAS_GAIN_MAX = ${CAS_GAIN_MAX.toFixed(4)};
const float CAS_NOISE_FLOOR = ${CAS_NOISE_FLOOR.toFixed(6)};
const float CAS_DETAIL_NOISE_FLOOR = ${CAS_DETAIL_NOISE_FLOOR.toFixed(6)};
vec3 casBoost(vec2 uv, vec3 center) {
  vec2 texel = sourceTexelSize;
  vec3 b = texture(data, uv + texel * vec2(0.0, 1.0)).rgb;
  vec3 d = texture(data, uv + texel * vec2(-1.0, 0.0)).rgb;
  vec3 f = texture(data, uv + texel * vec2(1.0, 0.0)).rgb;
  vec3 h = texture(data, uv + texel * vec2(0.0, -1.0)).rgb;
  vec3 min4 = min(min(min(d, f), min(b, h)), center);
  vec3 max4 = max(max(max(d, f), max(b, h)), center);
  float lumaMin = dot(min4, LUMINOSITY_FACTOR);
  float lumaMax = dot(max4, LUMINOSITY_FACTOR);
  float adaptive = clamp(min(lumaMin, 2.0 - lumaMax) / max(lumaMax, 1e-4), 0.0, 1.0);
  float rootA = sqrt(adaptive);
  float gain = min(4.0 * rootA / max(CAS_EDGE_WEIGHT - 4.0 * rootA, 1e-3), CAS_GAIN_MAX);
  vec3 mean4 = (b + d + f + h) * 0.25;
  vec3 residual = center - mean4;
  float residualLuma = dot(residual, LUMINOSITY_FACTOR);
  vec2 gradient = 0.5 * vec2(dot(f - d, LUMINOSITY_FACTOR), dot(b - h, LUMINOSITY_FACTOR));
  vec3 range = max4 - min4;
  float gate = sharpenGate(residualLuma, gradient, range, CAS_NOISE_FLOOR, CAS_DETAIL_NOISE_FLOOR);
  residual = mix(residual, vec3(residualLuma), CAS_CHROMA_BLEND);
  vec3 outColor = center + residual * gain * gate * clamp(sharpenFactor, 0.0, 1.0);
  vec3 lo = min4 - range * CAS_RING_PAD - 1e-4;
  vec3 hi = max4 + range * CAS_RING_PAD + 1e-4;
  outColor = mix(outColor, clamp(outColor, lo, hi), CAS_RING_BLEND);
  return clamp(outColor, 0.0, 1.0);
}
`

function buildColorUniforms(color: boolean, useColorMatrix: boolean): string {
  if (!color)
    return ''
  return useColorMatrix
    ? 'uniform mat3 colorMatrix;\nuniform vec3 colorOffset;\n'
    : 'uniform float brightness;\nuniform float contrast;\nuniform float saturation;\n'
}

function buildColorBody(color: boolean, useColorMatrix: boolean): string {
  if (!color)
    return ''
  return useColorMatrix
    ? '  color = colorMatrix * color + colorOffset;\n'
    : '  color = mix(vec3(dot(color, LUMINOSITY_FACTOR)), color, saturation / 100.0);\n  color = (contrast / 100.0) * (color - 0.5) + 0.5;\n  color = (brightness / 100.0) * color;\n'
}

/** 按实际启用功能裁剪无关算法、网格分支与中性色彩，保留全部保护与去色带公式。 */
export function buildMainFragmentSource(spec: MainProgramSpec, useColorMatrix: boolean): string {
  const needsTexel = spec.sharpen !== 'none' || spec.debanding
  const needsLuma = spec.sharpen !== 'none' || (spec.color && !useColorMatrix)
  const uniforms = [
    'uniform highp sampler2D data;',
    'uniform vec2 outputResolution;',
    needsTexel ? 'uniform vec2 sourceTexelSize;' : '',
    spec.sharpen !== 'none' ? 'uniform float sharpenFactor;' : '',
    buildColorUniforms(spec.color, useColorMatrix).trimEnd(),
  ].filter(Boolean).join('\n')
  const helpers = [
    needsLuma ? 'const vec3 LUMINOSITY_FACTOR = vec3(0.299, 0.587, 0.114);' : '',
    spec.debanding ? DEBANDING_SPECIALIZED_GLSL : '',
    spec.sharpen !== 'none' ? SHARPEN_GATE_GLSL : '',
    spec.sharpen === 'usm' ? buildUsmGlsl(spec.oneToOne) : '',
    spec.sharpen === 'cas' ? CAS_GLSL : '',
  ].filter(Boolean).join('\n')
  const sharpenStep = spec.sharpen === 'usm'
    ? '  color = usmBoost(uv, color);\n'
    : spec.sharpen === 'cas'
      ? '  color = casBoost(uv, color);\n'
      : ''
  const debandingStep = spec.debanding
    ? '  color = smoothBanding(data, uv, sourceTexelSize, center, color);\n'
    : ''
  const colorStep = buildColorBody(spec.color, useColorMatrix)
  const outputLine = spec.debanding
    ? '  fragColor = vec4(ditherOutput(color), 1.0);'
    : '  fragColor = vec4(color, 1.0);'
  const source = `#version 300 es
precision highp float;
${uniforms}
${helpers}
out vec4 fragColor;
void main() {
  vec2 uv = gl_FragCoord.xy / outputResolution.xy;
  vec3 center = texture(data, uv).rgb;
  vec3 color = center;
${sharpenStep}${debandingStep}${colorStep}${outputLine}
}`
  return spec.flipSourceY ? mapVideoSampling(source, ['data', 'sourceImage']) : source
}

/** 缩放锐化呈现 pass 同样按去色带与色彩开关专用化。 */
export function buildPresentFragmentSource(spec: PresentProgramSpec, useColorMatrix: boolean): string {
  const needsLuma = spec.color && !useColorMatrix
  const uniforms = [
    'uniform highp sampler2D data;',
    spec.debanding ? 'uniform highp sampler2D sourceVideo;' : '',
    'uniform vec2 outputResolution;',
    spec.debanding ? 'uniform vec2 sourceTexelSize;' : '',
    buildColorUniforms(spec.color, useColorMatrix).trimEnd(),
  ].filter(Boolean).join('\n')
  const helpers = [
    needsLuma ? 'const vec3 LUMINOSITY_FACTOR = vec3(0.299, 0.587, 0.114);' : '',
    spec.debanding ? DEBANDING_SPECIALIZED_GLSL : '',
  ].filter(Boolean).join('\n')
  const debandingStep = spec.debanding
    ? '  color = smoothBanding(sourceVideo, uv, sourceTexelSize, texture(sourceVideo, uv).rgb, color);\n'
    : ''
  const colorStep = buildColorBody(spec.color, useColorMatrix)
  const outputLine = spec.debanding
    ? '  fragColor = vec4(ditherOutput(color), 1.0);'
    : '  fragColor = vec4(color, 1.0);'
  const source = `#version 300 es
precision highp float;
${uniforms}
${helpers}
out vec4 fragColor;
void main() {
  vec2 uv = gl_FragCoord.xy / outputResolution.xy;
  vec3 color = texture(data, uv).rgb;
${debandingStep}${colorStep}${outputLine}
}`
  return spec.flipSourceY && spec.debanding ? mapVideoSampling(source, ['sourceVideo', 'sourceImage']) : source
}

/**
 * 绑定单一 WebGL2 context 的同步 LRU Program 缓存（上限 6 个）。
 * 当前配置一律同步编译立即可用，避免异步双配置状态机裂变。
 */
export class WebglProgramCache {
  private readonly entries = new Map<string, CachedEntry>()
  private readonly useColorMatrix: boolean
  private compilationsCount = 0
  private evictionsCount = 0
  private readonly maxEntries: number

  constructor(
    private readonly gl: WebGL2RenderingContext,
    maxEntries = MAX_CACHED_WEBGL_PROGRAMS,
  ) {
    this.maxEntries = Math.max(2, maxEntries)
    this.useColorMatrix = typeof gl.uniformMatrix3fv === 'function' && typeof gl.uniform3f === 'function'
  }

  get size(): number { return this.entries.size }
  get compilations(): number { return this.compilationsCount }
  get evictions(): number { return this.evictionsCount }
  get gpuObjects(): number { return this.entries.size }

  getMain(spec: MainProgramSpec): CachedMainProgram {
    const key = mainProgramKey(spec)
    const cached = this.touch(key)
    if (cached)
      return cached as CachedMainProgram
    const source = buildMainFragmentSource(spec, this.useColorMatrix)
    const program = this.compileAndLink(source, 'webgl2FragmentShaderCompileFailed', 'webgl2ProgramLinkFailed')
    const gl = this.gl
    gl.useProgram(program)
    gl.uniform1i(gl.getUniformLocation(program, 'data'), 0)
    const entry: CachedMainProgram = {
      key,
      program,
      useColorMatrix: this.useColorMatrix,
      outputResolution: gl.getUniformLocation(program, 'outputResolution'),
      sourceTexelSize: spec.sharpen !== 'none' || spec.debanding ? gl.getUniformLocation(program, 'sourceTexelSize') : null,
      sharpenFactor: spec.sharpen !== 'none' ? gl.getUniformLocation(program, 'sharpenFactor') : null,
      brightness: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'brightness') : null,
      contrast: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'contrast') : null,
      saturation: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'saturation') : null,
      colorMatrix: spec.color && this.useColorMatrix ? gl.getUniformLocation(program, 'colorMatrix') : null,
      colorOffset: spec.color && this.useColorMatrix ? gl.getUniformLocation(program, 'colorOffset') : null,
    }
    this.insert(key, entry)
    return entry
  }

  getPresent(spec: PresentProgramSpec): CachedPresentProgram {
    const key = presentProgramKey(spec)
    const cached = this.touch(key)
    if (cached)
      return cached as CachedPresentProgram
    const source = buildPresentFragmentSource(spec, this.useColorMatrix)
    const program = this.compileAndLink(source, 'webgl2PresentShaderCompileFailed', 'webgl2PresentProgramLinkFailed')
    const gl = this.gl
    gl.useProgram(program)
    gl.uniform1i(gl.getUniformLocation(program, 'data'), 0)
    if (spec.debanding)
      gl.uniform1i(gl.getUniformLocation(program, 'sourceVideo'), 1)
    const entry: CachedPresentProgram = {
      key,
      program,
      useColorMatrix: this.useColorMatrix,
      outputResolution: gl.getUniformLocation(program, 'outputResolution'),
      sourceTexelSize: spec.debanding ? gl.getUniformLocation(program, 'sourceTexelSize') : null,
      brightness: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'brightness') : null,
      contrast: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'contrast') : null,
      saturation: spec.color && !this.useColorMatrix ? gl.getUniformLocation(program, 'saturation') : null,
      colorMatrix: spec.color && this.useColorMatrix ? gl.getUniformLocation(program, 'colorMatrix') : null,
      colorOffset: spec.color && this.useColorMatrix ? gl.getUniformLocation(program, 'colorOffset') : null,
    }
    this.insert(key, entry)
    return entry
  }

  dispose(): void {
    for (const entry of this.entries.values()) {
      this.gl.deleteProgram?.(entry.program)
    }
    this.entries.clear()
  }

  private touch(key: string): CachedEntry | undefined {
    const existing = this.entries.get(key)
    if (!existing)
      return undefined
    this.entries.delete(key)
    this.entries.set(key, existing)
    return existing
  }

  private insert(key: string, entry: CachedEntry): void {
    this.entries.set(key, entry)
    while (this.entries.size > this.maxEntries) {
      const oldestKey = this.entries.keys().next().value
      if (oldestKey === undefined || oldestKey === key)
        break
      const evicted = this.entries.get(oldestKey)
      this.entries.delete(oldestKey)
      if (evicted) {
        this.gl.deleteProgram?.(evicted.program)
        this.evictionsCount++
      }
    }
  }

  private compileAndLink(fragmentSource: string, compileErrorPrefix: string, linkErrorPrefix: string): WebGLProgram {
    const gl = this.gl
    const vShader = createFullscreenVertexShader(gl)
    const fShader = gl.createShader(gl.FRAGMENT_SHADER)
    if (!fShader) {
      gl.deleteShader?.(vShader)
      throw new Error(`${compileErrorPrefix}:allocationFailed`)
    }
    let program: WebGLProgram | null = null
    try {
      gl.shaderSource(fShader, fragmentSource)
      gl.compileShader(fShader)
      if (!gl.getShaderParameter(fShader, gl.COMPILE_STATUS)) {
        throw new Error(`${compileErrorPrefix}:${gl.getShaderInfoLog(fShader) ?? 'unknown'}`)
      }
      program = gl.createProgram()
      if (!program) {
        throw new Error(`${linkErrorPrefix}:allocationFailed`)
      }
      gl.attachShader(program, vShader)
      gl.attachShader(program, fShader)
      gl.linkProgram(program)
      if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
        throw new Error(`${linkErrorPrefix}:${gl.getProgramInfoLog(program) ?? 'unknown'}`)
      }
      gl.detachShader?.(program, vShader)
      gl.detachShader?.(program, fShader)
      this.compilationsCount++
      return program
    }
    catch (error) {
      if (program)
        gl.deleteProgram?.(program)
      throw error
    }
    finally {
      gl.deleteShader?.(vShader)
      gl.deleteShader?.(fShader)
    }
  }
}
