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
