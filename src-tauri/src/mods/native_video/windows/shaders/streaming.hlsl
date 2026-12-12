// 与 macOS `streaming.metal` 和 PC WebGL2 数学公式逐项等价的单 Pass NV12 HLSL 着色器。
// 通过编译期宏 `USE_COLOR` / `USE_DEBANDING` / `USE_DITHER` / `SHARPEN_MODE` (0/1=USM/2=CAS) 专用化裁剪分支。

#ifndef USE_COLOR
#define USE_COLOR 0
#endif
#ifndef USE_DEBANDING
#define USE_DEBANDING 0
#endif
#ifndef USE_DITHER
#define USE_DITHER 0
#endif
#ifndef SHARPEN_MODE
#define SHARPEN_MODE 0
#endif

cbuffer ScaleUniform : register(b0) {
    float2 uScale;
    float2 _padScale;
};

cbuffer FragmentUniform : register(b0) {
    float4 uYuvRow0;
    float4 uYuvRow1;
    float4 uYuvRow2;
    float4 uYuvOffset;
    float4 uColorRow0;
    float4 uColorRow1;
    float4 uColorRow2;
    float4 uColorOffset;
    float2 uTexelSize;
    float uSharpenStrength;
    float _padFrag;
};

Texture2D<float> yTex : register(t0);
Texture2D<float2> uvTex : register(t1);
SamplerState linearSampler : register(s0);

struct VertexOut {
    float4 pos : SV_POSITION;
    float2 uv : TEXCOORD0;
};

static const float3 kSharpenLuma = float3(0.299, 0.587, 0.114);
static const float kCasEdgeWeight = 5.2;
static const float kCasGainMax = 2.0;
static const float kCasNoiseFloor = 1.5 / 255.0;
static const float kCasDetailNoiseFloor = 1.0 / 255.0;
static const float kCasGateRamp = 2.0;
static const float kCasRingPad = 0.38;
static const float kCasRingBlend = 0.92;
static const float kCasChromaBlend = 0.85;
static const float kUsmGainScale = 4.0 / 3.0;
static const float kUsmNoiseFloor = 1.0 / 255.0;
static const float kUsmDetailNoiseFloor = 0.65 / 255.0;
static const float kDetailGradFloor = 0.5 / 255.0;
static const float kDetailGradFull = 2.0 / 255.0;

VertexOut xbx_vs(uint vid : SV_VertexID) {
    // D3D11 默认剔除背面：按屏幕顺时针排列，并同步 UV，避免整幅被剔除或翻转。
    static const float2 positions[4] = {
        float2(-1.0,  1.0),
        float2( 1.0,  1.0),
        float2(-1.0, -1.0),
        float2( 1.0, -1.0)
    };
    static const float2 uvs[4] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 1.0)
    };
    VertexOut o;
    o.pos = float4(positions[vid] * uScale, 0.0, 1.0);
    o.uv = uvs[vid];
    return o;
}

float3 sampleNv12Rgb(float2 uv) {
    float y = yTex.Sample(linearSampler, uv);
    float2 cbcr = uvTex.Sample(linearSampler, uv);
    float3 yuv = float3(y, cbcr.x, cbcr.y) - uYuvOffset.xyz;
    float3 rgb = float3(
        dot(uYuvRow0.xyz, yuv),
        dot(uYuvRow1.xyz, yuv),
        dot(uYuvRow2.xyz, yuv)
    );
    return saturate(rgb);
}

float resolveSharpenGate(
    float residualLuma,
    float directionalContrast,
    float localLumaRange,
    float noiseFloor,
    float detailNoiseFloor
) {
    float structure = smoothstep(kDetailGradFloor, kDetailGradFull, directionalContrast)
        * saturate(directionalContrast / max(localLumaRange, noiseFloor));
    float floorVal = lerp(noiseFloor, detailNoiseFloor, structure);
    return smoothstep(floorVal, floorVal * kCasGateRamp, abs(residualLuma));
}

float3 applyCas(float3 center, float3 up, float3 down, float3 left, float3 right, float strength) {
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
    float3 shaped = lerp(residual, float3(residualLuma, residualLuma, residualLuma), kCasChromaBlend);
    float scale = gain * gate * saturate(strength);
    float3 sharpened = center + shaped * scale;

    float3 range = max4 - min4;
    float3 lo = min4 - range * kCasRingPad - 1e-4;
    float3 hi = max4 + range * kCasRingPad + 1e-4;
    float3 limited = clamp(sharpened, lo, hi);
    return saturate(lerp(sharpened, limited, kCasRingBlend));
}

float3 applyUsmKernel(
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
    float3 shaped = lerp(residual, float3(residualLuma, residualLuma, residualLuma), kCasChromaBlend);
    float3 sharpened = center + shaped * (saturate(strength) * kUsmGainScale * gate);

    float3 range = maxN - minN;
    float3 lo = minN - range * kCasRingPad - 1e-4;
    float3 hi = maxN + range * kCasRingPad + 1e-4;
    float3 limited = clamp(sharpened, lo, hi);
    return saturate(lerp(sharpened, limited, kCasRingBlend));
}

float3 applyUsm(float2 uv, float3 center) {
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = sampleNv12Rgb(uv - dx);
    float3 right = sampleNv12Rgb(uv + dx);
    float3 up = sampleNv12Rgb(uv - dy);
    float3 down = sampleNv12Rgb(uv + dy);
    float3 ul = sampleNv12Rgb(uv - dx - dy);
    float3 ur = sampleNv12Rgb(uv + dx - dy);
    float3 dl = sampleNv12Rgb(uv - dx + dy);
    float3 dr = sampleNv12Rgb(uv + dx + dy);
    return applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, uSharpenStrength);
}

float3 applySmoothBanding(float2 uv, float3 center, float3 processed) {
    float2 radius = 2.0 * uTexelSize;
    float3 left = sampleNv12Rgb(uv - float2(radius.x, 0.0));
    float3 right = sampleNv12Rgb(uv + float2(radius.x, 0.0));
    float3 top = sampleNv12Rgb(uv - float2(0.0, radius.y));
    float3 bottom = sampleNv12Rgb(uv + float2(0.0, radius.y));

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
    float3 correction = ((left + right + top + bottom) * 0.25 - center) * weight;
    return saturate(processed + correction);
}

float3 applyFixedDither(float3 rgb, float2 fragPos) {
    uint2 pixel = uint2(fragPos);
    uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
    noise ^= noise >> 16;
    noise *= 0x7feb352du;
    noise ^= noise >> 15;
    return saturate(rgb + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0);
}

float4 xbx_ps(VertexOut input) : SV_TARGET {
    float3 center = sampleNv12Rgb(input.uv);
    float3 rgb = center;

#if SHARPEN_MODE == 1
    rgb = applyUsm(input.uv, center);
#elif SHARPEN_MODE == 2
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = sampleNv12Rgb(input.uv - dx);
    float3 right = sampleNv12Rgb(input.uv + dx);
    float3 up = sampleNv12Rgb(input.uv - dy);
    float3 down = sampleNv12Rgb(input.uv + dy);
    rgb = applyCas(center, up, down, left, right, uSharpenStrength);
#endif

#if USE_DEBANDING
    rgb = applySmoothBanding(input.uv, center, rgb);
#endif

#if USE_COLOR
    rgb = saturate(float3(
        dot(uColorRow0.xyz, rgb) + uColorOffset.x,
        dot(uColorRow1.xyz, rgb) + uColorOffset.y,
        dot(uColorRow2.xyz, rgb) + uColorOffset.z
    ));
#endif

#if USE_DITHER
    rgb = applyFixedDither(rgb, input.pos.xy);
#endif

    return float4(rgb, 1.0);
}


// Phase 3 Pass 1：离屏预处理（NV12 -> 去色带 -> 仿射调色 -> RGBA16F），不提前锐化/抖动。
float4 xbx_sr_prep_ps(VertexOut input) : SV_TARGET {
    float3 center = sampleNv12Rgb(input.uv);
    float3 rgb = center;

#if USE_DEBANDING
    rgb = applySmoothBanding(input.uv, center, rgb);
#endif

#if USE_COLOR
    rgb = saturate(float3(
        dot(uColorRow0.xyz, rgb) + uColorOffset.x,
        dot(uColorRow1.xyz, rgb) + uColorOffset.y,
        dot(uColorRow2.xyz, rgb) + uColorOffset.z
    ));
#endif

    return float4(rgb, 1.0);
}

// Phase 3 Pass 2：FSR1 EASU 12-tap 边缘自适应空间超分（Compute Shader 5.0）。
cbuffer Fsr1Uniform : register(b1) {
    float2 uSrSrcSize;
    float2 uSrOutSize;
    float2 uSrInvSrcSize;
    float2 uSrInvOutSize;
};

Texture2D<float4> srInTex : register(t2);
RWTexture2D<float4> srOutTex : register(u0);

void fsrEasuSet(
    inout float2 dir,
    inout float len,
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

void fsrEasuTap(
    inout float3 aC,
    inout float aW,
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

float3 loadClampedSrRgb(int2 coord, int2 maxCoord) {
    int2 c = clamp(coord, int2(0, 0), maxCoord);
    return srInTex.Load(int3(c, 0)).rgb;
}

[numthreads(16, 16, 1)]
void xbx_fsr1_easu(uint3 gid : SV_DispatchThreadID) {
    uint outW = (uint)uSrOutSize.x;
    uint outH = (uint)uSrOutSize.y;
    if (gid.x >= outW || gid.y >= outH) return;

    int2 maxSrc = int2((int)uSrSrcSize.x - 1, (int)uSrSrcSize.y - 1);
    float2 pp = (float2(gid.xy) + 0.5) * (uSrSrcSize * uSrInvOutSize) - 0.5;
    float2 fp = floor(pp);
    pp -= fp;
    int2 base = int2(fp);

    float3 b = loadClampedSrRgb(base + int2( 0, -1), maxSrc);
    float3 c = loadClampedSrRgb(base + int2( 1, -1), maxSrc);
    float3 e = loadClampedSrRgb(base + int2(-1,  0), maxSrc);
    float3 f = loadClampedSrRgb(base + int2( 0,  0), maxSrc);
    float3 g = loadClampedSrRgb(base + int2( 1,  0), maxSrc);
    float3 h = loadClampedSrRgb(base + int2( 2,  0), maxSrc);
    float3 i = loadClampedSrRgb(base + int2(-1,  1), maxSrc);
    float3 j = loadClampedSrRgb(base + int2( 0,  1), maxSrc);
    float3 k = loadClampedSrRgb(base + int2( 1,  1), maxSrc);
    float3 l = loadClampedSrRgb(base + int2( 2,  1), maxSrc);
    float3 n = loadClampedSrRgb(base + int2( 0,  2), maxSrc);
    float3 o = loadClampedSrRgb(base + int2( 1,  2), maxSrc);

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

    float2 dir = float2(0.0, 0.0);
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

    float3 aC = float3(0.0, 0.0, 0.0);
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
    srOutTex[gid.xy] = float4(saturate(pix), 1.0);
}

// Phase 3 Pass 3：短呈现（超分结果 -> 放大后 USM/CAS 锐化 -> 输出端单次固定抖动 -> SwapChain）。
float4 xbx_sr_present_ps(VertexOut input) : SV_TARGET {
    float3 center = srInTex.Sample(linearSampler, input.uv).rgb;
    float3 rgb = center;

#if SHARPEN_MODE == 1
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = srInTex.Sample(linearSampler, input.uv - dx).rgb;
    float3 right = srInTex.Sample(linearSampler, input.uv + dx).rgb;
    float3 up = srInTex.Sample(linearSampler, input.uv - dy).rgb;
    float3 down = srInTex.Sample(linearSampler, input.uv + dy).rgb;
    float3 ul = srInTex.Sample(linearSampler, input.uv - dx - dy).rgb;
    float3 ur = srInTex.Sample(linearSampler, input.uv + dx - dy).rgb;
    float3 dl = srInTex.Sample(linearSampler, input.uv - dx + dy).rgb;
    float3 dr = srInTex.Sample(linearSampler, input.uv + dx + dy).rgb;
    rgb = applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, uSharpenStrength);
#elif SHARPEN_MODE == 2
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = srInTex.Sample(linearSampler, input.uv - dx).rgb;
    float3 right = srInTex.Sample(linearSampler, input.uv + dx).rgb;
    float3 up = srInTex.Sample(linearSampler, input.uv - dy).rgb;
    float3 down = srInTex.Sample(linearSampler, input.uv + dy).rgb;
    rgb = applyCas(center, up, down, left, right, uSharpenStrength);
#endif

#if USE_DITHER
    rgb = applyFixedDither(rgb, input.pos.xy);
#endif

    return float4(saturate(rgb), 1.0);
}

// =============================================================================
// Phase 4: 桌面增强双向光流帧生成（Tier 1 D3D11 Compute Shaders）与 RGBA16F 对称呈现
// =============================================================================

cbuffer FgUniform : register(b2) {
    float4 uFgYuvRow0;
    float4 uFgYuvRow1;
    float4 uFgYuvRow2;
    float4 uFgYuvOffset;
    uint2 uFgSrcSize;
    uint2 uFgWorkSize;
    uint2 uFgLevelSize;
    uint2 uFgPrevLevelSize;
    float uFgPhase;
    float uFgFlowScale;
    float uFgHudDecay;
    float uFgSceneCutThreshold;
};

Texture2DArray<float> fgCurrY : register(t3);
Texture2DArray<float2> fgCurrUV : register(t4);
Texture2D<float> fgLumaPrev : register(t5);
Texture2D<float> fgLumaCurr : register(t6);
Texture2D<float2> fgFlowPrevF : register(t7);
Texture2D<float2> fgFlowPrevB : register(t8);
Texture2D<float> fgHudPrev : register(t9);
StructuredBuffer<uint> fgSceneStatsIn : register(t10);

RWTexture2D<float> fgOutR : register(u1);
RWTexture2D<float2> fgOutFlowF : register(u2);
RWTexture2D<float2> fgOutFlowB : register(u3);
RWStructuredBuffer<uint> fgSceneStatsOut : register(u4);

float fgLoadLuma(Texture2D<float> tex, int2 coord, int2 maxCoord) {
    int2 c = clamp(coord, int2(0, 0), maxCoord);
    return tex.Load(int3(c, 0));
}

float2 fgLoadFlow(Texture2D<float2> tex, int2 coord, int2 maxCoord) {
    int2 c = clamp(coord, int2(0, 0), maxCoord);
    return tex.Load(int3(c, 0));
}

uint fgComputeCensus8(Texture2D<float> tex, int2 p, int2 maxCoord) {
    float c = fgLoadLuma(tex, p, maxCoord);
    const float eps = 0.004;
    uint bits = 0u;
    bits |= (fgLoadLuma(tex, p + int2(-1, -1), maxCoord) > c + eps) ? (1u << 0) : 0u;
    bits |= (fgLoadLuma(tex, p + int2( 0, -1), maxCoord) > c + eps) ? (1u << 1) : 0u;
    bits |= (fgLoadLuma(tex, p + int2( 1, -1), maxCoord) > c + eps) ? (1u << 2) : 0u;
    bits |= (fgLoadLuma(tex, p + int2(-1,  0), maxCoord) > c + eps) ? (1u << 3) : 0u;
    bits |= (fgLoadLuma(tex, p + int2( 1,  0), maxCoord) > c + eps) ? (1u << 4) : 0u;
    bits |= (fgLoadLuma(tex, p + int2(-1,  1), maxCoord) > c + eps) ? (1u << 5) : 0u;
    bits |= (fgLoadLuma(tex, p + int2( 0,  1), maxCoord) > c + eps) ? (1u << 6) : 0u;
    bits |= (fgLoadLuma(tex, p + int2( 1,  1), maxCoord) > c + eps) ? (1u << 7) : 0u;
    return bits;
}

// Kernel 1：从原始解码 NV12 Y 平面直接构造 L0 亮度金字塔
[numthreads(16, 16, 1)]
void xbx_fg_pyramid_l0(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgWorkSize.x || gid.y >= uFgWorkSize.y) return;
    float2 workF = float2(uFgWorkSize);
    float2 uv = (float2(gid.xy) + 0.5) / workF;
    float2 duv = 0.25 / workF;
    float l0 = yTex.SampleLevel(linearSampler, float3(uv + float2(-duv.x, -duv.y), 0.0), 0.0);
    float l1 = yTex.SampleLevel(linearSampler, float3(uv + float2( duv.x, -duv.y), 0.0), 0.0);
    float l2 = yTex.SampleLevel(linearSampler, float3(uv + float2(-duv.x,  duv.y), 0.0), 0.0);
    float l3 = yTex.SampleLevel(linearSampler, float3(uv + float2( duv.x,  duv.y), 0.0), 0.0);
    fgOutR[gid.xy] = 0.25 * (l0 + l1 + l2 + l3);
}

// Kernel 2：2x2 盒滤波下采样构造 L1 / L2 / L3
[numthreads(16, 16, 1)]
void xbx_fg_pyramid_down(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgLevelSize.x || gid.y >= uFgLevelSize.y) return;
    int2 maxSrc = int2((int)uFgPrevLevelSize.x - 1, (int)uFgPrevLevelSize.y - 1);
    int2 base = int2(gid.xy) * 2;
    float s0 = fgLoadLuma(fgLumaPrev, base + int2(0, 0), maxSrc);
    float s1 = fgLoadLuma(fgLumaPrev, base + int2(1, 0), maxSrc);
    float s2 = fgLoadLuma(fgLumaPrev, base + int2(0, 1), maxSrc);
    float s3 = fgLoadLuma(fgLumaPrev, base + int2(1, 1), maxSrc);
    fgOutR[gid.xy] = 0.25 * (s0 + s1 + s2 + s3);
}

// Kernel 3：L3 场景切换并行归约（零 CPU 阻塞）
groupshared uint gSharedSad[256];
groupshared uint gSharedHigh[256];
groupshared uint gSharedCount[256];

[numthreads(16, 16, 1)]
void xbx_fg_scene_cut_reduce(uint3 gid : SV_DispatchThreadID, uint tid : SV_GroupIndex) {
    uint sad = 0u;
    uint high = 0u;
    uint valid = 0u;
    if (gid.x < uFgLevelSize.x && gid.y < uFgLevelSize.y) {
        float a = fgLumaPrev.Load(int3(gid.xy, 0));
        float b = fgLumaCurr.Load(int3(gid.xy, 0));
        float diff = abs(a - b);
        sad = (uint)clamp(diff * 1024.0, 0.0, 1024.0);
        high = (diff > 0.18) ? 1u : 0u;
        valid = 1u;
    }
    gSharedSad[tid] = sad;
    gSharedHigh[tid] = high;
    gSharedCount[tid] = valid;
    GroupMemoryBarrierWithGroupSync();

    [unroll]
    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            gSharedSad[tid] += gSharedSad[tid + stride];
            gSharedHigh[tid] += gSharedHigh[tid + stride];
            gSharedCount[tid] += gSharedCount[tid + stride];
        }
        GroupMemoryBarrierWithGroupSync();
    }

    if (tid == 0u && gSharedCount[0] > 0u) {
        InterlockedAdd(fgSceneStatsOut[0], gSharedSad[0]);
        InterlockedAdd(fgSceneStatsOut[1], gSharedHigh[0]);
        InterlockedAdd(fgSceneStatsOut[2], gSharedCount[0]);
    }
}

// Kernel 4：L3 Census + 梯度复合特征粗搜索（同时产出前向与后向粗流场）
[numthreads(16, 16, 1)]
void xbx_fg_coarse_census(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgLevelSize.x || gid.y >= uFgLevelSize.y) return;
    int2 maxC = int2((int)uFgLevelSize.x - 1, (int)uFgLevelSize.y - 1);
    int2 p = int2(gid.xy);

    uint censusA = fgComputeCensus8(fgLumaPrev, p, maxC);
    uint censusB = fgComputeCensus8(fgLumaCurr, p, maxC);
    float lumaA = fgLoadLuma(fgLumaPrev, p, maxC);
    float lumaB = fgLoadLuma(fgLumaCurr, p, maxC);
    float gxA = fgLoadLuma(fgLumaPrev, p + int2(1, 0), maxC) - fgLoadLuma(fgLumaPrev, p - int2(1, 0), maxC);
    float gyA = fgLoadLuma(fgLumaPrev, p + int2(0, 1), maxC) - fgLoadLuma(fgLumaPrev, p - int2(0, 1), maxC);
    float gxB = fgLoadLuma(fgLumaCurr, p + int2(1, 0), maxC) - fgLoadLuma(fgLumaCurr, p - int2(1, 0), maxC);
    float gyB = fgLoadLuma(fgLumaCurr, p + int2(0, 1), maxC) - fgLoadLuma(fgLumaCurr, p - int2(0, 1), maxC);

    float bestCostF = 1e9;
    float2 bestF = float2(0.0, 0.0);
    float bestCostB = 1e9;
    float2 bestB = float2(0.0, 0.0);

    for (int dy = -5; dy <= 5; ++dy) {
        for (int dx = -5; dx <= 5; ++dx) {
            int2 q = p + int2(dx, dy);
            float reg = 0.0025 * (float)(dx * dx + dy * dy);

            uint cBq = fgComputeCensus8(fgLumaCurr, q, maxC);
            float hamF = (float)countbits(censusA ^ cBq) * (1.0 / 8.0);
            float lBq = fgLoadLuma(fgLumaCurr, q, maxC);
            float gxBq = fgLoadLuma(fgLumaCurr, q + int2(1, 0), maxC) - fgLoadLuma(fgLumaCurr, q - int2(1, 0), maxC);
            float gyBq = fgLoadLuma(fgLumaCurr, q + int2(0, 1), maxC) - fgLoadLuma(fgLumaCurr, q - int2(0, 1), maxC);
            float costF = hamF * 0.55 + abs(lumaA - lBq) * 0.85 + (abs(gxA - gxBq) + abs(gyA - gyBq)) * 0.35 + reg;
            if (costF < bestCostF) {
                bestCostF = costF;
                bestF = float2((float)dx, (float)dy);
            }

            uint cAq = fgComputeCensus8(fgLumaPrev, q, maxC);
            float hamB = (float)countbits(censusB ^ cAq) * (1.0 / 8.0);
            float lAq = fgLoadLuma(fgLumaPrev, q, maxC);
            float gxAq = fgLoadLuma(fgLumaPrev, q + int2(1, 0), maxC) - fgLoadLuma(fgLumaPrev, q - int2(1, 0), maxC);
            float gyAq = fgLoadLuma(fgLumaPrev, q + int2(0, 1), maxC) - fgLoadLuma(fgLumaPrev, q - int2(0, 1), maxC);
            float costB = hamB * 0.55 + abs(lumaB - lAq) * 0.85 + (abs(gxB - gxAq) + abs(gyB - gyAq)) * 0.35 + reg;
            if (costB < bestCostB) {
                bestCostB = costB;
                bestB = float2((float)dx, (float)dy);
            }
        }
    }

    fgOutFlowF[gid.xy] = bestF;
    fgOutFlowB[gid.xy] = bestB;
}

// Kernel 5：多级双向 Lucas-Kanade 精化
float2 fgRefineLkDirection(
    Texture2D<float> refTex,
    Texture2D<float> tgtTex,
    float2 uv,
    float2 invSize,
    float2 initFlow
) {
    float2 flow = initFlow;
    [unroll]
    for (int iter = 0; iter < 2; ++iter) {
        float sxx = 1e-4;
        float syy = 1e-4;
        float sxy = 0.0;
        float sxt = 0.0;
        float syt = 0.0;
        for (int oy = -1; oy <= 1; ++oy) {
            for (int ox = -1; ox <= 1; ++ox) {
                float w = (ox == 0 && oy == 0) ? 2.0 : 1.0;
                float2 off = float2((float)ox, (float)oy) * invSize;
                float2 pUv = uv + off;
                float2 qUv = pUv + flow * invSize;
                float i0 = refTex.SampleLevel(linearSampler, pUv, 0.0);
                float i1 = tgtTex.SampleLevel(linearSampler, qUv, 0.0);
                float ix = 0.5 * (
                    tgtTex.SampleLevel(linearSampler, qUv + float2(invSize.x, 0.0), 0.0)
                    - tgtTex.SampleLevel(linearSampler, qUv - float2(invSize.x, 0.0), 0.0)
                );
                float iy = 0.5 * (
                    tgtTex.SampleLevel(linearSampler, qUv + float2(0.0, invSize.y), 0.0)
                    - tgtTex.SampleLevel(linearSampler, qUv - float2(0.0, invSize.y), 0.0)
                );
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
            flow += clamp(delta, float2(-2.0, -2.0), float2(2.0, 2.0));
        }
    }
    return clamp(flow, float2(-64.0, -64.0), float2(64.0, 64.0));
}

[numthreads(16, 16, 1)]
void xbx_fg_refine_lk(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgLevelSize.x || gid.y >= uFgLevelSize.y) return;
    float2 invSize = 1.0 / float2(uFgLevelSize);
    float2 uv = (float2(gid.xy) + 0.5) * invSize;

    float2 initF = fgFlowPrevF.SampleLevel(linearSampler, uv, 0.0) * uFgFlowScale;
    float2 initB = fgFlowPrevB.SampleLevel(linearSampler, uv, 0.0) * uFgFlowScale;

    fgOutFlowF[gid.xy] = fgRefineLkDirection(fgLumaPrev, fgLumaCurr, uv, invSize, initF);
    fgOutFlowB[gid.xy] = fgRefineLkDirection(fgLumaCurr, fgLumaPrev, uv, invSize, initB);
}

// Kernel 6：Edge-Aware 双边流场精化
[numthreads(16, 16, 1)]
void xbx_fg_bilateral_smooth(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgLevelSize.x || gid.y >= uFgLevelSize.y) return;
    int2 maxC = int2((int)uFgLevelSize.x - 1, (int)uFgLevelSize.y - 1);
    int2 p = int2(gid.xy);

    float cA = fgLoadLuma(fgLumaPrev, p, maxC);
    float cB = fgLoadLuma(fgLumaCurr, p, maxC);
    float2 f0 = fgLoadFlow(fgFlowPrevF, p, maxC);
    float2 b0 = fgLoadFlow(fgFlowPrevB, p, maxC);

    float2 accF = float2(0.0, 0.0);
    float wSumF = 0.0;
    float2 accB = float2(0.0, 0.0);
    float wSumB = 0.0;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int2 q = p + int2(dx, dy);
            float spatial = (dx == 0 && dy == 0) ? 1.5 : ((dx == 0 || dy == 0) ? 1.0 : 0.7);

            float dLA = abs(fgLoadLuma(fgLumaPrev, q, maxC) - cA);
            float2 fq = fgLoadFlow(fgFlowPrevF, q, maxC);
            float dF = length(fq - f0);
            float wF = spatial * exp(-(dLA * 18.0 + dF * 0.18));
            accF += fq * wF;
            wSumF += wF;

            float dLB = abs(fgLoadLuma(fgLumaCurr, q, maxC) - cB);
            float2 bq = fgLoadFlow(fgFlowPrevB, q, maxC);
            float dB = length(bq - b0);
            float wB = spatial * exp(-(dLB * 18.0 + dB * 0.18));
            accB += bq * wB;
            wSumB += wB;
        }
    }

    fgOutFlowF[gid.xy] = accF / max(wSumF, 1e-5);
    fgOutFlowB[gid.xy] = accB / max(wSumB, 1e-5);
}

// Kernel 7：多帧时序静态 HUD 概率图更新
[numthreads(16, 16, 1)]
void xbx_fg_hud_mask(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgWorkSize.x || gid.y >= uFgWorkSize.y) return;
    int2 maxC = int2((int)uFgWorkSize.x - 1, (int)uFgWorkSize.y - 1);
    int2 p = int2(gid.xy);

    uint count = max(fgSceneStatsIn[2], 1u);
    float meanSad = (float)fgSceneStatsIn[0] / ((float)count * 1024.0);
    float highRatio = (float)fgSceneStatsIn[1] / (float)count;
    bool sceneCut = (meanSad > uFgSceneCutThreshold) || (highRatio > 0.42);

    float a = fgLoadLuma(fgLumaPrev, p, maxC);
    float b = fgLoadLuma(fgLumaCurr, p, maxC);
    float diff = abs(a - b);

    float gx = abs(fgLoadLuma(fgLumaCurr, p + int2(1, 0), maxC) - fgLoadLuma(fgLumaCurr, p - int2(1, 0), maxC));
    float gy = abs(fgLoadLuma(fgLumaCurr, p + int2(0, 1), maxC) - fgLoadLuma(fgLumaCurr, p - int2(0, 1), maxC));
    float grad = gx + gy;

    float motionMag = 0.5 * (length(fgLoadFlow(fgFlowPrevF, p, maxC)) + length(fgLoadFlow(fgFlowPrevB, p, maxC)));
    float staticScore = (1.0 - smoothstep(0.008, 0.032, diff))
        * smoothstep(0.035, 0.14, grad)
        * (1.0 - smoothstep(0.35, 1.5, motionMag));

    float bgFlow = 0.25 * (
        length(fgLoadFlow(fgFlowPrevF, p + int2(6, 0), maxC)) +
        length(fgLoadFlow(fgFlowPrevF, p - int2(6, 0), maxC)) +
        length(fgLoadFlow(fgFlowPrevF, p + int2(0, 6), maxC)) +
        length(fgLoadFlow(fgFlowPrevF, p - int2(0, 6), maxC))
    );
    float instantHud = saturate(staticScore * (0.65 + 0.55 * smoothstep(0.8, 3.0, bgFlow)));

    float prevProb = sceneCut ? 0.0 : fgHudPrev.Load(int3(gid.xy, 0));
    float nextProb = lerp(prevProb * uFgHudDecay, instantHud, 0.34);
    fgOutR[gid.xy] = saturate(nextProb);
}

float3 fgSampleNv12Rgb(Texture2DArray<float> yPlane, Texture2DArray<float2> uvPlane, float2 uv) {
    float y = yPlane.SampleLevel(linearSampler, float3(uv, 0.0), 0.0);
    float2 cbcr = uvPlane.SampleLevel(linearSampler, float3(uv, 0.0), 0.0);
    float3 yuv = float3(y, cbcr.x, cbcr.y) - uFgYuvOffset.xyz;
    return saturate(float3(
        dot(uFgYuvRow0.xyz, yuv),
        dot(uFgYuvRow1.xyz, yuv),
        dot(uFgYuvRow2.xyz, yuv)
    ));
}

// Kernel 8：全分辨率原生 NV12 双向 Warp + 遮挡推理 + HUD 锁定 -> 未调色 RGBA16F (`srOutTex`)
[numthreads(16, 16, 1)]
void xbx_fg_warp_compose(uint3 gid : SV_DispatchThreadID) {
    if (gid.x >= uFgSrcSize.x || gid.y >= uFgSrcSize.y) return;
    float2 uv = (float2(gid.xy) + 0.5) / float2(uFgSrcSize);
    float2 invWork = 1.0 / float2(uFgWorkSize);

    uint count = max(fgSceneStatsIn[2], 1u);
    float meanSad = (float)fgSceneStatsIn[0] / ((float)count * 1024.0);
    float highRatio = (float)fgSceneStatsIn[1] / (float)count;
    bool sceneCut = (meanSad > uFgSceneCutThreshold) || (highRatio > 0.42);

    if (sceneCut) {
        float3 safeRgb = fgSampleNv12Rgb(fgCurrY, fgCurrUV, uv);
        srOutTex[gid.xy] = float4(safeRgb, 1.0);
        return;
    }

    float t = clamp(uFgPhase, 0.05, 0.95);
    float2 f = fgFlowPrevF.SampleLevel(linearSampler, uv, 0.0) * invWork;
    float2 b = fgFlowPrevB.SampleLevel(linearSampler, uv, 0.0) * invWork;

    float2 uvA = clamp(uv - f * t, float2(0.0, 0.0), float2(1.0, 1.0));
    float2 uvB = clamp(uv - b * (1.0 - t), float2(0.0, 0.0), float2(1.0, 1.0));

    float2 fbAtB = fgFlowPrevB.SampleLevel(linearSampler, clamp(uv + f, float2(0.0, 0.0), float2(1.0, 1.0)), 0.0) * invWork;
    float2 bfAtA = fgFlowPrevF.SampleLevel(linearSampler, clamp(uv + b, float2(0.0, 0.0), float2(1.0, 1.0)), 0.0) * invWork;
    float fbErr = length((f + fbAtB) * float2(uFgWorkSize));
    float bfErr = length((b + bfAtA) * float2(uFgWorkSize));

    float2 fR = fgFlowPrevF.SampleLevel(linearSampler, uv + float2(invWork.x, 0.0), 0.0);
    float2 fL = fgFlowPrevF.SampleLevel(linearSampler, uv - float2(invWork.x, 0.0), 0.0);
    float2 fD = fgFlowPrevF.SampleLevel(linearSampler, uv + float2(0.0, invWork.y), 0.0);
    float2 fU = fgFlowPrevF.SampleLevel(linearSampler, uv - float2(0.0, invWork.y), 0.0);
    float divF = (fR.x - fL.x) + (fD.y - fU.y);

    float3 rgbA = fgSampleNv12Rgb(yTex, uvTex, uvA);
    float3 rgbB = fgSampleNv12Rgb(fgCurrY, fgCurrUV, uvB);

    float photoDiff = length(rgbA - rgbB);
    float wA = (1.0 - t) * exp(-fbErr * 0.45 - max(0.0, -divF) * 0.12);
    float wB = t * exp(-bfErr * 0.45 - max(0.0, divF) * 0.12);
    if (photoDiff > 0.22) {
        if (fbErr + 0.5 < bfErr) wB *= 0.25;
        else if (bfErr + 0.5 < fbErr) wA *= 0.25;
    }
    float3 warped = (rgbA * wA + rgbB * wB) / max(wA + wB, 1e-5);

    float hud = fgHudPrev.SampleLevel(linearSampler, uv, 0.0);
    if (hud > 0.25) {
        float3 anchorRgb = fgSampleNv12Rgb(fgCurrY, fgCurrUV, uv);
        float hudBlend = smoothstep(0.30, 0.72, hud);
        warped = lerp(warped, anchorRgb, hudBlend);
    }

    srOutTex[gid.xy] = float4(saturate(warped), 1.0);
}

// Phase 4 对称呈现入口 A（无 SR）：对生成帧 RGBA16F (`srInTex`) 施加与 `xbx_ps` 完全一致的锐化/去色带/调色/抖动
float3 applySmoothBandingRgba(float2 uv, float3 center, float3 processed) {
    float2 radius = 2.0 * uTexelSize;
    float3 left = srInTex.Sample(linearSampler, uv - float2(radius.x, 0.0)).rgb;
    float3 right = srInTex.Sample(linearSampler, uv + float2(radius.x, 0.0)).rgb;
    float3 top = srInTex.Sample(linearSampler, uv - float2(0.0, radius.y)).rgb;
    float3 bottom = srInTex.Sample(linearSampler, uv + float2(0.0, radius.y)).rgb;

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
    float3 correction = ((left + right + top + bottom) * 0.25 - center) * weight;
    return saturate(processed + correction);
}

float4 xbx_rgba_present_ps(VertexOut input) : SV_TARGET {
    float3 center = srInTex.Sample(linearSampler, input.uv).rgb;
    float3 rgb = center;

#if SHARPEN_MODE == 1
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = srInTex.Sample(linearSampler, input.uv - dx).rgb;
    float3 right = srInTex.Sample(linearSampler, input.uv + dx).rgb;
    float3 up = srInTex.Sample(linearSampler, input.uv - dy).rgb;
    float3 down = srInTex.Sample(linearSampler, input.uv + dy).rgb;
    float3 ul = srInTex.Sample(linearSampler, input.uv - dx - dy).rgb;
    float3 ur = srInTex.Sample(linearSampler, input.uv + dx - dy).rgb;
    float3 dl = srInTex.Sample(linearSampler, input.uv - dx + dy).rgb;
    float3 dr = srInTex.Sample(linearSampler, input.uv + dx + dy).rgb;
    rgb = applyUsmKernel(center, left, right, up, down, ul, ur, dl, dr, uSharpenStrength);
#elif SHARPEN_MODE == 2
    float2 dx = float2(uTexelSize.x, 0.0);
    float2 dy = float2(0.0, uTexelSize.y);
    float3 left = srInTex.Sample(linearSampler, input.uv - dx).rgb;
    float3 right = srInTex.Sample(linearSampler, input.uv + dx).rgb;
    float3 up = srInTex.Sample(linearSampler, input.uv - dy).rgb;
    float3 down = srInTex.Sample(linearSampler, input.uv + dy).rgb;
    rgb = applyCas(center, up, down, left, right, uSharpenStrength);
#endif

#if USE_DEBANDING
    rgb = applySmoothBandingRgba(input.uv, center, rgb);
#endif

#if USE_COLOR
    rgb = saturate(float3(
        dot(uColorRow0.xyz, rgb) + uColorOffset.x,
        dot(uColorRow1.xyz, rgb) + uColorOffset.y,
        dot(uColorRow2.xyz, rgb) + uColorOffset.z
    ));
#endif

#if USE_DITHER
    rgb = applyFixedDither(rgb, input.pos.xy);
#endif

    return float4(rgb, 1.0);
}

// Phase 4 对称呈现入口 B（联动 SR）：生成帧 RGBA16F (`srInTex`) -> 去色带/仿射调色 -> SR 输入纹理
float4 xbx_sr_prep_rgba_ps(VertexOut input) : SV_TARGET {
    float3 center = srInTex.Sample(linearSampler, input.uv).rgb;
    float3 rgb = center;

#if USE_DEBANDING
    rgb = applySmoothBandingRgba(input.uv, center, rgb);
#endif

#if USE_COLOR
    rgb = saturate(float3(
        dot(uColorRow0.xyz, rgb) + uColorOffset.x,
        dot(uColorRow1.xyz, rgb) + uColorOffset.y,
        dot(uColorRow2.xyz, rgb) + uColorOffset.z
    ));
#endif

    return float4(rgb, 1.0);
}
