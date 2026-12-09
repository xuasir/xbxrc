/** 四点空间去色带复用最终 pass；结构保护和修正均在当前图像网格完成。 */
const SMOOTH_BANDING_GLSL = `
vec3 smoothBanding(highp sampler2D sourceImage, vec2 uv, vec2 texelSize, vec3 center, vec3 processed) {
  vec2 radius = 2.0 * texelSize;
  vec3 left = texture(sourceImage, uv - vec2(radius.x, 0.0)).rgb;
  vec3 right = texture(sourceImage, uv + vec2(radius.x, 0.0)).rgb;
  vec3 top = texture(sourceImage, uv + vec2(0.0, radius.y)).rgb;
  vec3 bottom = texture(sourceImage, uv - vec2(0.0, radius.y)).rgb;
  vec3 lo = min(center, min(min(left, right), min(top, bottom)));
  vec3 hi = max(center, max(max(left, right), max(top, bottom)));
  vec3 range = hi - lo;
  float localContrast = max(range.r, max(range.g, range.b));
  // 单调台阶允许修正；方向反转保护草木、栅栏和低对比周期纹理。
  vec3 turns = abs(left - center) + abs(right - center) - abs(right - left)
    + abs(top - center) + abs(bottom - center) - abs(top - bottom);
  float textureTurn = max(turns.r, max(turns.g, turns.b));
  float textureProtection = smoothstep(0.5 / 255.0, 1.5 / 255.0, textureTurn);
  float weight = 0.35 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, localContrast))
    * (1.0 - textureProtection);
  // 只修正原图台阶，保留经过噪声/过冲保护的锐化增量。
  vec3 correction = ((left + right + top + bottom) * 0.25 - center) * weight;
  return clamp(processed + correction, 0.0, 1.0);
}
`

const DITHER_BODY_GLSL = `  // 固定在输出像素上的半级量化抖动，避免逐帧改变噪声。
  highp uvec2 pixel = uvec2(gl_FragCoord.xy);
  highp uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
  noise ^= noise >> 16;
  noise *= 0x7feb352du;
  noise ^= noise >> 15;
  return clamp(color + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0, 0.0, 1.0);`

/** 专用化 shader 在编译期裁剪去色带开关，省略运行时 uniform 分支。 */
export const DEBANDING_SPECIALIZED_GLSL = `${SMOOTH_BANDING_GLSL}
vec3 ditherOutput(vec3 color) {
${DITHER_BODY_GLSL}
}
`

export const DEBANDING_GLSL = `
uniform bool debanding;
${SMOOTH_BANDING_GLSL}
vec3 ditherOutput(vec3 color) {
  if (!debanding)
    return color;
${DITHER_BODY_GLSL}
}
`
