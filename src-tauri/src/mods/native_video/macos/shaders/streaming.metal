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
    float3 sharpened = center + shaped * (saturate(u.sharpenStrength) * kUsmGainScale * gate);

    float3 range = maxN - minN;
    float3 lo = minN - range * kCasRingPad - 1e-4;
    float3 hi = maxN + range * kCasRingPad + 1e-4;
    float3 limited = clamp(sharpened, lo, hi);
    return saturate(mix(sharpened, limited, kCasRingBlend));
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
