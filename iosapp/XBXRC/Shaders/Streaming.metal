#include <metal_stdlib>
using namespace metal;

// MARK: - 纯 Metal 轻量光流帧生成管线

struct OpticalFlowParams {
    float2 coarseToFineScale;
    int radius;
    int hasCoarse;
};

struct OpticalFlowSceneCutState {
    float meanAbsDiff;
    float changedRatio;
    uint isSceneCut;
    uint padding;
};

struct OpticalFlowWarpUniforms {
    float3x3 colorMatrix;
    float4 colorOffsetAndPhase;
    float2 flowToUvScale;
    uint isBgra;
    uint padding;
};
// 直接从 NV12 Plane 0 (Y) 做 2x2 硬件双线性抗混叠降采样，生成金字塔 L0，跳过全尺寸 BGRA 转换。
kernel void streamingPyramidFromNV12(
    texture2d<float, access::sample> sourceY [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        sourceY.sample(s, base + float2(-d.x, -d.y)).r +
        sourceY.sample(s, base + float2( d.x, -d.y)).r +
        sourceY.sample(s, base + float2(-d.x,  d.y)).r +
        sourceY.sample(s, base + float2( d.x,  d.y)).r);
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 兼容 BGRA 源帧直接生成金字塔 L0。
kernel void streamingPyramidFromBGRA(
    texture2d<float, access::sample> sourceBGRA [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    constexpr float3 kLuma = float3(0.2126, 0.7152, 0.0722);
    float y = 0.25 * (
        dot(sourceBGRA.sample(s, base + float2(-d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2(-d.x,  d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x,  d.y)).rgb, kLuma));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 金字塔逐级 4-tap 抗混叠降采样（L0->L1->L2->L3）。
kernel void streamingPyramidDownsample(
    texture2d<half, access::sample> source [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        float(source.sample(s, base + float2(-d.x, -d.y)).r) +
        float(source.sample(s, base + float2( d.x, -d.y)).r) +
        float(source.sample(s, base + float2(-d.x,  d.y)).r) +
        float(source.sample(s, base + float2( d.x,  d.y)).r));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 在最粗层 L3 上单线程组归约检测场景切换（切镜/黑屏/菜单瞬切），零 CPU 往返。
kernel void streamingSceneCutReduce(
    texture2d<half, access::read> prevL3 [[texture(0)]],
    texture2d<half, access::read> currL3 [[texture(1)]],
    device OpticalFlowSceneCutState* state [[buffer(0)]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tsize [[threads_per_threadgroup]]) {
    threadgroup float diffAccum[64];
    threadgroup float changeAccum[64];
    uint width = currL3.get_width();
    uint height = currL3.get_height();
    uint tid = lid.y * tsize.x + lid.x;
    float sumDiff = 0.0;
    float sumChanged = 0.0;
    for (uint y = lid.y; y < height; y += tsize.y) {
        for (uint x = lid.x; x < width; x += tsize.x) {
            float d = abs(float(currL3.read(uint2(x, y)).r) - float(prevL3.read(uint2(x, y)).r));
            sumDiff += d;
            sumChanged += (d > 0.14) ? 1.0 : 0.0;
        }
    }
    diffAccum[tid] = sumDiff;
    changeAccum[tid] = sumChanged;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32; stride > 0; stride >>= 1) {
        if (tid < stride) {
            diffAccum[tid] += diffAccum[tid + stride];
            changeAccum[tid] += changeAccum[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) {
        float total = max(1.0, float(width * height));
        float meanDiff = diffAccum[0] / total;
        float changed = changeAccum[0] / total;
        state->meanAbsDiff = meanDiff;
        state->changedRatio = changed;
        state->isSceneCut = (meanDiff > 0.24 && changed > 0.55) ? 1u : 0u;
        state->padding = 0u;
    }
}

inline float opticalFlowPatchCost(
    thread const float patch[9],
    texture2d<half, access::sample> target,
    sampler s,
    float2 center,
    float2 invSize) {
    float c = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            float b = float(target.sample(s, (center + float2(px, py)) * invSize).r);
            float d = patch[k++] - b;
            c += d * d;
        }
    }
    return c;
}

// 粗层（L3/L2/L1）使用 threadgroup 缓存参考块，执行局部搜索并附带亚像素抛物线拟合。
// 计算从 source 指向 target 的位移 flow：target(p + flow) ≈ source(p)。
kernel void streamingOpticalFlowCoarse(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 四周 1 像素光环 = 10x10 共享亮度块，避免内层 3x3 patch 重复读取全局纹理。
    threadgroup half tile[10][10];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(1, 1);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 100; idx += 64) {
        int ty = int(idx / 10);
        int tx = int(idx % 10);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 seed = float2(0.0);
    if (params.hasCoarse != 0) {
        float2 uv = (float2(gid) + 0.5) * invSize;
        seed = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;
    }

    int lx = int(lid.x) + 1;
    int ly = int(lid.y) + 1;
    // 预取本像素 3x3 patch 到寄存器
    float patch[9];
    patch[0] = float(tile[ly - 1][lx - 1]);
    patch[1] = float(tile[ly - 1][lx]);
    patch[2] = float(tile[ly - 1][lx + 1]);
    patch[3] = float(tile[ly][lx - 1]);
    patch[4] = float(tile[ly][lx]);
    patch[5] = float(tile[ly][lx + 1]);
    patch[6] = float(tile[ly + 1][lx - 1]);
    patch[7] = float(tile[ly + 1][lx]);
    patch[8] = float(tile[ly + 1][lx + 1]);

    float2 basePos = float2(gid) + seed + 0.5;
    float bestCost = 1e9;
    int bestDx = 0;
    int bestDy = 0;
    int radius = params.radius;
    for (int dy = -radius; dy <= radius; ++dy) {
        for (int dx = -radius; dx <= radius; ++dx) {
            float2 cand = basePos + float2(dx, dy);
            float cost = 0.0;
            int k = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float b = float(target.sample(s, (cand + float2(px, py)) * invSize).r);
                    float d = patch[k++] - b;
                    cost += d * d;
                }
            }
            float2 totalFlow = seed + float2(dx, dy);
            // 低纹理区偏向小位移，减少静态/平滑背景误漂移。
            cost += dot(totalFlow, totalFlow) * 1e-5;
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = dx;
                bestDy = dy;
            }
        }
    }

    // 3x3 中心做单步亚像素抛物线拟合（仅额外采样左右上下 4 个半像素残差）
    float2 bestPos = basePos + float2(bestDx, bestDy);
    float c0 = opticalFlowPatchCost(patch, target, s, bestPos, invSize);
    float cxL = opticalFlowPatchCost(patch, target, s, bestPos + float2(-0.5, 0.0), invSize);
    float cxR = opticalFlowPatchCost(patch, target, s, bestPos + float2( 0.5, 0.0), invSize);
    float cyU = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0, -0.5), invSize);
    float cyD = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0,  0.5), invSize);
    float subX = 0.0;
    float subY = 0.0;
    float denomX = cxL + cxR - 2.0 * c0;
    if (denomX > 1e-5) subX = clamp(0.25 * (cxL - cxR) / denomX, -0.5, 0.5);
    float denomY = cyU + cyD - 2.0 * c0;
    if (denomY > 1e-5) subY = clamp(0.25 * (cyU - cyD) / denomY, -0.5, 0.5);

    float2 flow = seed + float2(float(bestDx) + subX, float(bestDy) + subY);
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 细层（L0）采用 2 次迭代式亚像素 Lucas-Kanade 精化，比暴力块匹配快 4~8 倍。
kernel void streamingOpticalFlowRefineLK(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 2 像素光环 = 12x12（支持 3x3 窗口内每个像素算中心差分梯度）。
    threadgroup half tile[12][12];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(2, 2);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 144; idx += 64) {
        int ty = int(idx / 12);
        int tx = int(idx % 12);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 uv = (float2(gid) + 0.5) * invSize;
    float2 flow = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;

    int lx = int(lid.x) + 2;
    int ly = int(lid.y) + 2;
    // 预计算 source 3x3 邻域的像素值与结构张量 (Ix, Iy)
    float srcVal[9];
    float ixVal[9];
    float iyVal[9];
    float sxx = 1e-4;
    float syy = 1e-4;
    float sxy = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            int cx = lx + px;
            int cy = ly + py;
            float c = float(tile[cy][cx]);
            float gx = 0.5 * (float(tile[cy][cx + 1]) - float(tile[cy][cx - 1]));
            float gy = 0.5 * (float(tile[cy + 1][cx]) - float(tile[cy - 1][cx]));
            srcVal[k] = c;
            ixVal[k] = gx;
            iyVal[k] = gy;
            sxx += gx * gx;
            syy += gy * gy;
            sxy += gx * gy;
            k++;
        }
    }
    float det = sxx * syy - sxy * sxy;
    if (det > 1e-6) {
        float invDet = 1.0 / det;
        // 2 次逆向合成高斯-牛顿迭代，每次更新限幅防止奇异发散。
        for (int iter = 0; iter < 2; ++iter) {
            float bx = 0.0;
            float by = 0.0;
            float2 center = float2(gid) + flow + 0.5;
            int idx = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float t = float(target.sample(s, (center + float2(px, py)) * invSize).r);
                    float it = srcVal[idx] - t;
                    bx += ixVal[idx] * it;
                    by += iyVal[idx] * it;
                    idx++;
                }
            }
            float2 delta = float2(
                (syy * bx - sxy * by) * invDet,
                (sxx * by - sxy * bx) * invDet);
            float mag = length(delta);
            if (mag > 1.5) delta *= (1.5 / mag);
            flow += delta;
            if (mag < 0.05) break;
        }
    }
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 3x3 边缘保持空间平滑（向量中值近似），抑制流场噪点与边缘孤立异常向量。
kernel void streamingOpticalFlowSmooth(
    texture2d<half, access::read> flowIn [[texture(0)]],
    texture2d<half, access::read> luma [[texture(1)]],
    texture2d<half, access::write> flowOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]) {
    int w = int(flowIn.get_width());
    int h = int(flowIn.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float centerLuma = float(luma.read(gid).r);
    float2 centerFlow = float2(flowIn.read(gid).xy);
    float2 sumFlow = centerFlow * 1.5;
    float sumWeight = 1.5;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            if (dx == 0 && dy == 0) continue;
            uint2 p = uint2(clamp(int2(gid) + int2(dx, dy), int2(0), int2(w - 1, h - 1)));
            float dl = abs(float(luma.read(p).r) - centerLuma);
            float2 nf = float2(flowIn.read(p).xy);
            float df = length(nf - centerFlow);
            // 亮度和运动向量双边权重，既抹平内部噪点又保护物体边界不粘连。
            float weight = exp(-dl * 14.0 - df * 0.45);
            sumFlow += nf * weight;
            sumWeight += weight;
        }
    }
    flowOut.write(half4(half2(sumFlow / sumWeight), 0, 0), gid);
}

// 辅助函数：按 NV12 或 BGRA 统一采样 RGB 与亮度。
inline float4 sampleSourceFrame(
    float2 uv,
    texture2d<float, access::sample> primary,
    texture2d<float, access::sample> chroma,
    constant OpticalFlowWarpUniforms& u,
    sampler s) {
    if (u.isBgra != 0) {
        float3 rgb = primary.sample(s, uv).rgb;
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        return float4(rgb, luma);
    }
    float y = primary.sample(s, uv).r;
    float2 cbcr = chroma.sample(s, uv).rg;
    float3 yuv = float3(y, cbcr.x, cbcr.y) + u.colorOffsetAndPhase.xyz;
    float3 rgb = saturate(u.colorMatrix * yuv);
    return float4(rgb, y);
}

// 单 Pass 双向 NV12/BGRA 直接 Warp + 前后向一致性遮挡加权 + 静态 HUD 保护。
// flowFwd: curr -> prev；flowBwd: prev -> curr。
kernel void streamingOpticalFlowWarp(
    texture2d<float, access::sample> prevPrimary [[texture(0)]],
    texture2d<float, access::sample> prevChroma [[texture(1)]],
    texture2d<float, access::sample> currPrimary [[texture(2)]],
    texture2d<float, access::sample> currChroma [[texture(3)]],
    texture2d<half, access::sample> flowFwd [[texture(4)]],
    texture2d<half, access::sample> flowBwd [[texture(5)]],
    texture2d<half, access::write> output [[texture(6)]],
    constant OpticalFlowWarpUniforms& u [[buffer(0)]],
    device const OpticalFlowSceneCutState* sceneCut [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(outW, outH);

    if (sceneCut->isSceneCut != 0) {
        float4 fallback = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        output.write(half4(half3(fallback.rgb), 1.0h), gid);
        return;
    }

    // 1. 中点一步回查，将定义在 prev/curr 上的双向流对齐到中间帧时刻 t = phase (0.5)。
    float2 f0 = float2(flowFwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 b0 = float2(flowBwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 v0 = 0.5 * (b0 - f0);
    float t = u.colorOffsetAndPhase.w;
    float2 bMid = float2(flowBwd.sample(s, clamp(uv - t * v0, 0.0, 1.0)).xy) * u.flowToUvScale;
    float2 fMid = float2(flowFwd.sample(s, clamp(uv + (1.0 - t) * v0, 0.0, 1.0)).xy) * u.flowToUvScale;

    // 2. 分别沿对称流、前向假设和后向假设评估遮挡与一致性。
    float2 vSym = 0.5 * (bMid - fMid);
    float2 uvPrevSym = clamp(uv - t * vSym, 0.0, 1.0);
    float2 uvCurrSym = clamp(uv + (1.0 - t) * vSym, 0.0, 1.0);

    float4 prevSample = sampleSourceFrame(uvPrevSym, prevPrimary, prevChroma, u, s);
    float4 currSample = sampleSourceFrame(uvCurrSym, currPrimary, currChroma, u, s);

    // 前后向流一致性误差（以 L0 像素为单位）
    float2 fbDiffPx = (fMid + bMid) / max(u.flowToUvScale, float2(1e-6));
    float fbErr = length(fbDiffPx);
    float photoErr = abs(prevSample.a - currSample.a);

    // 3. 静态 HUD/字幕保护：若流场提出较大位移但原位两帧几乎一致而 warp 后光度误差反增，回退静止采样。
    float motionPx = length(vSym / max(u.flowToUvScale, float2(1e-6)));
    float3 blended = mix(prevSample.rgb, currSample.rgb, t);
    if (motionPx > 0.75 && (photoErr > 0.08 || fbErr > 1.6)) {
        float4 prevStatic = sampleSourceFrame(uv, prevPrimary, prevChroma, u, s);
        float4 currStatic = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        float staticErr = abs(prevStatic.a - currStatic.a);
        if (staticErr + 0.03 < photoErr) {
            float keepStatic = smoothstep(0.03, 0.14, photoErr - staticErr);
            blended = mix(blended, mix(prevStatic.rgb, currStatic.rgb, t), keepStatic);
        } else if (fbErr > 1.6) {
            // 强遮挡边缘：根据单侧流场的光度残差偏向可见性更好的一侧，减少双影。
            float4 prevB = sampleSourceFrame(clamp(uv - t * bMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currB = sampleSourceFrame(clamp(uv + (1.0 - t) * bMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float4 prevF = sampleSourceFrame(clamp(uv + t * fMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currF = sampleSourceFrame(clamp(uv - (1.0 - t) * fMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float errB = abs(prevB.a - currB.a);
            float errF = abs(prevF.a - currF.a);
            float3 occColor = (errB <= errF) ? prevB.rgb : currF.rgb;
            float occWeight = smoothstep(1.6, 4.0, fbErr) * 0.75;
            blended = mix(blended, occColor, occWeight);
        }
    }

    output.write(half4(half3(blended), 1.0h), gid);
}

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
