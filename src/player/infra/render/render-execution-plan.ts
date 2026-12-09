export type MainSharpenMode = 'none' | 'usm' | 'cas'

export interface ColorAffineTransform {
  /** 列主序 3x3 颜色矩阵，直接供 WebGL `uniformMatrix3fv(..., false, matrix)` 消费。 */
  readonly matrix: Float32Array
  /** 三通道统一的线性偏移 `0.5 * brightness * (1 - contrast)`。 */
  readonly offset: readonly [number, number, number]
}

export interface MainProgramSpec {
  readonly sharpen: MainSharpenMode
  readonly oneToOne: boolean
  readonly debanding: boolean
  readonly color: boolean
  readonly flipSourceY?: boolean
}

export interface PresentProgramSpec {
  readonly debanding: boolean
  readonly color: boolean
  readonly flipSourceY?: boolean
}

export interface FrameExecutionPlanInput {
  videoImportY?: 'upload' | 'sample'
  processing: 'usm' | 'cas'
  sharpness: number
  debanding: boolean
  brightness: number
  contrast: number
  saturation: number
  srEnabled: boolean
  explicitPresentTarget: boolean
  sourceWidth: number
  sourceHeight: number
  outputWidth: number
  outputHeight: number
}

export interface FrameExecutionPlan {
  readonly sourceWidth: number
  readonly sourceHeight: number
  readonly outputWidth: number
  readonly outputHeight: number
  readonly processingWidth: number
  readonly processingHeight: number
  readonly usesReconstruction: boolean
  readonly usesSharpenTarget: boolean
  readonly passes: 1 | 2
  readonly applyColor: boolean
  readonly mainSpec: MainProgramSpec
  readonly presentSpec?: PresentProgramSpec
  readonly mainProgramKey: string
  readonly presentProgramKey?: string
  readonly programKey: string
  readonly uploadStrategy: 'texImage2D'
  readonly videoImportY: 'upload' | 'sample'
  readonly colorTransform: ColorAffineTransform
}

const LUMA_R = 0.299
const LUMA_G = 0.587
const LUMA_B = 0.114

/**
 * 将亮度/对比度/饱和度三步无 clamp 线性变换合并为单次仿射变换 `M * color + offset`。
 * 等价于：mix(dot(c, L), c, sat) -> contrast * (c - 0.5) + 0.5 -> brightness * c。
 */
export function computeColorAffineTransform(
  brightness: number,
  contrast: number,
  saturation: number,
): ColorAffineTransform {
  const b = brightness / 100
  const k = contrast / 100
  const s = saturation / 100
  const scale = b * k
  const oneMinusS = 1 - s
  const lr = LUMA_R * oneMinusS
  const lg = LUMA_G * oneMinusS
  const lb = LUMA_B * oneMinusS
  const off = 0.5 * b * (1 - k)
  // GLSL mat3 按列主序存储：列 0 对应 R 输入，列 1 对应 G 输入，列 2 对应 B 输入。
  const matrix = new Float32Array([
    scale * (lr + s),
    scale * lr,
    scale * lr,
    scale * lg,
    scale * (lg + s),
    scale * lg,
    scale * lb,
    scale * lb,
    scale * (lb + s),
  ])
  return { matrix, offset: [off, off, off] }
}

export function mainProgramKey(spec: MainProgramSpec): string {
  const grid = spec.sharpen === 'usm' ? (spec.oneToOne ? ':1to1' : ':scaled') : ''
  return `main:${spec.sharpen}${grid}:deb${spec.debanding ? 1 : 0}:col${spec.color ? 1 : 0}${spec.flipSourceY ? ':sampleY' : ''}`
}

export function presentProgramKey(spec: PresentProgramSpec): string {
  return `present:deb${spec.debanding ? 1 : 0}:col${spec.color ? 1 : 0}${spec.flipSourceY && spec.debanding ? ':sampleY' : ''}`
}

/**
 * 依据当前配置与真实源/输出尺寸编译不可变执行计划；
 * 仅在配置、尺寸或 context 变化时调用，稳态帧直接复用。
 */
export function compileFrameExecutionPlan(input: FrameExecutionPlanInput): FrameExecutionPlan {
  const sourceWidth = Math.max(1, input.sourceWidth)
  const sourceHeight = Math.max(1, input.sourceHeight)
  const outputWidth = Math.max(1, input.outputWidth)
  const outputHeight = Math.max(1, input.outputHeight)
  const usesReconstruction = input.srEnabled && (outputWidth > sourceWidth || outputHeight > sourceHeight)
  const processingWidth = usesReconstruction ? outputWidth : sourceWidth
  const processingHeight = usesReconstruction ? outputHeight : sourceHeight
  const usesSharpenTarget = input.sharpness > 0 && input.explicitPresentTarget
    && (outputWidth !== processingWidth || outputHeight !== processingHeight)
  const passes: 1 | 2 = usesReconstruction || usesSharpenTarget ? 2 : 1
  const applyColor = input.brightness !== 100 || input.contrast !== 100 || input.saturation !== 100
  const videoImportY = input.videoImportY ?? 'upload'
  const mainOutputWidth = usesSharpenTarget ? processingWidth : outputWidth
  const mainOutputHeight = usesSharpenTarget ? processingHeight : outputHeight
  const mainSpec: MainProgramSpec = {
    sharpen: input.sharpness > 0 ? input.processing : 'none',
    oneToOne: mainOutputWidth === processingWidth && mainOutputHeight === processingHeight,
    debanding: !usesSharpenTarget && input.debanding,
    color: !usesSharpenTarget && applyColor,
    ...(videoImportY === 'sample' && !usesReconstruction ? { flipSourceY: true } : {}),
  }
  const presentSpec: PresentProgramSpec | undefined = usesSharpenTarget
    ? { debanding: input.debanding, color: applyColor, ...(videoImportY === 'sample' ? { flipSourceY: true } : {}) }
    : undefined
  const mainKey = mainProgramKey(mainSpec)
  const presentKey = presentSpec ? presentProgramKey(presentSpec) : undefined
  const programKey = usesReconstruction
    ? `easu${videoImportY === 'sample' ? ':sampleY' : ''}+${mainKey}`
    : presentKey
      ? `${mainKey}+${presentKey}`
      : mainKey
  return {
    sourceWidth,
    sourceHeight,
    outputWidth,
    outputHeight,
    processingWidth,
    processingHeight,
    usesReconstruction,
    usesSharpenTarget,
    passes,
    applyColor,
    mainSpec,
    presentSpec,
    mainProgramKey: mainKey,
    presentProgramKey: presentKey,
    programKey,
    uploadStrategy: 'texImage2D',
    videoImportY,
    colorTransform: computeColorAffineTransform(input.brightness, input.contrast, input.saturation),
  }
}
