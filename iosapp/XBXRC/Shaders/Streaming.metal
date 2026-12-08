#include <metal_stdlib>
using namespace metal;

struct VertexUniforms {
    float2 scale;
    float2 padding;
    float3x3 texCoordTransform;
};

struct FragmentUniforms {
    float3x3 colorMatrix;
    float3 colorOffset;
    uint pictureFlags;
    float4 effects;
};

constant uint kSmoothBanding = 1u << 0;
constant uint kDitherOutput = 1u << 1;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex VertexOut streamingVertex(
    uint vertexID [[vertex_id]],
    constant VertexUniforms& uniforms [[buffer(0)]]
) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2(1.0, -1.0),
        float2(-1.0, 1.0),
        float2(1.0, 1.0)
    };
    constexpr float2 texCoords[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID] * uniforms.scale, 0.0, 1.0);
    float3 transformed = uniforms.texCoordTransform * float3(texCoords[vertexID], 1.0);
    out.texCoord = transformed.xy;
    return out;
}

float3 adjustedColor(float3 rgb, constant FragmentUniforms& uniforms) {
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    rgb = mix(float3(luma), rgb, uniforms.effects.x);
    rgb = (rgb - 0.5) * uniforms.effects.y + 0.5;
    return saturate(rgb * uniforms.effects.z);
}

float3 smoothBanding(texture2d<float> texture, float2 uv, float3 center, float3 sharpened) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 radius = 2.0 / float2(texture.get_width(), texture.get_height());
    float3 left = texture.sample(s, uv - float2(radius.x, 0)).rgb;
    float3 right = texture.sample(s, uv + float2(radius.x, 0)).rgb;
    float3 top = texture.sample(s, uv - float2(0, radius.y)).rgb;
    float3 bottom = texture.sample(s, uv + float2(0, radius.y)).rgb;
    float3 lo = min(center, min(min(left, right), min(top, bottom)));
    float3 hi = max(center, max(max(left, right), max(top, bottom)));
    float3 range = hi - lo;
    float contrast = max(range.r, max(range.g, range.b));
    // 低对比区域取平滑值并衰减锐化，保持边缘和纹理。
    float weight = 0.8 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, contrast));
    return mix(sharpened, (left + right + top + bottom) * 0.25, weight);
}

float4 outputColor(float3 rgb, float2 position, constant FragmentUniforms& uniforms) {
    rgb = adjustedColor(rgb, uniforms);
    if ((uniforms.pictureFlags & kDitherOutput) != 0) {
        // 固定在输出像素上的半级量化抖动，避免暗部逐帧闪烁。
        uint2 pixel = uint2(position);
        uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
        noise ^= noise >> 16;
        noise *= 0x7feb352du;
        noise ^= noise >> 15;
        rgb = saturate(rgb + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0);
    }
    return float4(rgb, 1.0);
}

float processedLuma(texture2d<float> texture, float2 uv, constant FragmentUniforms& uniforms) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float center = texture.sample(s, uv).r;
    float y = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(texture.get_width(), texture.get_height());
        float4 neighbors = float4(texture.sample(s, uv + float2(step.x, 0)).r,
            texture.sample(s, uv - float2(step.x, 0)).r,
            texture.sample(s, uv + float2(0, step.y)).r,
            texture.sample(s, uv - float2(0, step.y)).r);
        float lo = min(center, min(min(neighbors.x, neighbors.y), min(neighbors.z, neighbors.w)));
        float hi = max(center, max(max(neighbors.x, neighbors.y), max(neighbors.z, neighbors.w)));
        y = clamp(center + (center - dot(neighbors, float4(0.25))) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        y = smoothBanding(texture, uv, float3(center, 0.0, 0.0), float3(y, 0.0, 0.0)).r;
    }
    return y;
}

fragment float4 streamingNV12Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> chromaTexture [[texture(1)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float2 uv = chromaTexture.sample(textureSampler, in.texCoord).rg;
    float3 yuv = float3(y, uv.x, uv.y) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingI420Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> uTexture [[texture(1)]],
    texture2d<float> vTexture [[texture(2)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float u = uTexture.sample(textureSampler, in.texCoord).r;
    float v = vTexture.sample(textureSampler, in.texCoord).r;
    float3 yuv = float3(y, u, v) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingBGRAFragment(
    VertexOut in [[stage_in]],
    texture2d<float> videoTexture [[texture(0)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float3 center = videoTexture.sample(textureSampler, in.texCoord).rgb;
    float3 rgb = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(videoTexture.get_width(), videoTexture.get_height());
        float3 a = videoTexture.sample(textureSampler, in.texCoord + float2(step.x, 0)).rgb;
        float3 b = videoTexture.sample(textureSampler, in.texCoord - float2(step.x, 0)).rgb;
        float3 c = videoTexture.sample(textureSampler, in.texCoord + float2(0, step.y)).rgb;
        float3 d = videoTexture.sample(textureSampler, in.texCoord - float2(0, step.y)).rgb;
        float3 lo = min(rgb, min(min(a, b), min(c, d)));
        float3 hi = max(rgb, max(max(a, b), max(c, d)));
        rgb = clamp(rgb + (rgb - (a + b + c + d) * 0.25) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        rgb = smoothBanding(videoTexture, in.texCoord, center, rgb);
    }
    return outputColor(rgb, in.position.xy, uniforms);
}
