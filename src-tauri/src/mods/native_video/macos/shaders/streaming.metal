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
