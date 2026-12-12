#include <metal_stdlib>
using namespace metal;

// 编译期专用化常量：未启用的画质分支直接裁剪，零运行时分支开销。
constant bool kUseColor [[function_constant(0)]];
constant bool kUseDebanding [[function_constant(1)]];
constant bool kUseDither [[function_constant(2)]];
// 0 = None, 1 = USM, 2 = CAS
constant uint kSharpenMode [[function_constant(3)]];

struct VertexOut {
    float4 pos [[position]];
    float2 uv;
};

struct ScaleUniform {
    float2 scale;
};

struct FragmentUniform {
    float4 yuvRow0;
    float4 yuvRow1;
    float4 yuvRow2;
    float4 yuvOffset;
    float4 colorRow0;
    float4 colorRow1;
    float4 colorRow2;
    float4 colorOffset;
    float2 texelSize;
    float sharpenStrength;
    float _pad;
};

struct Fsr1Uniform {
    float2 srcSize;
    float2 outSize;
    float2 invSrcSize;
    float2 invOutSize;
};

// 与 PC 端 `sharpening-tuning.ts` 保持同一组调参常量。
constant float3 kSharpenLuma = float3(0.299, 0.587, 0.114);
constant float kCasEdgeWeight = 5.2;
constant float kCasGainMax = 2.0;
constant float kCasNoiseFloor = 1.5 / 255.0;
constant float kCasDetailNoiseFloor = 1.0 / 255.0;
constant float kCasGateRamp = 2.0;
constant float kCasRingPad = 0.38;
constant float kCasRingBlend = 0.92;
constant float kCasChromaBlend = 0.85;
constant float kUsmGainScale = 4.0 / 3.0;
constant float kUsmNoiseFloor = 1.0 / 255.0;
constant float kUsmDetailNoiseFloor = 0.65 / 255.0;
constant float kDetailGradFloor = 0.5 / 255.0;
constant float kDetailGradFull = 2.0 / 255.0;

vertex VertexOut xbx_vs(
    uint vid [[vertex_id]],
    constant ScaleUniform &u [[buffer(0)]]
) {
    constexpr float2 pos[4] = {
        float2(-1.0, -1.0),
        float2(1.0, -1.0),
        float2(-1.0, 1.0),
        float2(1.0, 1.0)
    };
    constexpr float2 uv[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut o;
    o.pos = float4(pos[vid] * u.scale, 0.0, 1.0);
    o.uv = uv[vid];
    return o;
}

inline float3 sampleNv12Rgb(
    texture2d<float> yTex,
    texture2d<float> uvTex,
    sampler s,
    float2 uv,
    constant FragmentUniform &u
) {
    float y = yTex.sample(s, uv).r;
    float2 cbcr = uvTex.sample(s, uv).rg;
    float3 yuv = float3(y, cbcr.x, cbcr.y) - u.yuvOffset.xyz;
    float3 rgb = float3(
        dot(u.yuvRow0.xyz, yuv),
        dot(u.yuvRow1.xyz, yuv),
        dot(u.yuvRow2.xyz, yuv)
    );
    return saturate(rgb);
}

inline float resolveSharpenGate(
    float residualLuma,
    float directionalContrast,
    float localLumaRange,
    float noiseFloor,
    float detailNoiseFloor
) {
    float structure = smoothstep(kDetailGradFloor, kDetailGradFull, directionalContrast)
        * saturate(directionalContrast / max(localLumaRange, noiseFloor));
    float floorVal = mix(noiseFloor, detailNoiseFloor, structure);
    return smoothstep(floorVal, floorVal * kCasGateRamp, abs(residualLuma));
}

inline float3 applyCas(
    float3 center,
    float3 up,
    float3 down,
    float3 left,
    float3 right,
    float strength
) {
    float3 min4 = min(center, min(min(up, down), min(left, right)));
    float3 max4 = max(center, max(max(up, down), max(left, right)));
    float lumaMin = dot(min4, kSharpenLuma);
    float lumaMax = dot(max4, kSharpenLuma);
    float adaptive = saturate(min(lumaMin, 2.0 - lumaMax) / max(lumaMax, 1e-4));
    float rootA = sqrt(adaptive);
    float gain = min((4.0 * rootA) / max(kCasEdgeWeight - 4.0 * rootA, 1e-3), kCasGainMax);

    float3 mean4 = (up + down + left + right) * 0.25;
    float3 residual = center - mean4;
    float residualLuma = dot(residual, kSharpenLuma);
    float directionalContrast = (
        abs(dot(right, kSharpenLuma) - dot(left, kSharpenLuma))
        + abs(dot(up, kSharpenLuma) - dot(down, kSharpenLuma))
    ) * 0.5;
    float gate = resolveSharpenGate(
        residualLuma,
        directionalContrast,
        lumaMax - lumaMin,
        kCasNoiseFloor,
        kCasDetailNoiseFloor
    );
    float3 shaped = mix(residual, float3(residualLuma), kCasChromaBlend);
    float scale = gain * gate * saturate(strength);
    float3 sharpened = center + shaped * scale;

    float3 range = max4 - min4;
    float3 lo = min4 - range * kCasRingPad - 1e-4;
    float3 hi = max4 + range * kCasRingPad + 1e-4;
    float3 limited = clamp(sharpened, lo, hi);
    return saturate(mix(sharpened, limited, kCasRingBlend));
}

inline float3 applyUsmKernel(
    float3 center,
    float3 left,
    float3 right,
    float3 up,
    float3 down,
    float3 ul,
    float3 ur,
    float3 dl,
    float3 dr,
    float strength
) {
    float3 blur = (
        center * 4.0
        + (left + right + up + down) * 2.0
        + (ul + ur + dl + dr)
    ) / 16.0;

    float3 minN = min(center, min(min(left, right), min(up, down)));
    minN = min(minN, min(min(ul, ur), min(dl, dr)));
    float3 maxN = max(center, max(max(left, right), max(up, down)));
    maxN = max(maxN, max(max(ul, ur), max(dl, dr)));

    float3 residual = center - blur;
    float residualLuma = dot(residual, kSharpenLuma);
    float directionalContrast = (
        abs(dot(right, kSharpenLuma) - dot(left, kSharpenLuma))
        + abs(dot(up, kSharpenLuma) - dot(down, kSharpenLuma))
    ) * 0.5;
    float localRange = dot(maxN, kSharpenLuma) - dot(minN, kSharpenLuma);
    float gate = resolveSharpenGate(
        residualLuma,
        directionalContrast,
        localRange,
        kUsmNoiseFloor,
        kUsmDetailNoiseFloor
    );
    float3 shaped = mix(residual, float3(residualLuma), kCasChromaBlend);
    float3 sharpened = center + shaped * (saturate(strength) * kUsmGainScale * gate);

    float3 range = maxN - minN;
    float3 lo = minN - range * kCasRingPad - 1e-4;
    float3 hi = maxN + range * kCasRingPad + 1e-4;
    float3 limited = clamp(sharpened, lo, hi);
    return saturate(mix(sharpened, limited, kCasRingBlend));
}

inline float3 applyUsm(
    texture2d<float> yTex,
    texture2d<float> uvTex,
    sampler s,
    float2 uv,
    float3 center,
    constant FragmentUniform &u
) {
    float2 dx = float2(u.texelSize.x, 0.0);
    float2 dy = float2(0.0, u.texelSize.y);
    float3 left = sampleNv12Rgb(yTex, uvTex, s, uv - dx, u);
    float3 right = sampleNv12Rgb(yTex, uvTex, s, uv + dx, u);
    float3 up = sampleNv12Rgb(yTex, uvTex, s, uv - dy, u);
    float3 down = sampleNv12Rgb(yTex, uvTex, s, uv + dy, u);
    float3 ul = sampleNv12Rgb(yTex, uvTex, s, uv - dx - dy, u);
    float3 ur = sampleNv12Rgb(yTex, uvTex, s, uv + dx - dy, u);
    float3 dl = sampleNv12Rgb(yTex, uvTex, s, uv - dx + dy, u);
    float3 dr = sampleNv12Rgb(yTex, uvTex, s, uv + dx + dy, u);
    return applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, u.sharpenStrength);
}

inline float3 applySmoothBanding(
    texture2d<float> yTex,
    texture2d<float> uvTex,
    sampler s,
    float2 uv,
    float3 center,
    float3 processed,
    constant FragmentUniform &u
) {
    float2 radius = 2.0 * u.texelSize;
    float3 left = sampleNv12Rgb(yTex, uvTex, s, uv - float2(radius.x, 0.0), u);
    float3 right = sampleNv12Rgb(yTex, uvTex, s, uv + float2(radius.x, 0.0), u);
    float3 top = sampleNv12Rgb(yTex, uvTex, s, uv - float2(0.0, radius.y), u);
    float3 bottom = sampleNv12Rgb(yTex, uvTex, s, uv + float2(0.0, radius.y), u);

    float3 lo = min(center, min(min(left, right), min(top, bottom)));
    float3 hi = max(center, max(max(left, right), max(top, bottom)));
    float3 range = hi - lo;
    float localContrast = max(range.r, max(range.g, range.b));
    // 方向反转保护：抑制草木、栅栏和周期弱纹理被误平滑。
    float3 turns = abs(left - center) + abs(right - center) - abs(right - left)
        + abs(top - center) + abs(bottom - center) - abs(top - bottom);
    float textureTurn = max(turns.r, max(turns.g, turns.b));
    float textureProtection = smoothstep(0.5 / 255.0, 1.5 / 255.0, textureTurn);
    float weight = 0.35 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, localContrast))
        * (1.0 - textureProtection);
    float3 correction = ((left + right + top + bottom) * 0.25 - center) * weight;
    return saturate(processed + correction);
}

inline float3 applyFixedDither(float3 rgb, float2 fragPos) {
    uint2 pixel = uint2(fragPos);
    uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
    noise ^= noise >> 16;
    noise *= 0x7feb352du;
    noise ^= noise >> 15;
    return saturate(rgb + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0);
}

// 0 中间纹理单 Pass（无 SR 或无需放大时）
fragment float4 xbx_fs(
    VertexOut in [[stage_in]],
    texture2d<float> yTex [[texture(0)]],
    texture2d<float> uvTex [[texture(1)]],
    constant FragmentUniform &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = sampleNv12Rgb(yTex, uvTex, s, in.uv, u);
    float3 rgb = center;

    if (kSharpenMode == 1u) {
        rgb = applyUsm(yTex, uvTex, s, in.uv, center, u);
    } else if (kSharpenMode == 2u) {
        float2 dx = float2(u.texelSize.x, 0.0);
        float2 dy = float2(0.0, u.texelSize.y);
        float3 left = sampleNv12Rgb(yTex, uvTex, s, in.uv - dx, u);
        float3 right = sampleNv12Rgb(yTex, uvTex, s, in.uv + dx, u);
        float3 up = sampleNv12Rgb(yTex, uvTex, s, in.uv - dy, u);
        float3 down = sampleNv12Rgb(yTex, uvTex, s, in.uv + dy, u);
        rgb = applyCas(center, up, down, left, right, u.sharpenStrength);
    }

    if (kUseDebanding) {
        rgb = applySmoothBanding(yTex, uvTex, s, in.uv, center, rgb, u);
    }

    if (kUseColor) {
        rgb = saturate(float3(
            dot(u.colorRow0.xyz, rgb) + u.colorOffset.x,
            dot(u.colorRow1.xyz, rgb) + u.colorOffset.y,
            dot(u.colorRow2.xyz, rgb) + u.colorOffset.z
        ));
    }

    if (kUseDither) {
        rgb = applyFixedDither(rgb, in.pos.xy);
    }

    return float4(rgb, 1.0);
}

// Phase 3 Pass 1：离屏预处理（NV12 -> 去色带 -> 仿射调色 -> RGBA16F），不提前锐化/抖动。
fragment float4 xbx_sr_prep_fs(
    VertexOut in [[stage_in]],
    texture2d<float> yTex [[texture(0)]],
    texture2d<float> uvTex [[texture(1)]],
    constant FragmentUniform &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = sampleNv12Rgb(yTex, uvTex, s, in.uv, u);
    float3 rgb = center;

    if (kUseDebanding) {
        rgb = applySmoothBanding(yTex, uvTex, s, in.uv, center, rgb, u);
    }

    if (kUseColor) {
        rgb = saturate(float3(
            dot(u.colorRow0.xyz, rgb) + u.colorOffset.x,
            dot(u.colorRow1.xyz, rgb) + u.colorOffset.y,
            dot(u.colorRow2.xyz, rgb) + u.colorOffset.z
        ));
    }

    return float4(rgb, 1.0);
}

// Phase 3 Pass 2（FSR1 EASU 回退路径）：12-tap 边缘自适应空间超分（Compute Shader）。
inline void fsrEasuSet(
    thread float2 &dir,
    thread float &len,
    float2 pp,
    bool biS,
    bool biT,
    bool biU,
    bool biV,
    float lA,
    float lB,
    float lC,
    float lD,
    float lE
) {
    float w = 0.0;
    if (biS) w = (1.0 - pp.x) * (1.0 - pp.y);
    if (biT) w = pp.x * (1.0 - pp.y);
    if (biU) w = (1.0 - pp.x) * pp.y;
    if (biV) w = pp.x * pp.y;

    float dc = lD - lC;
    float cb = lC - lB;
    float lenX = max(abs(dc), abs(cb));
    lenX = lenX > 1e-6 ? (1.0 / lenX) : 0.0;
    float dirX = lD - lB;
    dir.x += dirX * w;
    lenX = saturate(abs(dirX) * lenX);
    lenX *= lenX;
    len += lenX * w;

    float ec = lE - lC;
    float ca = lC - lA;
    float lenY = max(abs(ec), abs(ca));
    lenY = lenY > 1e-6 ? (1.0 / lenY) : 0.0;
    float dirY = lE - lA;
    dir.y += dirY * w;
    lenY = saturate(abs(dirY) * lenY);
    lenY *= lenY;
    len += lenY * w;
}

inline void fsrEasuTap(
    thread float3 &aC,
    thread float &aW,
    float2 off,
    float2 dir,
    float2 len,
    float lob,
    float clp,
    float3 c
) {
    float2 v;
    v.x = (off.x * dir.x) + (off.y * dir.y);
    v.y = (off.x * (-dir.y)) + (off.y * dir.x);
    v *= len;
    float d2 = min(dot(v, v), clp);
    float wB = (2.0 / 5.0) * d2 - 1.0;
    float wA = lob * d2 - 1.0;
    wB *= wB;
    wA *= wA;
    wB = (25.0 / 16.0) * wB - (25.0 / 16.0 - 1.0);
    float w = wB * wA;
    aC += c * w;
    aW += w;
}

inline float3 loadClampedRgb(texture2d<float, access::read> tex, int2 coord, int2 maxCoord) {
    return tex.read(uint2(clamp(coord, int2(0), maxCoord))).rgb;
}

kernel void xbx_fsr1_easu(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant Fsr1Uniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outW = uint(u.outSize.x);
    uint outH = uint(u.outSize.y);
    if (gid.x >= outW || gid.y >= outH) return;

    int2 maxSrc = int2(int(u.srcSize.x) - 1, int(u.srcSize.y) - 1);
    float2 pp = (float2(gid) + 0.5) * (u.srcSize * u.invOutSize) - 0.5;
    float2 fp = floor(pp);
    pp -= fp;
    int2 base = int2(fp);

    // 12-tap 十字邻域（b,c / e,f,g,h / i,j,k,l / n,o）
    float3 b = loadClampedRgb(inTex, base + int2(0, -1), maxSrc);
    float3 c = loadClampedRgb(inTex, base + int2(1, -1), maxSrc);
    float3 e = loadClampedRgb(inTex, base + int2(-1, 0), maxSrc);
    float3 f = loadClampedRgb(inTex, base + int2(0, 0), maxSrc);
    float3 g = loadClampedRgb(inTex, base + int2(1, 0), maxSrc);
    float3 h = loadClampedRgb(inTex, base + int2(2, 0), maxSrc);
    float3 i = loadClampedRgb(inTex, base + int2(-1, 1), maxSrc);
    float3 j = loadClampedRgb(inTex, base + int2(0, 1), maxSrc);
    float3 k = loadClampedRgb(inTex, base + int2(1, 1), maxSrc);
    float3 l = loadClampedRgb(inTex, base + int2(2, 1), maxSrc);
    float3 n = loadClampedRgb(inTex, base + int2(0, 2), maxSrc);
    float3 o = loadClampedRgb(inTex, base + int2(1, 2), maxSrc);

    float bL = b.b * 0.5 + (b.r * 0.5 + b.g);
    float cL = c.b * 0.5 + (c.r * 0.5 + c.g);
    float eL = e.b * 0.5 + (e.r * 0.5 + e.g);
    float fL = f.b * 0.5 + (f.r * 0.5 + f.g);
    float gL = g.b * 0.5 + (g.r * 0.5 + g.g);
    float hL = h.b * 0.5 + (h.r * 0.5 + h.g);
    float iL = i.b * 0.5 + (i.r * 0.5 + i.g);
    float jL = j.b * 0.5 + (j.r * 0.5 + j.g);
    float kL = k.b * 0.5 + (k.r * 0.5 + k.g);
    float lL = l.b * 0.5 + (l.r * 0.5 + l.g);
    float nL = n.b * 0.5 + (n.r * 0.5 + n.g);
    float oL = o.b * 0.5 + (o.r * 0.5 + o.g);

    float2 dir = float2(0.0);
    float len = 0.0;
    fsrEasuSet(dir, len, pp, true, false, false, false, bL, eL, fL, gL, jL);
    fsrEasuSet(dir, len, pp, false, true, false, false, cL, fL, gL, hL, kL);
    fsrEasuSet(dir, len, pp, false, false, true, false, fL, iL, jL, kL, nL);
    fsrEasuSet(dir, len, pp, false, false, false, true, gL, jL, kL, lL, oL);

    float2 dir2 = dir * dir;
    float dirR = dir2.x + dir2.y;
    bool zro = dirR < (1.0 / 32768.0);
    dirR = zro ? 1.0 : rsqrt(dirR);
    dir.x = zro ? 1.0 : dir.x;
    dir *= dirR;

    len *= 0.5;
    len *= len;
    float stretch = (dir.x * dir.x + dir.y * dir.y) / max(abs(dir.x), abs(dir.y));
    float2 len2 = float2(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
    float lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
    float clp = 1.0 / lob;

    float3 min4 = min(min(f, g), min(j, k));
    float3 max4 = max(max(f, g), max(j, k));

    float3 aC = float3(0.0);
    float aW = 0.0;
    fsrEasuTap(aC, aW, float2( 0.0, -1.0) - pp, dir, len2, lob, clp, b);
    fsrEasuTap(aC, aW, float2( 1.0, -1.0) - pp, dir, len2, lob, clp, c);
    fsrEasuTap(aC, aW, float2(-1.0,  1.0) - pp, dir, len2, lob, clp, i);
    fsrEasuTap(aC, aW, float2( 0.0,  1.0) - pp, dir, len2, lob, clp, j);
    fsrEasuTap(aC, aW, float2( 0.0,  0.0) - pp, dir, len2, lob, clp, f);
    fsrEasuTap(aC, aW, float2(-1.0,  0.0) - pp, dir, len2, lob, clp, e);
    fsrEasuTap(aC, aW, float2( 1.0,  1.0) - pp, dir, len2, lob, clp, k);
    fsrEasuTap(aC, aW, float2( 2.0,  1.0) - pp, dir, len2, lob, clp, l);
    fsrEasuTap(aC, aW, float2( 2.0,  0.0) - pp, dir, len2, lob, clp, h);
    fsrEasuTap(aC, aW, float2( 1.0,  0.0) - pp, dir, len2, lob, clp, g);
    fsrEasuTap(aC, aW, float2( 1.0,  2.0) - pp, dir, len2, lob, clp, o);
    fsrEasuTap(aC, aW, float2( 0.0,  2.0) - pp, dir, len2, lob, clp, n);

    float3 pix = clamp(aC / max(aW, 1e-5), min4, max4);
    outTex.write(float4(saturate(pix), 1.0), gid);
}

// Phase 3 Pass 3：短呈现（超分结果 -> 放大后 USM/CAS 锐化 -> 输出端单次固定抖动 -> Drawable）。
fragment float4 xbx_sr_present_fs(
    VertexOut in [[stage_in]],
    texture2d<float> srTex [[texture(0)]],
    constant FragmentUniform &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = srTex.sample(s, in.uv).rgb;
    float3 rgb = center;

    if (kSharpenMode == 1u) {
        float2 dx = float2(u.texelSize.x, 0.0);
        float2 dy = float2(0.0, u.texelSize.y);
        float3 left = srTex.sample(s, in.uv - dx).rgb;
        float3 right = srTex.sample(s, in.uv + dx).rgb;
        float3 up = srTex.sample(s, in.uv - dy).rgb;
        float3 down = srTex.sample(s, in.uv + dy).rgb;
        float3 ul = srTex.sample(s, in.uv - dx - dy).rgb;
        float3 ur = srTex.sample(s, in.uv + dx - dy).rgb;
        float3 dl = srTex.sample(s, in.uv - dx + dy).rgb;
        float3 dr = srTex.sample(s, in.uv + dx + dy).rgb;
        rgb = applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, u.sharpenStrength);
    } else if (kSharpenMode == 2u) {
        float2 dx = float2(u.texelSize.x, 0.0);
        float2 dy = float2(0.0, u.texelSize.y);
        float3 left = srTex.sample(s, in.uv - dx).rgb;
        float3 right = srTex.sample(s, in.uv + dx).rgb;
        float3 up = srTex.sample(s, in.uv - dy).rgb;
        float3 down = srTex.sample(s, in.uv + dy).rgb;
        rgb = applyCas(center, up, down, left, right, u.sharpenStrength);
    }

    if (kUseDither) {
        rgb = applyFixedDither(rgb, in.pos.xy);
    }

    return float4(saturate(rgb), 1.0);
}

// ============================================================================
// Phase 4 · 桌面增强型 Tier 1 纯 Shader 双向光流（单 CB 离屏）
// ① Census/梯度特征粗匹配 ② 双向 LK 精化 ③ Edge-Aware 双边流场精化
// ④ 多帧时序静态 HUD 概率图 ⑤ 前向置信度引导遮挡推理与原始 NV12 采样合成
// ============================================================================

struct FgUniform {
    float4 yuvRow0;
    float4 yuvRow1;
    float4 yuvRow2;
    float4 yuvOffset;
    uint2 srcSize;
    uint2 workSize;
    uint2 levelSize;
    uint2 prevLevelSize;
    float phase;
    float flowScale;
    float hudDecay;
    float sceneCutThreshold;
};

struct FgSceneCutStats {
    atomic_uint sadAccum;
    atomic_uint highDiffCount;
    atomic_uint pixelCount;
    uint _pad;
};

inline float sampleLumaClamped(texture2d<float, access::read> tex, int2 coord, int2 maxCoord) {
    return tex.read(uint2(clamp(coord, int2(0), maxCoord))).r;
}

inline float2 sampleFlowClamped(texture2d<float, access::read> tex, int2 coord, int2 maxCoord) {
    return tex.read(uint2(clamp(coord, int2(0), maxCoord))).rg;
}

// 计算 3x3 邻域 8-bit Census 描述子（抗光照变化与 H.264 块抖动）
inline uint computeCensus8(texture2d<float, access::read> tex, int2 p, int2 maxCoord) {
    float c = sampleLumaClamped(tex, p, maxCoord);
    const float eps = 0.004;
    uint bits = 0u;
    bits |= (sampleLumaClamped(tex, p + int2(-1, -1), maxCoord) > c + eps) ? (1u << 0) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2( 0, -1), maxCoord) > c + eps) ? (1u << 1) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2( 1, -1), maxCoord) > c + eps) ? (1u << 2) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2(-1,  0), maxCoord) > c + eps) ? (1u << 3) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2( 1,  0), maxCoord) > c + eps) ? (1u << 4) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2(-1,  1), maxCoord) > c + eps) ? (1u << 5) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2( 0,  1), maxCoord) > c + eps) ? (1u << 6) : 0u;
    bits |= (sampleLumaClamped(tex, p + int2( 1,  1), maxCoord) > c + eps) ? (1u << 7) : 0u;
    return bits;
}

// Kernel 1：从原始解码 NV12 Y 平面直接构造 L0 亮度金字塔（避开人工锐化与去色带）
kernel void xbx_fg_pyramid_l0(
    texture2d<float, access::sample> nv12Y [[texture(0)]],
    texture2d<float, access::write> outL0 [[texture(1)]],
    constant FgUniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.workSize.x || gid.y >= u.workSize.y) return;
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid) + 0.5) / float2(u.workSize);
    float2 duv = 0.25 / float2(u.workSize);
    float l0 = nv12Y.sample(s, uv + float2(-duv.x, -duv.y)).r;
    float l1 = nv12Y.sample(s, uv + float2( duv.x, -duv.y)).r;
    float l2 = nv12Y.sample(s, uv + float2(-duv.x,  duv.y)).r;
    float l3 = nv12Y.sample(s, uv + float2( duv.x,  duv.y)).r;
    float avg = 0.25 * (l0 + l1 + l2 + l3);
    outL0.write(float4(avg, 0.0, 0.0, 1.0), gid);
}

// Kernel 2：2x2 盒滤波下采样构造 L1 / L2 / L3
kernel void xbx_fg_pyramid_down(
    texture2d<float, access::read> srcTex [[texture(0)]],
    texture2d<float, access::write> dstTex [[texture(1)]],
    constant FgUniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.levelSize.x || gid.y >= u.levelSize.y) return;
    int2 maxSrc = int2(int(u.prevLevelSize.x) - 1, int(u.prevLevelSize.y) - 1);
    int2 base = int2(gid) * 2;
    float s0 = sampleLumaClamped(srcTex, base + int2(0, 0), maxSrc);
    float s1 = sampleLumaClamped(srcTex, base + int2(1, 0), maxSrc);
    float s2 = sampleLumaClamped(srcTex, base + int2(0, 1), maxSrc);
    float s3 = sampleLumaClamped(srcTex, base + int2(1, 1), maxSrc);
    dstTex.write(float4(0.25 * (s0 + s1 + s2 + s3), 0.0, 0.0, 1.0), gid);
}

// Kernel 3：L3 场景切换并行归约（零 CPU 阻塞，直接供 Warp 阶段内联读取）
kernel void xbx_fg_scene_cut_reduce(
    texture2d<float, access::read> prevL3 [[texture(0)]],
    texture2d<float, access::read> currL3 [[texture(1)]],
    device FgSceneCutStats *stats [[buffer(0)]],
    constant FgUniform &u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]]
) {
    threadgroup uint sharedSad[256];
    threadgroup uint sharedHigh[256];
    threadgroup uint sharedCount[256];

    uint sad = 0u;
    uint high = 0u;
    uint valid = 0u;
    if (gid.x < u.levelSize.x && gid.y < u.levelSize.y) {
        float a = prevL3.read(gid).r;
        float b = currL3.read(gid).r;
        float diff = abs(a - b);
        sad = uint(clamp(diff * 1024.0, 0.0, 1024.0));
        high = (diff > 0.18) ? 1u : 0u;
        valid = 1u;
    }
    sharedSad[tid] = sad;
    sharedHigh[tid] = high;
    sharedCount[tid] = valid;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            sharedSad[tid] += sharedSad[tid + stride];
            sharedHigh[tid] += sharedHigh[tid + stride];
            sharedCount[tid] += sharedCount[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (tid == 0u && sharedCount[0] > 0u) {
        atomic_fetch_add_explicit(&stats->sadAccum, sharedSad[0], memory_order_relaxed);
        atomic_fetch_add_explicit(&stats->highDiffCount, sharedHigh[0], memory_order_relaxed);
        atomic_fetch_add_explicit(&stats->pixelCount, sharedCount[0], memory_order_relaxed);
    }
}

// Kernel 4：L3 Census + 梯度复合特征粗搜索（同时产出前向与后向粗流场）
kernel void xbx_fg_coarse_census(
    texture2d<float, access::read> prevL3 [[texture(0)]],
    texture2d<float, access::read> currL3 [[texture(1)]],
    texture2d<float, access::write> outFlowF [[texture(2)]],
    texture2d<float, access::write> outFlowB [[texture(3)]],
    constant FgUniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.levelSize.x || gid.y >= u.levelSize.y) return;
    int2 maxC = int2(int(u.levelSize.x) - 1, int(u.levelSize.y) - 1);
    int2 p = int2(gid);

    uint censusA = computeCensus8(prevL3, p, maxC);
    uint censusB = computeCensus8(currL3, p, maxC);
    float lumaA = sampleLumaClamped(prevL3, p, maxC);
    float lumaB = sampleLumaClamped(currL3, p, maxC);
    float gxA = sampleLumaClamped(prevL3, p + int2(1, 0), maxC) - sampleLumaClamped(prevL3, p - int2(1, 0), maxC);
    float gyA = sampleLumaClamped(prevL3, p + int2(0, 1), maxC) - sampleLumaClamped(prevL3, p - int2(0, 1), maxC);
    float gxB = sampleLumaClamped(currL3, p + int2(1, 0), maxC) - sampleLumaClamped(currL3, p - int2(1, 0), maxC);
    float gyB = sampleLumaClamped(currL3, p + int2(0, 1), maxC) - sampleLumaClamped(currL3, p - int2(0, 1), maxC);

    float bestCostF = 1e9;
    float2 bestF = float2(0.0);
    float bestCostB = 1e9;
    float2 bestB = float2(0.0);

    // 半径 ±5（L3 级等价于 L0 上 ±40 px 大位移），步长 1 兼顾精度与速度
    for (int dy = -5; dy <= 5; ++dy) {
        for (int dx = -5; dx <= 5; ++dx) {
            int2 q = p + int2(dx, dy);
            float reg = 0.0025 * (float(dx * dx + dy * dy));

            // Forward: A(p) -> B(q)
            uint cBq = computeCensus8(currL3, q, maxC);
            float hamF = float(popcount(censusA ^ cBq)) * (1.0 / 8.0);
            float lBq = sampleLumaClamped(currL3, q, maxC);
            float gxBq = sampleLumaClamped(currL3, q + int2(1, 0), maxC) - sampleLumaClamped(currL3, q - int2(1, 0), maxC);
            float gyBq = sampleLumaClamped(currL3, q + int2(0, 1), maxC) - sampleLumaClamped(currL3, q - int2(0, 1), maxC);
            float costF = hamF * 0.55 + abs(lumaA - lBq) * 0.85 + (abs(gxA - gxBq) + abs(gyA - gyBq)) * 0.35 + reg;
            if (costF < bestCostF) {
                bestCostF = costF;
                bestF = float2(float(dx), float(dy));
            }

            // Backward: B(p) -> A(q)
            uint cAq = computeCensus8(prevL3, q, maxC);
            float hamB = float(popcount(censusB ^ cAq)) * (1.0 / 8.0);
            float lAq = sampleLumaClamped(prevL3, q, maxC);
            float gxAq = sampleLumaClamped(prevL3, q + int2(1, 0), maxC) - sampleLumaClamped(prevL3, q - int2(1, 0), maxC);
            float gyAq = sampleLumaClamped(prevL3, q + int2(0, 1), maxC) - sampleLumaClamped(prevL3, q - int2(0, 1), maxC);
            float costB = hamB * 0.55 + abs(lumaB - lAq) * 0.85 + (abs(gxB - gxAq) + abs(gyB - gyAq)) * 0.35 + reg;
            if (costB < bestCostB) {
                bestCostB = costB;
                bestB = float2(float(dx), float(dy));
            }
        }
    }

    outFlowF.write(float4(bestF, 0.0, 0.0), gid);
    outFlowB.write(float4(bestB, 0.0, 0.0), gid);
}

// Kernel 5：多级双向 Lucas-Kanade 精化（从粗流场上采样并做 2 轮加权 3x3 梯度求解）
inline float2 refineLkDirection(
    texture2d<float, access::sample> refTex,
    texture2d<float, access::sample> tgtTex,
    sampler s,
    float2 uv,
    float2 invSize,
    float2 initFlow
) {
    float2 flow = initFlow;
    for (int iter = 0; iter < 2; ++iter) {
        float sxx = 1e-4;
        float syy = 1e-4;
        float sxy = 0.0;
        float sxt = 0.0;
        float syt = 0.0;
        for (int oy = -1; oy <= 1; ++oy) {
            for (int ox = -1; ox <= 1; ++ox) {
                float w = (ox == 0 && oy == 0) ? 2.0 : 1.0;
                float2 off = float2(float(ox), float(oy)) * invSize;
                float2 pUv = uv + off;
                float2 qUv = pUv + flow * invSize;
                float i0 = refTex.sample(s, pUv).r;
                float i1 = tgtTex.sample(s, qUv).r;
                float ix = 0.5 * (tgtTex.sample(s, qUv + float2(invSize.x, 0.0)).r - tgtTex.sample(s, qUv - float2(invSize.x, 0.0)).r);
                float iy = 0.5 * (tgtTex.sample(s, qUv + float2(0.0, invSize.y)).r - tgtTex.sample(s, qUv - float2(0.0, invSize.y)).r);
                float it = i1 - i0;
                sxx += w * ix * ix;
                syy += w * iy * iy;
                sxy += w * ix * iy;
                sxt += w * ix * it;
                syt += w * iy * it;
            }
        }
        float det = sxx * syy - sxy * sxy;
        if (det > 1e-5) {
            float2 delta = float2(
                -(syy * sxt - sxy * syt) / det,
                -(sxx * syt - sxy * sxt) / det
            );
            flow += clamp(delta, float2(-2.0), float2(2.0));
        }
    }
    return clamp(flow, float2(-64.0), float2(64.0));
}

kernel void xbx_fg_refine_lk(
    texture2d<float, access::sample> prevLvl [[texture(0)]],
    texture2d<float, access::sample> currLvl [[texture(1)]],
    texture2d<float, access::sample> coarseFlowF [[texture(2)]],
    texture2d<float, access::sample> coarseFlowB [[texture(3)]],
    texture2d<float, access::write> outFlowF [[texture(4)]],
    texture2d<float, access::write> outFlowB [[texture(5)]],
    constant FgUniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.levelSize.x || gid.y >= u.levelSize.y) return;
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 invSize = 1.0 / float2(u.levelSize);
    float2 uv = (float2(gid) + 0.5) * invSize;

    float2 initF = coarseFlowF.sample(s, uv).rg * u.flowScale;
    float2 initB = coarseFlowB.sample(s, uv).rg * u.flowScale;

    float2 refF = refineLkDirection(prevLvl, currLvl, s, uv, invSize, initF);
    float2 refB = refineLkDirection(currLvl, prevLvl, s, uv, invSize, initB);

    outFlowF.write(float4(refF, 0.0, 0.0), gid);
    outFlowB.write(float4(refB, 0.0, 0.0), gid);
}

// Kernel 6：Edge-Aware 双边流场精化（抑制物体轮廓果冻/边缘拉伸）
kernel void xbx_fg_bilateral_smooth(
    texture2d<float, access::read> prevL0 [[texture(0)]],
    texture2d<float, access::read> currL0 [[texture(1)]],
    texture2d<float, access::read> inFlowF [[texture(2)]],
    texture2d<float, access::read> inFlowB [[texture(3)]],
    texture2d<float, access::write> outFlowF [[texture(4)]],
    texture2d<float, access::write> outFlowB [[texture(5)]],
    constant FgUniform &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.levelSize.x || gid.y >= u.levelSize.y) return;
    int2 maxC = int2(int(u.levelSize.x) - 1, int(u.levelSize.y) - 1);
    int2 p = int2(gid);

    float cA = sampleLumaClamped(prevL0, p, maxC);
    float cB = sampleLumaClamped(currL0, p, maxC);
    float2 f0 = sampleFlowClamped(inFlowF, p, maxC);
    float2 b0 = sampleFlowClamped(inFlowB, p, maxC);

    float2 accF = float2(0.0);
    float wSumF = 0.0;
    float2 accB = float2(0.0);
    float wSumB = 0.0;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int2 q = p + int2(dx, dy);
            float spatial = (dx == 0 && dy == 0) ? 1.5 : ((dx == 0 || dy == 0) ? 1.0 : 0.7);

            float dLA = abs(sampleLumaClamped(prevL0, q, maxC) - cA);
            float2 fq = sampleFlowClamped(inFlowF, q, maxC);
            float dF = length(fq - f0);
            float wF = spatial * exp(-(dLA * 18.0 + dF * 0.18));
            accF += fq * wF;
            wSumF += wF;

            float dLB = abs(sampleLumaClamped(currL0, q, maxC) - cB);
            float2 bq = sampleFlowClamped(inFlowB, q, maxC);
            float dB = length(bq - b0);
            float wB = spatial * exp(-(dLB * 18.0 + dB * 0.18));
            accB += bq * wB;
            wSumB += wB;
        }
    }

    outFlowF.write(float4(accF / max(wSumF, 1e-5), 0.0, 0.0), gid);
    outFlowB.write(float4(accB / max(wSumB, 1e-5), 0.0, 0.0), gid);
}

// Kernel 7：多帧时序静态 HUD 概率图（跨 3–5 帧锁定血条/准星/小地图/字幕，防止 HUD 撕裂重影）
kernel void xbx_fg_hud_mask(
    texture2d<float, access::read> prevL0 [[texture(0)]],
    texture2d<float, access::read> currL0 [[texture(1)]],
    texture2d<float, access::read> flowF [[texture(2)]],
    texture2d<float, access::read> flowB [[texture(3)]],
    texture2d<float, access::read> prevHud [[texture(4)]],
    texture2d<float, access::write> outHud [[texture(5)]],
    device const FgSceneCutStats *stats [[buffer(0)]],
    constant FgUniform &u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.workSize.x || gid.y >= u.workSize.y) return;
    int2 maxC = int2(int(u.workSize.x) - 1, int(u.workSize.y) - 1);
    int2 p = int2(gid);

    uint count = max(atomic_load_explicit((device atomic_uint *)&stats->pixelCount, memory_order_relaxed), 1u);
    float meanSad = float(atomic_load_explicit((device atomic_uint *)&stats->sadAccum, memory_order_relaxed)) / (float(count) * 1024.0);
    float highRatio = float(atomic_load_explicit((device atomic_uint *)&stats->highDiffCount, memory_order_relaxed)) / float(count);
    bool sceneCut = (meanSad > u.sceneCutThreshold) || (highRatio > 0.42);

    float a = sampleLumaClamped(prevL0, p, maxC);
    float b = sampleLumaClamped(currL0, p, maxC);
    float diff = abs(a - b);

    // 局部结构梯度（文字/图标/血条往往兼具极低帧间差与清晰局部边缘）
    float gx = abs(sampleLumaClamped(currL0, p + int2(1, 0), maxC) - sampleLumaClamped(currL0, p - int2(1, 0), maxC));
    float gy = abs(sampleLumaClamped(currL0, p + int2(0, 1), maxC) - sampleLumaClamped(currL0, p - int2(0, 1), maxC));
    float grad = gx + gy;

    float motionMag = 0.5 * (length(sampleFlowClamped(flowF, p, maxC)) + length(sampleFlowClamped(flowB, p, maxC)));
    float staticScore = (1.0 - smoothstep(0.008, 0.032, diff))
        * smoothstep(0.035, 0.14, grad)
        * (1.0 - smoothstep(0.35, 1.5, motionMag));

    // 若周围背景在运动而该处完全静止，进一步提升静态 HUD 置信度
    float bgFlow = 0.25 * (
        length(sampleFlowClamped(flowF, p + int2(6, 0), maxC)) +
        length(sampleFlowClamped(flowF, p - int2(6, 0), maxC)) +
        length(sampleFlowClamped(flowF, p + int2(0, 6), maxC)) +
        length(sampleFlowClamped(flowF, p - int2(0, 6), maxC))
    );
    float instantHud = saturate(staticScore * (0.65 + 0.55 * smoothstep(0.8, 3.0, bgFlow)));

    float prevProb = sceneCut ? 0.0 : prevHud.read(gid).r;
    float nextProb = mix(prevProb * u.hudDecay, instantHud, 0.34);
    outHud.write(float4(saturate(nextProb), 0.0, 0.0, 1.0), gid);
}

inline float3 sampleNv12RgbFg(
    texture2d<float, access::sample> yTex,
    texture2d<float, access::sample> uvTex,
    sampler s,
    float2 uv,
    constant FgUniform &u
) {
    float y = yTex.sample(s, uv).r;
    float2 cbcr = uvTex.sample(s, uv).rg;
    float3 yuv = float3(y, cbcr.x, cbcr.y) - u.yuvOffset.xyz;
    return saturate(float3(
        dot(u.yuvRow0.xyz, yuv),
        dot(u.yuvRow1.xyz, yuv),
        dot(u.yuvRow2.xyz, yuv)
    ));
}

// Kernel 8：全分辨率原生 NV12 双向 Warp + 前向散度遮挡推理 + HUD 锁定（输出未做调色/锐化的 RGBA16F）
kernel void xbx_fg_warp_compose(
    texture2d<float, access::sample> prevY [[texture(0)]],
    texture2d<float, access::sample> prevUV [[texture(1)]],
    texture2d<float, access::sample> currY [[texture(2)]],
    texture2d<float, access::sample> currUV [[texture(3)]],
    texture2d<float, access::sample> flowF [[texture(4)]],
    texture2d<float, access::sample> flowB [[texture(5)]],
    texture2d<float, access::sample> hudProb [[texture(6)]],
    texture2d<float, access::write> outRgba [[texture(7)]],
    device const FgSceneCutStats *stats [[buffer(0)]],
    constant FgUniform &u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.srcSize.x || gid.y >= u.srcSize.y) return;
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid) + 0.5) / float2(u.srcSize);
    float2 invWork = 1.0 / float2(u.workSize);

    uint count = max(atomic_load_explicit((device atomic_uint *)&stats->pixelCount, memory_order_relaxed), 1u);
    float meanSad = float(atomic_load_explicit((device atomic_uint *)&stats->sadAccum, memory_order_relaxed)) / (float(count) * 1024.0);
    float highRatio = float(atomic_load_explicit((device atomic_uint *)&stats->highDiffCount, memory_order_relaxed)) / float(count);
    bool sceneCut = (meanSad > u.sceneCutThreshold) || (highRatio > 0.42);

    // 切镜时零鬼影直接输出清晰原帧
    if (sceneCut) {
        float3 safeRgb = sampleNv12RgbFg(currY, currUV, s, uv, u);
        outRgba.write(float4(safeRgb, 1.0), gid);
        return;
    }

    float t = clamp(u.phase, 0.05, 0.95);
    float2 f = flowF.sample(s, uv).rg * invWork;
    float2 b = flowB.sample(s, uv).rg * invWork;

    // 双向流场对称融合 + 前后向一致性校验
    float2 uvA = clamp(uv - f * t, float2(0.0), float2(1.0));
    float2 uvB = clamp(uv - b * (1.0 - t), float2(0.0), float2(1.0));

    float2 fbAtB = flowB.sample(s, clamp(uv + f, float2(0.0), float2(1.0))).rg * invWork;
    float2 bfAtA = flowF.sample(s, clamp(uv + b, float2(0.0), float2(1.0))).rg * invWork;
    float fbErr = length((f + fbAtB) * float2(u.workSize));
    float bfErr = length((b + bfAtA) * float2(u.workSize));

    // 前向流场散度近似（判断前景遮挡 / 背景露出方向，压制快速移动前景双影）
    float2 fR = flowF.sample(s, uv + float2(invWork.x, 0.0)).rg;
    float2 fL = flowF.sample(s, uv - float2(invWork.x, 0.0)).rg;
    float2 fD = flowF.sample(s, uv + float2(0.0, invWork.y)).rg;
    float2 fU = flowF.sample(s, uv - float2(0.0, invWork.y)).rg;
    float divF = (fR.x - fL.x) + (fD.y - fU.y);

    float3 rgbA = sampleNv12RgbFg(prevY, prevUV, s, uvA, u);
    float3 rgbB = sampleNv12RgbFg(currY, currUV, s, uvB, u);

    float photoDiff = length(rgbA - rgbB);
    float wA = (1.0 - t) * exp(-fbErr * 0.45 - max(0.0, -divF) * 0.12);
    float wB = t * exp(-bfErr * 0.45 - max(0.0, divF) * 0.12);
    // 当双向差异过大且某侧更可信时，偏置到低误差侧以消除半透明鬼影
    if (photoDiff > 0.22) {
        if (fbErr + 0.5 < bfErr) wB *= 0.25;
        else if (bfErr + 0.5 < fbErr) wA *= 0.25;
    }
    float3 warped = (rgbA * wA + rgbB * wB) / max(wA + wB, 1e-5);

    // 静态 HUD 保护：高概率静态文字/准星/血条直接锁定当前锚定原帧
    float hud = hudProb.sample(s, uv).r;
    if (hud > 0.25) {
        float3 anchorRgb = sampleNv12RgbFg(currY, currUV, s, uv, u);
        float hudBlend = smoothstep(0.30, 0.72, hud);
        warped = mix(warped, anchorRgb, hudBlend);
    }

    outRgba.write(float4(saturate(warped), 1.0), gid);
}

// Phase 4 对称呈现入口 A（无 SR）：对生成帧 RGBA16F 施加与 `xbx_fs` 完全一致的锐化/去色带/调色/抖动
fragment float4 xbx_rgba_present_fs(
    VertexOut in [[stage_in]],
    texture2d<float> rgbaTex [[texture(0)]],
    constant FragmentUniform &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = rgbaTex.sample(s, in.uv).rgb;
    float3 rgb = center;

    if (kSharpenMode == 1u) {
        float2 dx = float2(u.texelSize.x, 0.0);
        float2 dy = float2(0.0, u.texelSize.y);
        float3 left = rgbaTex.sample(s, in.uv - dx).rgb;
        float3 right = rgbaTex.sample(s, in.uv + dx).rgb;
        float3 up = rgbaTex.sample(s, in.uv - dy).rgb;
        float3 down = rgbaTex.sample(s, in.uv + dy).rgb;
        float3 ul = rgbaTex.sample(s, in.uv - dx - dy).rgb;
        float3 ur = rgbaTex.sample(s, in.uv + dx - dy).rgb;
        float3 dl = rgbaTex.sample(s, in.uv - dx + dy).rgb;
        float3 dr = rgbaTex.sample(s, in.uv + dx + dy).rgb;
        rgb = applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, u.sharpenStrength);
    } else if (kSharpenMode == 2u) {
        float2 dx = float2(u.texelSize.x, 0.0);
        float2 dy = float2(0.0, u.texelSize.y);
        float3 left = rgbaTex.sample(s, in.uv - dx).rgb;
        float3 right = rgbaTex.sample(s, in.uv + dx).rgb;
        float3 up = rgbaTex.sample(s, in.uv - dy).rgb;
        float3 down = rgbaTex.sample(s, in.uv + dy).rgb;
        rgb = applyCas(center, up, down, left, right, u.sharpenStrength);
    }

    if (kUseDebanding) {
        float2 radius = 2.0 * u.texelSize;
        float3 left = rgbaTex.sample(s, in.uv - float2(radius.x, 0.0)).rgb;
        float3 right = rgbaTex.sample(s, in.uv + float2(radius.x, 0.0)).rgb;
        float3 top = rgbaTex.sample(s, in.uv - float2(0.0, radius.y)).rgb;
        float3 bottom = rgbaTex.sample(s, in.uv + float2(0.0, radius.y)).rgb;
        float3 lo = min(center, min(min(left, right), min(top, bottom)));
        float3 hi = max(center, max(max(left, right), max(top, bottom)));
        float3 range = hi - lo;
        float localContrast = max(range.r, max(range.g, range.b));
        float3 turns = abs(left - center) + abs(right - center) - abs(right - left)
            + abs(top - center) + abs(bottom - center) - abs(top - bottom);
        float textureTurn = max(turns.r, max(turns.g, turns.b));
        float textureProtection = smoothstep(0.5 / 255.0, 1.5 / 255.0, textureTurn);
        float weight = 0.35 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, localContrast))
            * (1.0 - textureProtection);
        rgb = saturate(rgb + ((left + right + top + bottom) * 0.25 - center) * weight);
    }

    if (kUseColor) {
        rgb = saturate(float3(
            dot(u.colorRow0.xyz, rgb) + u.colorOffset.x,
            dot(u.colorRow1.xyz, rgb) + u.colorOffset.y,
            dot(u.colorRow2.xyz, rgb) + u.colorOffset.z
        ));
    }

    if (kUseDither) {
        rgb = applyFixedDither(rgb, in.pos.xy);
    }

    return float4(rgb, 1.0);
}

// Phase 4 对称预处理入口 B（开 SR）：生成帧 RGBA16F -> 去色带 + 仿射调色 -> 喂给 MetalFX/FSR1
fragment float4 xbx_sr_prep_rgba_fs(
    VertexOut in [[stage_in]],
    texture2d<float> rgbaTex [[texture(0)]],
    constant FragmentUniform &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = rgbaTex.sample(s, in.uv).rgb;
    float3 rgb = center;

    if (kUseDebanding) {
        float2 radius = 2.0 * u.texelSize;
        float3 left = rgbaTex.sample(s, in.uv - float2(radius.x, 0.0)).rgb;
        float3 right = rgbaTex.sample(s, in.uv + float2(radius.x, 0.0)).rgb;
        float3 top = rgbaTex.sample(s, in.uv - float2(0.0, radius.y)).rgb;
        float3 bottom = rgbaTex.sample(s, in.uv + float2(0.0, radius.y)).rgb;
        float3 lo = min(center, min(min(left, right), min(top, bottom)));
        float3 hi = max(center, max(max(left, right), max(top, bottom)));
        float3 range = hi - lo;
        float localContrast = max(range.r, max(range.g, range.b));
        float3 turns = abs(left - center) + abs(right - center) - abs(right - left)
            + abs(top - center) + abs(bottom - center) - abs(top - bottom);
        float textureTurn = max(turns.r, max(turns.g, turns.b));
        float textureProtection = smoothstep(0.5 / 255.0, 1.5 / 255.0, textureTurn);
        float weight = 0.35 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, localContrast))
            * (1.0 - textureProtection);
        rgb = saturate(rgb + ((left + right + top + bottom) * 0.25 - center) * weight);
    }

    if (kUseColor) {
        rgb = saturate(float3(
            dot(u.colorRow0.xyz, rgb) + u.colorOffset.x,
            dot(u.colorRow1.xyz, rgb) + u.colorOffset.y,
            dot(u.colorRow2.xyz, rgb) + u.colorOffset.z
        ));
    }

    return float4(rgb, 1.0);
}
