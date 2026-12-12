#import "internal.h"
#include <math.h>
#include <stdlib.h>

static const uint32_t kWarmTagLive = 1u << 24;
static const uint32_t kWarmTagSrPrep = 2u << 24;
static const uint32_t kWarmTagSrPresent = 3u << 24;
static const uint32_t kWarmTagFsr1 = 4u << 24;
static const uint32_t kWarmTagFgCompute = 5u << 24;
static const uint32_t kWarmTagRgbaPresent = 6u << 24;
static const uint32_t kWarmTagSrPrepRgba = 7u << 24;

static BOOL xbx_rtp_is_before(uint32_t a, uint32_t b) {
    uint32_t diff = b - a;
    return diff > 0u && diff < 0x80000000u;
}

static BOOL xbx_resolve_fg_work_size(
    uint32_t srcW,
    uint32_t srcH,
    uint32_t requestedHeight,
    uint32_t *outW,
    uint32_t *outH
) {
    if (srcW < 64u || srcH < 64u) return NO;
    uint32_t targetH = requestedHeight > 0u ? requestedHeight : 540u;
    if (targetH < 180u) return NO;
    uint32_t clampedH = (targetH > srcH ? srcH : targetH) & ~1u;
    if (clampedH < 180u) clampedH = srcH & ~1u;
    double aspect = (double)srcW / (double)srcH;
    uint32_t clampedW = (uint32_t)llround((double)clampedH * aspect);
    if (clampedW > srcW) clampedW = srcW;
    if (clampedW < 64u) clampedW = 64u;
    clampedW &= ~1u;
    if (outW) *outW = clampedW;
    if (outH) *outH = clampedH;
    return YES;
}
XbxScaleUniform xbx_scale_uniform_for(size_t srcW, size_t srcH, size_t dstW, size_t dstH, uint32_t fitMode) {
    if (fitMode == 2u || srcW < 1 || srcH < 1 || dstW < 1 || dstH < 1) {
        return (XbxScaleUniform){ { 1.0f, 1.0f } };
    }
    double srcAspect = (double)srcW / (double)srcH;
    double dstAspect = (double)dstW / (double)dstH;
    if (fitMode == 1u) {
        // Cover / Zoom
        if (dstAspect > srcAspect) {
            return (XbxScaleUniform){ { 1.0f, (float)(dstAspect / srcAspect) } };
        }
        return (XbxScaleUniform){ { (float)(srcAspect / dstAspect), 1.0f } };
    }
    // Contain
    if (dstAspect > srcAspect) {
        return (XbxScaleUniform){ { (float)(srcAspect / dstAspect), 1.0f } };
    }
    return (XbxScaleUniform){ { 1.0f, (float)(dstAspect / srcAspect) } };
}

void xbx_fill_yuv_uniform(CVPixelBufferRef pixel, XbxFragmentUniform *u) {
    OSType fmt = CVPixelBufferGetPixelFormatType(pixel);
    BOOL fullRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
    CFTypeRef matrix = CVBufferCopyAttachment(pixel, kCVImageBufferYCbCrMatrixKey, NULL);
    BOOL bt601 = (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4));
    if (matrix) CFRelease(matrix);

    const float yOff = fullRange ? 0.0f : (16.0f / 255.0f);
    const float uvOff = 128.0f / 255.0f;
    u->yuvOffset[0] = yOff;
    u->yuvOffset[1] = uvOff;
    u->yuvOffset[2] = uvOff;
    u->yuvOffset[3] = 0.0f;

    if (bt601) {
        if (fullRange) {
            float r0[4] = { 1.0f, 0.0f, 1.4020000f, 0.0f };
            float r1[4] = { 1.0f, -0.3441363f, -0.7141363f, 0.0f };
            float r2[4] = { 1.0f, 1.7720000f, 0.0f, 0.0f };
            memcpy(u->yuvRow0, r0, sizeof(r0));
            memcpy(u->yuvRow1, r1, sizeof(r1));
            memcpy(u->yuvRow2, r2, sizeof(r2));
            return;
        }
        float r0[4] = { 1.1643836f, 0.0f, 1.5960268f, 0.0f };
        float r1[4] = { 1.1643836f, -0.3917623f, -0.8129676f, 0.0f };
        float r2[4] = { 1.1643836f, 2.0172321f, 0.0f, 0.0f };
        memcpy(u->yuvRow0, r0, sizeof(r0));
        memcpy(u->yuvRow1, r1, sizeof(r1));
        memcpy(u->yuvRow2, r2, sizeof(r2));
        return;
    }

    if (fullRange) {
        float r0[4] = { 1.0f, 0.0f, 1.5748000f, 0.0f };
        float r1[4] = { 1.0f, -0.1873243f, -0.4681243f, 0.0f };
        float r2[4] = { 1.0f, 1.8556000f, 0.0f, 0.0f };
        memcpy(u->yuvRow0, r0, sizeof(r0));
        memcpy(u->yuvRow1, r1, sizeof(r1));
        memcpy(u->yuvRow2, r2, sizeof(r2));
        return;
    }

    float r0[4] = { 1.1643836f, 0.0f, 1.7927411f, 0.0f };
    float r1[4] = { 1.1643836f, -0.2132486f, -0.5329093f, 0.0f };
    float r2[4] = { 1.1643836f, 2.1124018f, 0.0f, 0.0f };
    memcpy(u->yuvRow0, r0, sizeof(r0));
    memcpy(u->yuvRow1, r1, sizeof(r1));
    memcpy(u->yuvRow2, r2, sizeof(r2));
}

static BOOL xbx_resolve_sr_target(
    uint32_t srcW,
    uint32_t srcH,
    uint32_t dstW,
    uint32_t dstH,
    const XbxRenderParams *params,
    uint32_t *outWPtr,
    uint32_t *outHPtr
) {
    if (!params || params->sr_mode == 0u || srcW < 64u || srcH < 64u || dstW < 64u || dstH < 64u) {
        return NO;
    }
    uint32_t desiredW = 0;
    uint32_t desiredH = 0;
    if (params->sr_output_width > 0u && params->sr_output_height > 0u) {
        desiredW = params->sr_output_width;
        desiredH = params->sr_output_height;
    } else if (params->fit_mode == 2u) {
        desiredW = dstW;
        desiredH = dstH;
    } else {
        double sx = (double)dstW / (double)srcW;
        double sy = (double)dstH / (double)srcH;
        double scale = (params->fit_mode == 1u) ? fmax(sx, sy) : fmin(sx, sy);
        uint32_t rw = (uint32_t)llround((double)srcW * scale);
        uint32_t rh = (uint32_t)llround((double)srcH * scale);
        if (rw < 2u) rw = 2u;
        if (rh < 2u) rh = 2u;
        desiredW = (rw & ~1u);
        desiredH = (rh & ~1u);
        if (desiredW < srcW) desiredW = srcW;
        if (desiredH < srcH) desiredH = srcH;
    }

    uint32_t outW = desiredW > kXbxSrMaxWidth ? kXbxSrMaxWidth : desiredW;
    uint32_t outH = desiredH > kXbxSrMaxHeight ? kXbxSrMaxHeight : desiredH;
    if (outW < srcW) outW = srcW;
    if (outH < srcH) outH = srcH;
    if (outW <= srcW && outH <= srcH) {
        return NO;
    }

    uint64_t budget = params->sr_budget_bytes > 0 ? params->sr_budget_bytes : kXbxDefaultSrBudgetBytes;
    uint64_t perSlotBytes = ((uint64_t)srcW * (uint64_t)srcH + (uint64_t)outW * (uint64_t)outH) * 8ULL;
    if (perSlotBytes > budget) {
        return NO;
    }

    if (outWPtr) *outWPtr = outW;
    if (outHPtr) *outHPtr = outH;
    return YES;
}

static uint32_t xbx_live_pipeline_key(const XbxRenderParams *params) {
    return (params->flags & 0x7u) | ((params->sharpen_mode & 0x3u) << 4);
}

static uint32_t xbx_sr_prep_pipeline_key(const XbxRenderParams *params) {
    return (params->flags & 0x3u);
}

static uint32_t xbx_sr_present_pipeline_key(const XbxRenderParams *params) {
    return ((params->flags & (1u << 2)) ? 1u : 0u) | ((params->sharpen_mode & 0x3u) << 4);
}

@implementation XbxCandidate
- (void)retainPixel:(CVPixelBufferRef)buffer {
    if (pixel == buffer) return;
    if (pixel) CVPixelBufferRelease(pixel);
    pixel = buffer ? CVPixelBufferRetain(buffer) : NULL;
}
- (void)releasePixel {
    if (pixel) {
        CVPixelBufferRelease(pixel);
        pixel = NULL;
    }
}
- (void)dealloc {
    [self releasePixel];
}
@end

@implementation XbxSrPool

- (instancetype)init {
    self = [super init];
    if (self) {
        _inputTextures = [NSMutableArray arrayWithCapacity:kXbxMaxFramesInFlight];
        _outputTextures = [NSMutableArray arrayWithCapacity:kXbxMaxFramesInFlight];
    }
    return self;
}

- (void)releaseAll {
    [self.inputTextures removeAllObjects];
    [self.outputTextures removeAllObjects];
    self.spatialScaler = nil;
    self.srcWidth = 0;
    self.srcHeight = 0;
    self.outWidth = 0;
    self.outHeight = 0;
    self.srMode = 0;
    self.activeBackend = 0;
    self.slotCount = 0;
    self.slotIndex = 0;
    self.allocatedBytes = 0;
}

- (BOOL)ensureForDevice:(id<MTLDevice>)device
                   srcW:(uint32_t)srcW
                   srcH:(uint32_t)srcH
                   outW:(uint32_t)outW
                   outH:(uint32_t)outH
                 srMode:(uint32_t)srMode
            budgetBytes:(uint64_t)budgetBytes {
    if (!device || srcW < 64u || srcH < 64u || outW < 64u || outH < 64u || srMode == 0u) {
        [self releaseAll];
        return NO;
    }
    uint64_t budget = budgetBytes > 0 ? budgetBytes : kXbxDefaultSrBudgetBytes;
    if (self.srcWidth == srcW &&
        self.srcHeight == srcH &&
        self.outWidth == outW &&
        self.outHeight == outH &&
        self.srMode == srMode &&
        self.activeBackend != 0u &&
        self.allocatedBytes <= budget &&
        self.inputTextures.count > 0 &&
        self.inputTextures.count == self.outputTextures.count) {
        return YES;
    }

    [self releaseAll];
    uint64_t perSlotBytes = ((uint64_t)srcW * (uint64_t)srcH + (uint64_t)outW * (uint64_t)outH) * 8ULL;
    if (perSlotBytes == 0 || perSlotBytes > budget) {
        return NO;
    }
    NSUInteger slots = (perSlotBytes * (uint64_t)kXbxMaxFramesInFlight <= budget)
        ? kXbxMaxFramesInFlight
        : 1;

    uint32_t backend = 2u; // 默认 FSR1 EASU 回退
    id<MTLFXSpatialScaler> scaler = nil;
    if (srMode == 1u && [MTLFXSpatialScalerDescriptor supportsDevice:device]) {
        MTLFXSpatialScalerDescriptor *fxDesc = [MTLFXSpatialScalerDescriptor new];
        fxDesc.inputWidth = srcW;
        fxDesc.inputHeight = srcH;
        fxDesc.outputWidth = outW;
        fxDesc.outputHeight = outH;
        fxDesc.colorTextureFormat = MTLPixelFormatRGBA16Float;
        fxDesc.outputTextureFormat = MTLPixelFormatRGBA16Float;
        fxDesc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
        scaler = [fxDesc newSpatialScalerWithDevice:device];
        if (scaler) {
            backend = 1u;
        }
    }

    MTLTextureDescriptor *inDesc = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                     width:srcW
                                    height:srcH
                                 mipmapped:NO];
    inDesc.storageMode = MTLStorageModePrivate;
    inDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;

    MTLTextureDescriptor *outDesc = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                     width:outW
                                    height:outH
                                 mipmapped:NO];
    outDesc.storageMode = MTLStorageModePrivate;
    outDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    for (NSUInteger i = 0; i < slots; ++i) {
        id<MTLTexture> inTex = [device newTextureWithDescriptor:inDesc];
        id<MTLTexture> outTex = [device newTextureWithDescriptor:outDesc];
        if (!inTex || !outTex) {
            [self releaseAll];
            return NO;
        }
        [self.inputTextures addObject:inTex];
        [self.outputTextures addObject:outTex];
    }

    self.srcWidth = srcW;
    self.srcHeight = srcH;
    self.outWidth = outW;
    self.outHeight = outH;
    self.srMode = srMode;
    self.activeBackend = backend;
    self.spatialScaler = scaler;
    self.slotCount = slots;
    self.slotIndex = 0;
    self.allocatedBytes = perSlotBytes * (uint64_t)slots;
    return YES;
}

- (void)dealloc {
    [self releaseAll];
}

@end

static id<MTLTexture> xbx_new_private_tex(
    id<MTLDevice> device,
    MTLPixelFormat fmt,
    uint32_t w,
    uint32_t h,
    MTLTextureUsage usage
) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:fmt
                                     width:MAX(1u, w)
                                    height:MAX(1u, h)
                                 mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = usage;
    return [device newTextureWithDescriptor:d];
}

@implementation XbxFgPool

- (instancetype)init {
    self = [super init];
    if (self) {
        _hudProbs = [NSMutableArray arrayWithCapacity:2];
        _interpTextures = [NSMutableArray arrayWithCapacity:2];
    }
    return self;
}

- (void)releaseAll {
    self.prevL0 = nil; self.prevL1 = nil; self.prevL2 = nil; self.prevL3 = nil;
    self.currL0 = nil; self.currL1 = nil; self.currL2 = nil; self.currL3 = nil;
    self.flowF3 = nil; self.flowB3 = nil;
    self.flowF2 = nil; self.flowB2 = nil;
    self.flowF1 = nil; self.flowB1 = nil;
    self.flowF0 = nil; self.flowB0 = nil;
    self.flowFSmooth = nil; self.flowBSmooth = nil;
    [self.hudProbs removeAllObjects];
    [self.interpTextures removeAllObjects];
    self.sceneCutBuffer = nil;
    self.srcWidth = 0;
    self.srcHeight = 0;
    self.workWidth = 0;
    self.workHeight = 0;
    self.allocatedBytes = 0;
    self.hudIndex = 0;
    self.interpIndex = 0;
}

- (BOOL)ensureForDevice:(id<MTLDevice>)device
                   srcW:(uint32_t)srcW
                   srcH:(uint32_t)srcH
                  workW:(uint32_t)workW
                  workH:(uint32_t)workH
            budgetBytes:(uint64_t)budgetBytes {
    if (!device || srcW < 64u || srcH < 64u || workW < 64u || workH < 64u) {
        [self releaseAll];
        return NO;
    }
    uint64_t budget = budgetBytes > 0 ? budgetBytes : kXbxDefaultSrBudgetBytes;
    if (self.srcWidth == srcW &&
        self.srcHeight == srcH &&
        self.workWidth == workW &&
        self.workHeight == workH &&
        self.allocatedBytes <= budget &&
        self.prevL0 && self.interpTextures.count > 0 && self.sceneCutBuffer) {
        return YES;
    }
    [self releaseAll];

    uint32_t w1 = MAX(16u, (workW + 1u) / 2u), h1 = MAX(16u, (workH + 1u) / 2u);
    uint32_t w2 = MAX(8u, (w1 + 1u) / 2u), h2 = MAX(8u, (h1 + 1u) / 2u);
    uint32_t w3 = MAX(8u, (w2 + 1u) / 2u), h3 = MAX(8u, (h2 + 1u) / 2u);

    uint64_t lumaBytes = ((uint64_t)workW * workH + (uint64_t)w1 * h1 + (uint64_t)w2 * h2 + (uint64_t)w3 * h3) * 2ULL * 2ULL;
    uint64_t flowBytes = ((uint64_t)workW * workH * 4ULL + (uint64_t)w1 * h1 * 2ULL + (uint64_t)w2 * h2 * 2ULL + (uint64_t)w3 * h3 * 2ULL) * 4ULL;
    uint64_t hudBytes = (uint64_t)workW * workH * 2ULL * 2ULL;
    uint64_t interpOneBytes = (uint64_t)srcW * srcH * 8ULL;
    uint64_t baseBytes = lumaBytes + flowBytes + hudBytes + interpOneBytes;
    if (baseBytes > budget) {
        return NO;
    }
    NSUInteger interpSlots = (baseBytes + interpOneBytes <= budget) ? 2 : 1;
    uint64_t totalBytes = lumaBytes + flowBytes + hudBytes + interpOneBytes * (uint64_t)interpSlots;

    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    self.prevL0 = xbx_new_private_tex(device, MTLPixelFormatR16Float, workW, workH, rw);
    self.prevL1 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w1, h1, rw);
    self.prevL2 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w2, h2, rw);
    self.prevL3 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w3, h3, rw);
    self.currL0 = xbx_new_private_tex(device, MTLPixelFormatR16Float, workW, workH, rw);
    self.currL1 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w1, h1, rw);
    self.currL2 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w2, h2, rw);
    self.currL3 = xbx_new_private_tex(device, MTLPixelFormatR16Float, w3, h3, rw);

    self.flowF3 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w3, h3, rw);
    self.flowB3 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w3, h3, rw);
    self.flowF2 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w2, h2, rw);
    self.flowB2 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w2, h2, rw);
    self.flowF1 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w1, h1, rw);
    self.flowB1 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, w1, h1, rw);
    self.flowF0 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, workW, workH, rw);
    self.flowB0 = xbx_new_private_tex(device, MTLPixelFormatRG16Float, workW, workH, rw);
    self.flowFSmooth = xbx_new_private_tex(device, MTLPixelFormatRG16Float, workW, workH, rw);
    self.flowBSmooth = xbx_new_private_tex(device, MTLPixelFormatRG16Float, workW, workH, rw);

    for (NSUInteger i = 0; i < 2; ++i) {
        id<MTLTexture> hTex = xbx_new_private_tex(device, MTLPixelFormatR16Float, workW, workH, rw | MTLTextureUsageRenderTarget);
        if (!hTex) { [self releaseAll]; return NO; }
        [self.hudProbs addObject:hTex];
    }
    for (NSUInteger i = 0; i < interpSlots; ++i) {
        id<MTLTexture> outTex = xbx_new_private_tex(device, MTLPixelFormatRGBA16Float, srcW, srcH, rw);
        if (!outTex) { [self releaseAll]; return NO; }
        [self.interpTextures addObject:outTex];
    }
    self.sceneCutBuffer = [device newBufferWithLength:sizeof(XbxFgSceneCutStats) options:MTLResourceStorageModeShared];

    if (!self.prevL0 || !self.prevL3 || !self.currL0 || !self.currL3 ||
        !self.flowF3 || !self.flowB3 || !self.flowF0 || !self.flowB0 ||
        !self.flowFSmooth || !self.flowBSmooth || !self.sceneCutBuffer) {
        [self releaseAll];
        return NO;
    }
    memset(self.sceneCutBuffer.contents, 0, sizeof(XbxFgSceneCutStats));
    self.srcWidth = srcW;
    self.srcHeight = srcH;
    self.workWidth = workW;
    self.workHeight = workH;
    self.allocatedBytes = totalBytes;
    self.hudIndex = 0;
    self.interpIndex = 0;
    return YES;
}

- (void)resetTemporalHistoryWithQueue:(id<MTLCommandQueue>)queue {
    if (!queue || self.hudProbs.count == 0) return;
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    if (!cmd) return;
    for (id<MTLTexture> tex in self.hudProbs) {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = tex;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rp];
        [enc endEncoding];
    }
    [cmd commit];
}

- (void)dealloc {
    [self releaseAll];
}

@end

@implementation XbxMacSession

- (void)dealloc {
    [self stopDisplayClock];
    [self.srPool releaseAll];
    [self.fgPool releaseAll];
    [_fgQueue removeAllObjects];
    if (decoder) {
        VTDecompressionSessionInvalidate(decoder);
        CFRelease(decoder);
    }
    if (format) CFRelease(format);
    if (textureCache) CFRelease(textureCache);
    if (lastDecodedPixel) CFRelease(lastDecodedPixel);
    if (releaseContext) releaseContext(context);
}

- (id<MTLRenderPipelineState>)cachedPipelineForKey:(NSNumber *)key
                                             cache:(NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *)cache
                                             order:(NSMutableArray<NSNumber *> *)order {
    @synchronized (self.pipelineLock) {
        id<MTLRenderPipelineState> existing = cache[key];
        if (existing && order) {
            [order removeObject:key];
            [order addObject:key];
        }
        return existing;
    }
}

/// 完全在锁外编译 Metal Render PSO，仅在写入字典时短暂持 `pipelineLock`，绝不阻塞 VideoToolbox 回调。
- (id<MTLRenderPipelineState>)compileAndStorePipelineWithFunctionName:(NSString *)fnName
                                                               params:(const XbxRenderParams *)params
                                                          pixelFormat:(MTLPixelFormat)pixelFormat
                                                                  key:(NSNumber *)key
                                                                cache:(NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *)cache
                                                                order:(NSMutableArray<NSNumber *> *)order {
    id<MTLRenderPipelineState> existing = [self cachedPipelineForKey:key cache:cache order:order];
    if (existing) return existing;

    MTLFunctionConstantValues *constants = [MTLFunctionConstantValues new];
    BOOL useColor = (params->flags & (1u << 0)) != 0;
    BOOL useDebanding = (params->flags & (1u << 1)) != 0;
    BOOL useDither = (params->flags & (1u << 2)) != 0;
    uint32_t sharpenMode = params->sharpen_mode;
    [constants setConstantValue:&useColor type:MTLDataTypeBool atIndex:0];
    [constants setConstantValue:&useDebanding type:MTLDataTypeBool atIndex:1];
    [constants setConstantValue:&useDither type:MTLDataTypeBool atIndex:2];
    [constants setConstantValue:&sharpenMode type:MTLDataTypeUInt atIndex:3];

    NSError *err = nil;
    id<MTLFunction> fs = [self.shaderLibrary newFunctionWithName:fnName
                                                  constantValues:constants
                                                           error:&err];
    if (!fs) return nil;

    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = self.vertexFunction;
    desc.fragmentFunction = fs;
    desc.colorAttachments[0].pixelFormat = pixelFormat;
    id<MTLRenderPipelineState> pso = [self.device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!pso) return nil;

    @synchronized (self.pipelineLock) {
        id<MTLRenderPipelineState> raced = cache[key];
        if (raced) return raced;
        if (order && cache.count >= kXbxMaxCachedPipelines) {
            NSNumber *evict = order.firstObject;
            if (evict) {
                [order removeObjectAtIndex:0];
                [cache removeObjectForKey:evict];
            }
        }
        cache[key] = pso;
        if (order) [order addObject:key];
        return pso;
    }
}

- (id<MTLComputePipelineState>)cachedFsr1Pipeline {
    @synchronized (self.pipelineLock) {
        return self.fsr1Pipeline;
    }
}

- (id<MTLComputePipelineState>)compileAndStoreFsr1Pipeline {
    id<MTLComputePipelineState> existing = [self cachedFsr1Pipeline];
    if (existing) return existing;

    id<MTLFunction> kernel = [self.shaderLibrary newFunctionWithName:@"xbx_fsr1_easu"];
    if (!kernel) return nil;
    NSError *err = nil;
    id<MTLComputePipelineState> pso = [self.device newComputePipelineStateWithFunction:kernel error:&err];
    if (!pso) return nil;

    @synchronized (self.pipelineLock) {
        if (!self.fsr1Pipeline) {
            self.fsr1Pipeline = pso;
        }
        return self.fsr1Pipeline;
    }
}

- (id<MTLComputePipelineState>)compileComputeKernelNamed:(NSString *)name {
    id<MTLFunction> kernel = [self.shaderLibrary newFunctionWithName:name];
    if (!kernel) return nil;
    NSError *err = nil;
    return [self.device newComputePipelineStateWithFunction:kernel error:&err];
}

- (BOOL)hasAllFgComputePipelines {
    @synchronized (self.pipelineLock) {
        return self.fgPyramidL0Pso && self.fgPyramidDownPso && self.fgSceneCutPso &&
            self.fgCoarsePso && self.fgRefineLkPso && self.fgBilateralPso &&
            self.fgHudMaskPso && self.fgWarpPso;
    }
}

- (void)compileAndStoreFgComputePipelines {
    if ([self hasAllFgComputePipelines]) return;
    id<MTLComputePipelineState> p0 = [self compileComputeKernelNamed:@"xbx_fg_pyramid_l0"];
    id<MTLComputePipelineState> p1 = [self compileComputeKernelNamed:@"xbx_fg_pyramid_down"];
    id<MTLComputePipelineState> p2 = [self compileComputeKernelNamed:@"xbx_fg_scene_cut_reduce"];
    id<MTLComputePipelineState> p3 = [self compileComputeKernelNamed:@"xbx_fg_coarse_census"];
    id<MTLComputePipelineState> p4 = [self compileComputeKernelNamed:@"xbx_fg_refine_lk"];
    id<MTLComputePipelineState> p5 = [self compileComputeKernelNamed:@"xbx_fg_bilateral_smooth"];
    id<MTLComputePipelineState> p6 = [self compileComputeKernelNamed:@"xbx_fg_hud_mask"];
    id<MTLComputePipelineState> p7 = [self compileComputeKernelNamed:@"xbx_fg_warp_compose"];
    @synchronized (self.pipelineLock) {
        if (!self.fgPyramidL0Pso && p0) self.fgPyramidL0Pso = p0;
        if (!self.fgPyramidDownPso && p1) self.fgPyramidDownPso = p1;
        if (!self.fgSceneCutPso && p2) self.fgSceneCutPso = p2;
        if (!self.fgCoarsePso && p3) self.fgCoarsePso = p3;
        if (!self.fgRefineLkPso && p4) self.fgRefineLkPso = p4;
        if (!self.fgBilateralPso && p5) self.fgBilateralPso = p5;
        if (!self.fgHudMaskPso && p6) self.fgHudMaskPso = p6;
        if (!self.fgWarpPso && p7) self.fgWarpPso = p7;
    }
}

- (void)warmPipelinesForParams:(XbxRenderParams)params {
    if (self.stopped || !self.psoWarmQueue) return;

    NSNumber *liveKey = @(xbx_live_pipeline_key(&params));
    NSNumber *liveTag = @(kWarmTagLive | liveKey.unsignedIntValue);
    BOOL needLive = NO;
    BOOL needSrPrep = NO;
    BOOL needSrPresent = NO;
    BOOL needFsr1 = NO;
    BOOL needFgCompute = NO;
    BOOL needRgbaPresent = NO;
    BOOL needSrPrepRgba = NO;
    NSNumber *prepKey = @(xbx_sr_prep_pipeline_key(&params));
    NSNumber *prepTag = @(kWarmTagSrPrep | prepKey.unsignedIntValue);
    NSNumber *presentKey = @(xbx_sr_present_pipeline_key(&params));
    NSNumber *presentTag = @(kWarmTagSrPresent | presentKey.unsignedIntValue);
    NSNumber *fsr1Tag = @(kWarmTagFsr1);
    NSNumber *fgComputeTag = @(kWarmTagFgCompute);
    NSNumber *rgbaPresentTag = @(kWarmTagRgbaPresent | liveKey.unsignedIntValue);
    NSNumber *srPrepRgbaTag = @(kWarmTagSrPrepRgba | prepKey.unsignedIntValue);

    @synchronized (self.pipelineLock) {
        if (!self.livePipelines[liveKey] && ![self.warmingKeys containsObject:liveTag]) {
            [self.warmingKeys addObject:liveTag];
            needLive = YES;
        }
        if (params.sr_mode != 0u) {
            if (!self.srPrepPipelines[prepKey] && ![self.warmingKeys containsObject:prepTag]) {
                [self.warmingKeys addObject:prepTag];
                needSrPrep = YES;
            }
            if (!self.srPresentPipelines[presentKey] && ![self.warmingKeys containsObject:presentTag]) {
                [self.warmingKeys addObject:presentTag];
                needSrPresent = YES;
            }
            if (!self.fsr1Pipeline && ![self.warmingKeys containsObject:fsr1Tag]) {
                [self.warmingKeys addObject:fsr1Tag];
                needFsr1 = YES;
            }
        }
        if (params.fg_enabled != 0u) {
            if (![self hasAllFgComputePipelines] && ![self.warmingKeys containsObject:fgComputeTag]) {
                [self.warmingKeys addObject:fgComputeTag];
                needFgCompute = YES;
            }
            if (!self.rgbaPresentPipelines[liveKey] && ![self.warmingKeys containsObject:rgbaPresentTag]) {
                [self.warmingKeys addObject:rgbaPresentTag];
                needRgbaPresent = YES;
            }
            if (params.sr_mode != 0u &&
                !self.srPrepRgbaPipelines[prepKey] &&
                ![self.warmingKeys containsObject:srPrepRgbaTag]) {
                [self.warmingKeys addObject:srPrepRgbaTag];
                needSrPrepRgba = YES;
            }
        }
    }

    if (!needLive && !needSrPrep && !needSrPresent && !needFsr1 &&
        !needFgCompute && !needRgbaPresent && !needSrPrepRgba) {
        return;
    }

    __weak XbxMacSession *weakSelf = self;
    dispatch_async(self.psoWarmQueue, ^{
        @autoreleasepool {
            XbxMacSession *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.stopped) return;
            XbxRenderParams copy = params;
            if (needLive) {
                [strongSelf compileAndStorePipelineWithFunctionName:@"xbx_fs"
                                                             params:&copy
                                                        pixelFormat:MTLPixelFormatBGRA8Unorm
                                                                key:liveKey
                                                              cache:strongSelf.livePipelines
                                                              order:strongSelf.livePipelineOrder];
            }
            if (needSrPrep) {
                [strongSelf compileAndStorePipelineWithFunctionName:@"xbx_sr_prep_fs"
                                                             params:&copy
                                                        pixelFormat:MTLPixelFormatRGBA16Float
                                                                key:prepKey
                                                              cache:strongSelf.srPrepPipelines
                                                              order:nil];
            }
            if (needSrPresent) {
                [strongSelf compileAndStorePipelineWithFunctionName:@"xbx_sr_present_fs"
                                                             params:&copy
                                                        pixelFormat:MTLPixelFormatBGRA8Unorm
                                                                key:presentKey
                                                              cache:strongSelf.srPresentPipelines
                                                              order:nil];
            }
            if (needFsr1) {
                [strongSelf compileAndStoreFsr1Pipeline];
            }
            if (needFgCompute) {
                [strongSelf compileAndStoreFgComputePipelines];
            }
            if (needRgbaPresent) {
                [strongSelf compileAndStorePipelineWithFunctionName:@"xbx_rgba_present_fs"
                                                             params:&copy
                                                        pixelFormat:MTLPixelFormatBGRA8Unorm
                                                                key:liveKey
                                                              cache:strongSelf.rgbaPresentPipelines
                                                              order:nil];
            }
            if (needSrPrepRgba) {
                [strongSelf compileAndStorePipelineWithFunctionName:@"xbx_sr_prep_rgba_fs"
                                                             params:&copy
                                                        pixelFormat:MTLPixelFormatRGBA16Float
                                                                key:prepKey
                                                              cache:strongSelf.srPrepRgbaPipelines
                                                              order:nil];
            }
            @synchronized (strongSelf.pipelineLock) {
                if (needLive) [strongSelf.warmingKeys removeObject:liveTag];
                if (needSrPrep) [strongSelf.warmingKeys removeObject:prepTag];
                if (needSrPresent) [strongSelf.warmingKeys removeObject:presentTag];
                if (needFsr1) [strongSelf.warmingKeys removeObject:fsr1Tag];
                if (needFgCompute) [strongSelf.warmingKeys removeObject:fgComputeTag];
                if (needRgbaPresent) [strongSelf.warmingKeys removeObject:rgbaPresentTag];
                if (needSrPrepRgba) [strongSelf.warmingKeys removeObject:srPrepRgbaTag];
            }
        }
    });
}

- (int32_t)updateRenderParams:(const XbxRenderParams *)params {
    if (!params || self.stopped) return -1;
    XbxRenderParams copy = *params;
    if (copy.sr_budget_bytes == 0) {
        copy.sr_budget_bytes = kXbxDefaultSrBudgetBytes;
    }
    @synchronized (self) {
        renderParams = copy;
    }
    // 锁外异步预热目标 PSO，切画质/开关超分时零阻塞 VideoToolbox 与 renderQueue。
    [self warmPipelinesForParams:copy];
    return 0;
}

- (void)scheduleLocked {
    NSUInteger maxFlight = renderParams.fg_enabled ? (kXbxMaxFramesInFlight + 1) : kXbxMaxFramesInFlight;
    BOOL hasWork = (_latest != nil) || (renderParams.fg_enabled && _fgQueue.count > 0);
    if (_renderQueued || _inFlight.count >= maxFlight || !hasWork || self.stopped) return;
    _renderQueued = YES;
    dispatch_async(_renderQueue, ^{
        @autoreleasepool {
            [self render];
        }
    });
}

- (void)offer:(CVPixelBufferRef)pixel fact:(XbxPresent)fact {
    if (!pixel || CVPixelBufferGetPlaneCount(pixel) < 2) {
        fact.status = -201;
        if (!self.stopped && receipt) receipt(context, &fact);
        return;
    }
    XbxCandidate *candidate = [XbxCandidate new];
    [candidate retainPixel:pixel];
    @synchronized (self) {
        if (self.stopped) return;
        if (fact.width > 0 && fact.height > 0 &&
            (self.lastWidth != 0 && (self.lastWidth != fact.width || self.lastHeight != fact.height))) {
            self.formatEpoch += 1;
        }
        if (fact.width > 0 && fact.height > 0) {
            self.lastWidth = fact.width;
            self.lastHeight = fact.height;
        }
        fact.format_epoch = self.formatEpoch;
        fact.effect_epoch = renderParams.effect_epoch;
        fact.display_clock_epoch = [self snapshotDisplayClock].epoch;
        fact.decoded_count = ++_decodedCount;
        fact.frame_kind = 0u;
        candidate.fact = fact;

        if (renderParams.fg_enabled != 0u) {
            // Phase 4 固定前瞻模式：4 槽按展开 RTP 排序窗口，满载淘汰最旧未消费项。
            if (_latest) {
                [_fgQueue addObject:_latest];
                _latest = nil;
            }
            while (_fgQueue.count >= kXbxFgQueueCapacity) {
                [_fgQueue removeObjectAtIndex:0];
                ++_replacedCount;
            }
            NSUInteger insertAt = _fgQueue.count;
            for (NSUInteger i = 0; i < _fgQueue.count; ++i) {
                if (xbx_rtp_is_before(fact.rtp, _fgQueue[i].fact.rtp)) {
                    insertAt = i;
                    break;
                }
            }
            [_fgQueue insertObject:candidate atIndex:insertAt];
        } else {
            // FG 关闭：严格 1 槽 latest-only 零回归直通。
            if (_fgQueue.count > 0) {
                _replacedCount += (uint32_t)_fgQueue.count;
                [_fgQueue removeAllObjects];
            }
            if (_latest) ++_replacedCount;
            _latest = candidate;
        }
        if (lastDecodedPixel) CVPixelBufferRelease(lastDecodedPixel);
        lastDecodedPixel = CVPixelBufferRetain(pixel);
        [self scheduleLocked];
    }
}

- (NSArray<NSValue *> *)drainReadyLocked {
    // GPU 完成和系统呈现分别回调。锁内按提交顺序摘取就绪回执，避免锁内执行同步 IPC。
    NSMutableArray<NSValue *> *ready = nil;
    XbxCandidate *first;
    while ((first = _inFlight.firstObject) && first.gpuCompleted) {
        XbxPresent fact = first.fact;
        if (!fact.status && fact.presented <= 0) break;
        [_inFlight removeObjectAtIndex:0];
        if (!self.stopped && receipt) {
            if (!ready) ready = [NSMutableArray arrayWithCapacity:2];
            [ready addObject:[NSValue valueWithBytes:&fact objCType:@encode(XbxPresent)]];
        }
    }
    [self scheduleLocked];
    return ready;
}

- (void)emitReceipts:(NSArray<NSValue *> *)ready {
    if (!ready.count || !receipt) return;
    for (NSValue *item in ready) {
        if (self.stopped) break;
        XbxPresent fact;
        [item getValue:&fact size:sizeof(fact)];
        receipt(context, &fact);
    }
}

- (void)retireReadyLocked {
    NSArray<NSValue *> *ready = [self drainReadyLocked];
    [self emitReceipts:ready];
}

- (void)completeGpuFor:(XbxCandidate *)candidate status:(int32_t)status {
    NSArray<NSValue *> *ready = nil;
    double gpuDoneAt = xbx_mac_clock();
    @synchronized (self) {
        [candidate releasePixel];
        candidate.gpuCompleted = YES;
        XbxPresent fact = candidate.fact;
        if (fact.gpu_completed <= 0) fact.gpu_completed = gpuDoneAt;
        if (status) fact.status = status;
        candidate.fact = fact;
        ready = [self drainReadyLocked];
    }
    [self emitReceipts:ready];
}

- (BOOL)encodeNv12PassToTarget:(id<MTLTexture>)targetTex
                         pixel:(CVPixelBufferRef)pixel
                        params:(const XbxRenderParams *)params
                      pipeline:(id<MTLRenderPipelineState>)pipeline
                       fitMode:(uint32_t)fitMode
                        buffer:(id<MTLCommandBuffer>)buffer {
    size_t yWidth = CVPixelBufferGetWidthOfPlane(pixel, 0);
    size_t yHeight = CVPixelBufferGetHeightOfPlane(pixel, 0);
    size_t uvWidth = CVPixelBufferGetWidthOfPlane(pixel, 1);
    size_t uvHeight = CVPixelBufferGetHeightOfPlane(pixel, 1);
    if (yWidth < 1 || yHeight < 1 || uvWidth < 1 || uvHeight < 1) return NO;

    CVMetalTextureRef yRef = NULL, uvRef = NULL;
    CVReturn yErr = CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, textureCache, pixel, NULL, MTLPixelFormatR8Unorm, yWidth, yHeight, 0, &yRef
    );
    CVReturn uvErr = CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, textureCache, pixel, NULL, MTLPixelFormatRG8Unorm, uvWidth, uvHeight, 1, &uvRef
    );
    id<MTLTexture> yTex = yRef ? CVMetalTextureGetTexture(yRef) : nil;
    id<MTLTexture> uvTex = uvRef ? CVMetalTextureGetTexture(uvRef) : nil;
    if (yErr || uvErr || !yTex || !uvTex) {
        if (yRef) CFRelease(yRef);
        if (uvRef) CFRelease(uvRef);
        return NO;
    }

    XbxScaleUniform scaleUniform = xbx_scale_uniform_for(
        yWidth, yHeight, targetTex.width, targetTex.height, fitMode
    );
    XbxFragmentUniform fragUniform;
    memset(&fragUniform, 0, sizeof(fragUniform));
    xbx_fill_yuv_uniform(pixel, &fragUniform);
    memcpy(fragUniform.colorRow0, params->color_row0, sizeof(fragUniform.colorRow0));
    memcpy(fragUniform.colorRow1, params->color_row1, sizeof(fragUniform.colorRow1));
    memcpy(fragUniform.colorRow2, params->color_row2, sizeof(fragUniform.colorRow2));
    memcpy(fragUniform.colorOffset, params->color_offset, sizeof(fragUniform.colorOffset));
    fragUniform.texelSize[0] = 1.0f / (float)yWidth;
    fragUniform.texelSize[1] = 1.0f / (float)yHeight;
    fragUniform.sharpenStrength = params->sharpen_strength;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = targetTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);

    id<MTLRenderCommandEncoder> enc = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) {
        CFRelease(yRef);
        CFRelease(uvRef);
        return NO;
    }
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:&scaleUniform length:sizeof(scaleUniform) atIndex:0];
    [enc setFragmentTexture:yTex atIndex:0];
    [enc setFragmentTexture:uvTex atIndex:1];
    [enc setFragmentBytes:&fragUniform length:sizeof(fragUniform) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];

    CFRelease(yRef);
    CFRelease(uvRef);
    return YES;
}

- (BOOL)encodeFsr1UpscaleFrom:(id<MTLTexture>)inTex
                           to:(id<MTLTexture>)outTex
                     pipeline:(id<MTLComputePipelineState>)fsrPipeline
                       buffer:(id<MTLCommandBuffer>)buffer {
    id<MTLComputeCommandEncoder> enc = [buffer computeCommandEncoder];
    if (!enc) return NO;
    XbxFsr1Uniform u = {
        .srcSize = { (float)inTex.width, (float)inTex.height },
        .outSize = { (float)outTex.width, (float)outTex.height },
        .invSrcSize = { 1.0f / (float)inTex.width, 1.0f / (float)inTex.height },
        .invOutSize = { 1.0f / (float)outTex.width, 1.0f / (float)outTex.height },
    };
    [enc setComputePipelineState:fsrPipeline];
    [enc setTexture:inTex atIndex:0];
    [enc setTexture:outTex atIndex:1];
    [enc setBytes:&u length:sizeof(u) atIndex:0];
    MTLSize tg = MTLSizeMake(16, 16, 1);
    MTLSize grid = MTLSizeMake((outTex.width + 15) / 16, (outTex.height + 15) / 16, 1);
    [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
    [enc endEncoding];
    return YES;
}

- (BOOL)encodeSrPresentFrom:(id<MTLTexture>)srTex
                   toTarget:(id<MTLTexture>)targetTex
                       srcW:(size_t)srcW
                       srcH:(size_t)srcH
                     params:(const XbxRenderParams *)params
                   pipeline:(id<MTLRenderPipelineState>)pipeline
                     buffer:(id<MTLCommandBuffer>)buffer {
    XbxScaleUniform scaleUniform = xbx_scale_uniform_for(
        srcW, srcH, targetTex.width, targetTex.height, params->fit_mode
    );
    XbxFragmentUniform fragUniform;
    memset(&fragUniform, 0, sizeof(fragUniform));
    // 放大后 USM/CAS 锐化采样步长基于超分后的高分辨率纹理尺寸。
    fragUniform.texelSize[0] = 1.0f / (float)srTex.width;
    fragUniform.texelSize[1] = 1.0f / (float)srTex.height;
    fragUniform.sharpenStrength = params->sharpen_strength;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = targetTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);

    id<MTLRenderCommandEncoder> enc = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) return NO;
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:&scaleUniform length:sizeof(scaleUniform) atIndex:0];
    [enc setFragmentTexture:srTex atIndex:0];
    [enc setFragmentBytes:&fragUniform length:sizeof(fragUniform) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return YES;
}

- (BOOL)encodeRgbaPassToTarget:(id<MTLTexture>)targetTex
                       rgbaTex:(id<MTLTexture>)rgbaTex
                        params:(const XbxRenderParams *)params
                      pipeline:(id<MTLRenderPipelineState>)pipeline
                       fitMode:(uint32_t)fitMode
                        buffer:(id<MTLCommandBuffer>)buffer {
    if (!targetTex || !rgbaTex || !params || !pipeline || !buffer) return NO;
    XbxScaleUniform scaleUniform = xbx_scale_uniform_for(
        rgbaTex.width, rgbaTex.height, targetTex.width, targetTex.height, fitMode
    );
    XbxFragmentUniform fragUniform;
    memset(&fragUniform, 0, sizeof(fragUniform));
    memcpy(fragUniform.colorRow0, params->color_row0, sizeof(fragUniform.colorRow0));
    memcpy(fragUniform.colorRow1, params->color_row1, sizeof(fragUniform.colorRow1));
    memcpy(fragUniform.colorRow2, params->color_row2, sizeof(fragUniform.colorRow2));
    memcpy(fragUniform.colorOffset, params->color_offset, sizeof(fragUniform.colorOffset));
    fragUniform.texelSize[0] = 1.0f / (float)rgbaTex.width;
    fragUniform.texelSize[1] = 1.0f / (float)rgbaTex.height;
    fragUniform.sharpenStrength = params->sharpen_strength;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = targetTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);

    id<MTLRenderCommandEncoder> enc = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) return NO;
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:&scaleUniform length:sizeof(scaleUniform) atIndex:0];
    [enc setFragmentTexture:rgbaTex atIndex:0];
    [enc setFragmentBytes:&fragUniform length:sizeof(fragUniform) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return YES;
}

- (id<MTLTexture>)dispatchFgSingleCbFrom:(CVPixelBufferRef)prevPixel
                                      to:(CVPixelBufferRef)currPixel
                                   workW:(uint32_t)workW
                                   workH:(uint32_t)workH
                                   phase:(float)phase
                             budgetBytes:(uint64_t)budgetBytes {
    if (!prevPixel || !currPixel || !textureCache || ![self hasAllFgComputePipelines]) return nil;
    size_t srcW = CVPixelBufferGetWidthOfPlane(currPixel, 0);
    size_t srcH = CVPixelBufferGetHeightOfPlane(currPixel, 0);
    if (srcW != CVPixelBufferGetWidthOfPlane(prevPixel, 0) ||
        srcH != CVPixelBufferGetHeightOfPlane(prevPixel, 0) ||
        srcW < 64 || srcH < 64) {
        return nil;
    }
    BOOL poolWasNew = (self.fgPool.srcWidth != (uint32_t)srcW ||
                       self.fgPool.srcHeight != (uint32_t)srcH ||
                       self.fgPool.workWidth != workW ||
                       self.fgPool.workHeight != workH);
    if (![self.fgPool ensureForDevice:self.device
                                 srcW:(uint32_t)srcW
                                 srcH:(uint32_t)srcH
                                workW:workW
                                workH:workH
                          budgetBytes:budgetBytes]) {
        return nil;
    }
    if (poolWasNew) {
        [self.fgPool resetTemporalHistoryWithQueue:_commands];
    }

    size_t uvW = CVPixelBufferGetWidthOfPlane(currPixel, 1);
    size_t uvH = CVPixelBufferGetHeightOfPlane(currPixel, 1);
    CVMetalTextureRef prevYRef = NULL, prevUVRef = NULL, currYRef = NULL, currUVRef = NULL;
    CVReturn e0 = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, prevPixel, NULL, MTLPixelFormatR8Unorm, srcW, srcH, 0, &prevYRef);
    CVReturn e1 = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, prevPixel, NULL, MTLPixelFormatRG8Unorm, uvW, uvH, 1, &prevUVRef);
    CVReturn e2 = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, currPixel, NULL, MTLPixelFormatR8Unorm, srcW, srcH, 0, &currYRef);
    CVReturn e3 = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, currPixel, NULL, MTLPixelFormatRG8Unorm, uvW, uvH, 1, &currUVRef);
    id<MTLTexture> prevY = prevYRef ? CVMetalTextureGetTexture(prevYRef) : nil;
    id<MTLTexture> prevUV = prevUVRef ? CVMetalTextureGetTexture(prevUVRef) : nil;
    id<MTLTexture> currY = currYRef ? CVMetalTextureGetTexture(currYRef) : nil;
    id<MTLTexture> currUV = currUVRef ? CVMetalTextureGetTexture(currUVRef) : nil;
    if (e0 || e1 || e2 || e3 || !prevY || !prevUV || !currY || !currUV) {
        if (prevYRef) CFRelease(prevYRef);
        if (prevUVRef) CFRelease(prevUVRef);
        if (currYRef) CFRelease(currYRef);
        if (currUVRef) CFRelease(currUVRef);
        return nil;
    }

    id<MTLCommandBuffer> fgCmd = [_commands commandBuffer];
    if (!fgCmd) {
        CFRelease(prevYRef); CFRelease(prevUVRef); CFRelease(currYRef); CFRelease(currUVRef);
        return nil;
    }

    // 16B 共享切镜统计在 GPU 归约前归零，单 CB 内联完成归约与判定，零 CPU 同步等待。
    id<MTLBlitCommandEncoder> blit = [fgCmd blitCommandEncoder];
    [blit fillBuffer:self.fgPool.sceneCutBuffer range:NSMakeRange(0, sizeof(XbxFgSceneCutStats)) value:0];
    [blit endEncoding];

    XbxFragmentUniform yuvRef;
    memset(&yuvRef, 0, sizeof(yuvRef));
    xbx_fill_yuv_uniform(currPixel, &yuvRef);

    XbxFgUniform u;
    memset(&u, 0, sizeof(u));
    memcpy(u.yuvRow0, yuvRef.yuvRow0, sizeof(u.yuvRow0));
    memcpy(u.yuvRow1, yuvRef.yuvRow1, sizeof(u.yuvRow1));
    memcpy(u.yuvRow2, yuvRef.yuvRow2, sizeof(u.yuvRow2));
    memcpy(u.yuvOffset, yuvRef.yuvOffset, sizeof(u.yuvOffset));
    u.srcSize[0] = (uint32_t)srcW;
    u.srcSize[1] = (uint32_t)srcH;
    u.workSize[0] = workW;
    u.workSize[1] = workH;
    u.phase = phase;
    u.flowScale = 2.0f;
    u.hudDecay = 0.88f;
    u.sceneCutThreshold = 0.24f;

    id<MTLComputeCommandEncoder> enc = [fgCmd computeCommandEncoder];
    if (!enc) {
        CFRelease(prevYRef); CFRelease(prevUVRef); CFRelease(currYRef); CFRelease(currUVRef);
        return nil;
    }
    MTLSize tg16 = MTLSizeMake(16, 16, 1);
    void (^dispatch2D)(uint32_t, uint32_t) = ^(uint32_t w, uint32_t h) {
        MTLSize grid = MTLSizeMake((w + 15u) / 16u, (h + 15u) / 16u, 1);
        [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg16];
    };

    // 1) L0 亮度提取 (A, B)
    [enc setComputePipelineState:self.fgPyramidL0Pso];
    [enc setBytes:&u length:sizeof(u) atIndex:0];
    [enc setTexture:prevY atIndex:0];
    [enc setTexture:self.fgPool.prevL0 atIndex:1];
    dispatch2D(workW, workH);
    [enc setTexture:currY atIndex:0];
    [enc setTexture:self.fgPool.currL0 atIndex:1];
    dispatch2D(workW, workH);

    // 2) L1..L3 金字塔下采样
    id<MTLTexture> prevLvls[4] = { self.fgPool.prevL0, self.fgPool.prevL1, self.fgPool.prevL2, self.fgPool.prevL3 };
    id<MTLTexture> currLvls[4] = { self.fgPool.currL0, self.fgPool.currL1, self.fgPool.currL2, self.fgPool.currL3 };
    [enc setComputePipelineState:self.fgPyramidDownPso];
    for (int lv = 1; lv <= 3; ++lv) {
        u.prevLevelSize[0] = (uint32_t)prevLvls[lv - 1].width;
        u.prevLevelSize[1] = (uint32_t)prevLvls[lv - 1].height;
        u.levelSize[0] = (uint32_t)prevLvls[lv].width;
        u.levelSize[1] = (uint32_t)prevLvls[lv].height;
        [enc setBytes:&u length:sizeof(u) atIndex:0];
        [enc setTexture:prevLvls[lv - 1] atIndex:0];
        [enc setTexture:prevLvls[lv] atIndex:1];
        dispatch2D(u.levelSize[0], u.levelSize[1]);
        [enc setTexture:currLvls[lv - 1] atIndex:0];
        [enc setTexture:currLvls[lv] atIndex:1];
        dispatch2D(u.levelSize[0], u.levelSize[1]);
    }

    // 3) L3 场景切换并行归约
    u.levelSize[0] = (uint32_t)self.fgPool.prevL3.width;
    u.levelSize[1] = (uint32_t)self.fgPool.prevL3.height;
    [enc setComputePipelineState:self.fgSceneCutPso];
    [enc setTexture:self.fgPool.prevL3 atIndex:0];
    [enc setTexture:self.fgPool.currL3 atIndex:1];
    [enc setBuffer:self.fgPool.sceneCutBuffer offset:0 atIndex:0];
    [enc setBytes:&u length:sizeof(u) atIndex:1];
    dispatch2D(u.levelSize[0], u.levelSize[1]);

    // 4) L3 Census + 梯度特征双向粗搜索
    [enc setComputePipelineState:self.fgCoarsePso];
    [enc setTexture:self.fgPool.prevL3 atIndex:0];
    [enc setTexture:self.fgPool.currL3 atIndex:1];
    [enc setTexture:self.fgPool.flowF3 atIndex:2];
    [enc setTexture:self.fgPool.flowB3 atIndex:3];
    [enc setBytes:&u length:sizeof(u) atIndex:0];
    dispatch2D(u.levelSize[0], u.levelSize[1]);

    // 5) L2 -> L1 -> L0 多级双向 LK 精化
    id<MTLTexture> flowFs[4] = { self.fgPool.flowF0, self.fgPool.flowF1, self.fgPool.flowF2, self.fgPool.flowF3 };
    id<MTLTexture> flowBs[4] = { self.fgPool.flowB0, self.fgPool.flowB1, self.fgPool.flowB2, self.fgPool.flowB3 };
    [enc setComputePipelineState:self.fgRefineLkPso];
    for (int lv = 2; lv >= 0; --lv) {
        u.levelSize[0] = (uint32_t)prevLvls[lv].width;
        u.levelSize[1] = (uint32_t)prevLvls[lv].height;
        u.flowScale = 2.0f;
        [enc setTexture:prevLvls[lv] atIndex:0];
        [enc setTexture:currLvls[lv] atIndex:1];
        [enc setTexture:flowFs[lv + 1] atIndex:2];
        [enc setTexture:flowBs[lv + 1] atIndex:3];
        [enc setTexture:flowFs[lv] atIndex:4];
        [enc setTexture:flowBs[lv] atIndex:5];
        [enc setBytes:&u length:sizeof(u) atIndex:0];
        dispatch2D(u.levelSize[0], u.levelSize[1]);
    }

    // 6) L0 Edge-Aware 双边流场精化
    u.levelSize[0] = workW;
    u.levelSize[1] = workH;
    [enc setComputePipelineState:self.fgBilateralPso];
    [enc setTexture:self.fgPool.prevL0 atIndex:0];
    [enc setTexture:self.fgPool.currL0 atIndex:1];
    [enc setTexture:self.fgPool.flowF0 atIndex:2];
    [enc setTexture:self.fgPool.flowB0 atIndex:3];
    [enc setTexture:self.fgPool.flowFSmooth atIndex:4];
    [enc setTexture:self.fgPool.flowBSmooth atIndex:5];
    [enc setBytes:&u length:sizeof(u) atIndex:0];
    dispatch2D(workW, workH);

    // 7) 多帧时序静态 HUD 概率图更新
    NSUInteger prevHudIdx = self.fgPool.hudIndex % self.fgPool.hudProbs.count;
    NSUInteger nextHudIdx = (prevHudIdx + 1) % self.fgPool.hudProbs.count;
    self.fgPool.hudIndex = nextHudIdx;
    id<MTLTexture> prevHudTex = self.fgPool.hudProbs[prevHudIdx];
    id<MTLTexture> nextHudTex = self.fgPool.hudProbs[nextHudIdx];
    [enc setComputePipelineState:self.fgHudMaskPso];
    [enc setTexture:self.fgPool.prevL0 atIndex:0];
    [enc setTexture:self.fgPool.currL0 atIndex:1];
    [enc setTexture:self.fgPool.flowFSmooth atIndex:2];
    [enc setTexture:self.fgPool.flowBSmooth atIndex:3];
    [enc setTexture:prevHudTex atIndex:4];
    [enc setTexture:nextHudTex atIndex:5];
    [enc setBuffer:self.fgPool.sceneCutBuffer offset:0 atIndex:0];
    [enc setBytes:&u length:sizeof(u) atIndex:1];
    dispatch2D(workW, workH);

    // 8) 全分辨率原生 NV12 双向 Warp + 遮挡推理 + HUD 锁定 -> RGBA16F
    NSUInteger outSlot = self.fgPool.interpIndex % self.fgPool.interpTextures.count;
    self.fgPool.interpIndex += 1;
    id<MTLTexture> outInterp = self.fgPool.interpTextures[outSlot];
    [enc setComputePipelineState:self.fgWarpPso];
    [enc setTexture:prevY atIndex:0];
    [enc setTexture:prevUV atIndex:1];
    [enc setTexture:currY atIndex:2];
    [enc setTexture:currUV atIndex:3];
    [enc setTexture:self.fgPool.flowFSmooth atIndex:4];
    [enc setTexture:self.fgPool.flowBSmooth atIndex:5];
    [enc setTexture:nextHudTex atIndex:6];
    [enc setTexture:outInterp atIndex:7];
    [enc setBuffer:self.fgPool.sceneCutBuffer offset:0 atIndex:0];
    [enc setBytes:&u length:sizeof(u) atIndex:1];
    dispatch2D((uint32_t)srcW, (uint32_t)srcH);

    [enc endEncoding];

    __weak XbxMacSession *weakSelf = self;
    id<MTLBuffer> statsBuf = self.fgPool.sceneCutBuffer;
    [fgCmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
        XbxMacSession *strongSelf = weakSelf;
        if (!strongSelf || done.status != MTLCommandBufferStatusCompleted) return;
        double gpuMs = (done.GPUEndTime > done.GPUStartTime)
            ? (done.GPUEndTime - done.GPUStartTime) * 1000.0
            : 0.0;
        uint32_t cutFlag = 0u;
        const XbxFgSceneCutStats *st = (const XbxFgSceneCutStats *)statsBuf.contents;
        if (st && st->pixelCount > 0u) {
            double meanSad = (double)st->sadAccum / ((double)st->pixelCount * 1024.0);
            double highRatio = (double)st->highDiffCount / (double)st->pixelCount;
            if (meanSad > 0.24 || highRatio > 0.42) {
                cutFlag = 1u;
            }
        }
        @synchronized (strongSelf) {
            strongSelf.fgLastGpuMs = gpuMs;
            strongSelf.fgLastSceneCut = cutFlag;
        }
    }];
    [fgCmd commit];

    CFRelease(prevYRef);
    CFRelease(prevUVRef);
    CFRelease(currYRef);
    CFRelease(currUVRef);
    return outInterp;
}
- (void)observeSrGpuDurationMs:(double)gpuMs {
    double budget = self.srPrepareBudgetMs > 0.0 ? self.srPrepareBudgetMs : kXbxDefaultSrPrepareBudgetMs;
    os_unfair_lock_lock(&srBudgetLock);
    if (gpuMs > budget) {
        srOverBudgetStreak += 1;
        if (srOverBudgetStreak >= 2u) {
            srBackoffUntilMs = xbx_mac_clock() + 2000.0;
            srOverBudgetStreak = 0;
        }
    } else {
        srOverBudgetStreak = 0;
    }
    os_unfair_lock_unlock(&srBudgetLock);
}

- (BOOL)isSrInGpuBackoffForEpoch:(uint32_t)effectEpoch {
    double now = xbx_mac_clock();
    BOOL backedOff = NO;
    os_unfair_lock_lock(&srBudgetLock);
    if (srLastEffectEpoch != effectEpoch) {
        srLastEffectEpoch = effectEpoch;
        srOverBudgetStreak = 0;
        srBackoffUntilMs = 0.0;
    } else if (srBackoffUntilMs > now) {
        backedOff = YES;
    }
    os_unfair_lock_unlock(&srBudgetLock);
    return backedOff;
}

- (BOOL)presentRgbaTexture:(id<MTLTexture>)rgbaTex
                   srcW:(size_t)srcW
                   srcH:(size_t)srcH
                 params:(const XbxRenderParams *)params
              baseFact:(XbxPresent)baseFact
             workHeight:(uint32_t)workHeight
               targetMs:(double)targetMs {
    if (!rgbaTex || self.stopped) return NO;
    NSNumber *liveKey = @(xbx_live_pipeline_key(params));
    id<MTLRenderPipelineState> rgbaPipe = [self cachedPipelineForKey:liveKey
                                                               cache:self.rgbaPresentPipelines
                                                               order:nil];
    if (!rgbaPipe) {
        [self warmPipelinesForParams:*params];
        return NO;
    }

    CGSize layerSize = _metal.drawableSize;
    uint32_t dstW = (uint32_t)llround(layerSize.width);
    uint32_t dstH = (uint32_t)llround(layerSize.height);
    uint32_t srOutW = 0, srOutH = 0;
    BOOL wantsSr = xbx_resolve_sr_target((uint32_t)srcW, (uint32_t)srcH, dstW, dstH, params, &srOutW, &srOutH);
    id<MTLTexture> preparedSrTex = nil;
    id<MTLRenderPipelineState> srPresentPipeline = nil;
    uint32_t srActiveBackend = 0u;

    if (wantsSr && ![self isSrInGpuBackoffForEpoch:params->effect_epoch]) {
        NSNumber *prepKey = @(xbx_sr_prep_pipeline_key(params));
        NSNumber *presentKey = @(xbx_sr_present_pipeline_key(params));
        id<MTLRenderPipelineState> srPrepRgba = [self cachedPipelineForKey:prepKey
                                                                     cache:self.srPrepRgbaPipelines
                                                                     order:nil];
        srPresentPipeline = [self cachedPipelineForKey:presentKey
                                                 cache:self.srPresentPipelines
                                                 order:nil];
        if (!srPrepRgba || !srPresentPipeline) {
            [self warmPipelinesForParams:*params];
        } else {
            uint64_t totalBudget = params->sr_budget_bytes > 0 ? params->sr_budget_bytes : kXbxDefaultSrBudgetBytes;
            uint64_t srBudget = totalBudget > self.fgPool.allocatedBytes ? (totalBudget - self.fgPool.allocatedBytes) : 0;
            BOOL poolOk = [self.srPool ensureForDevice:self.device
                                                  srcW:(uint32_t)srcW
                                                  srcH:(uint32_t)srcH
                                                  outW:srOutW
                                                  outH:srOutH
                                                srMode:params->sr_mode
                                           budgetBytes:srBudget];
            id<MTLComputePipelineState> fsr1Pipe = (poolOk && self.srPool.activeBackend == 2u)
                ? [self cachedFsr1Pipeline]
                : nil;
            if (poolOk && (self.srPool.activeBackend == 1u || fsr1Pipe)) {
                NSUInteger idx = self.srPool.slotIndex % self.srPool.slotCount;
                self.srPool.slotIndex += 1;
                id<MTLTexture> inTex = self.srPool.inputTextures[idx];
                id<MTLTexture> outTex = self.srPool.outputTextures[idx];
                id<MTLCommandBuffer> prepBuf = [_commands commandBuffer];
                BOOL prepEncoded = prepBuf != nil && [self encodeRgbaPassToTarget:inTex
                                                                          rgbaTex:rgbaTex
                                                                           params:params
                                                                         pipeline:srPrepRgba
                                                                          fitMode:2u
                                                                           buffer:prepBuf];
                BOOL upscaleEncoded = NO;
                if (prepEncoded) {
                    if (self.srPool.activeBackend == 1u && self.srPool.spatialScaler) {
                        self.srPool.spatialScaler.inputContentWidth = srcW;
                        self.srPool.spatialScaler.inputContentHeight = srcH;
                        self.srPool.spatialScaler.colorTexture = inTex;
                        self.srPool.spatialScaler.outputTexture = outTex;
                        [self.srPool.spatialScaler encodeToCommandBuffer:prepBuf];
                        upscaleEncoded = YES;
                    } else if (fsr1Pipe) {
                        upscaleEncoded = [self encodeFsr1UpscaleFrom:inTex
                                                                  to:outTex
                                                            pipeline:fsr1Pipe
                                                              buffer:prepBuf];
                    }
                }
                if (upscaleEncoded) {
                    [prepBuf commit];
                    preparedSrTex = outTex;
                    srActiveBackend = self.srPool.activeBackend;
                }
            }
        }
    }

    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    id<MTLCommandBuffer> buffer = [_commands commandBuffer];
    if (!drawable || !buffer) return NO;

    BOOL encoded = NO;
    if (preparedSrTex && srPresentPipeline) {
        encoded = [self encodeSrPresentFrom:preparedSrTex
                                   toTarget:drawable.texture
                                       srcW:srcW
                                       srcH:srcH
                                     params:params
                                   pipeline:srPresentPipeline
                                     buffer:buffer];
    } else {
        srActiveBackend = 0u;
        encoded = [self encodeRgbaPassToTarget:drawable.texture
                                       rgbaTex:rgbaTex
                                        params:params
                                      pipeline:rgbaPipe
                                       fitMode:params->fit_mode
                                        buffer:buffer];
    }
    if (!encoded) return NO;

    XbxCandidate *genCandidate = [XbxCandidate new];
    double submittedAt = xbx_mac_clock();
    uint64_t allocatedBytes = self.srPool.allocatedBytes + self.fgPool.allocatedBytes;
    @synchronized (self) {
        XbxPresent fact = baseFact;
        fact.frame_kind = 1u;
        fact.fg_work_height = workHeight;
        fact.fg_gpu_ms = (float)self.fgLastGpuMs;
        fact.fg_scene_cut = self.fgLastSceneCut;
        fact.submit_count = ++_submitCount;
        fact.submitted = submittedAt;
        fact.target = targetMs;
        fact.sr_active = srActiveBackend;
        fact.allocated_texture_bytes = allocatedBytes;
        genCandidate.fact = fact;
        [_inFlight addObject:genCandidate];
    }

    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        NSArray<NSValue *> *ready = nil;
        @synchronized (self) {
            XbxPresent result = genCandidate.fact;
            if (result.status) return;
            result.presented = shown.presentedTime * 1000.0;
            if (result.presented <= 0) result.status = -203;
            genCandidate.fact = result;
            ready = [self drainReadyLocked];
        }
        [self emitReceipts:ready];
    }];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
        [self completeGpuFor:genCandidate status:done.status == MTLCommandBufferStatusError ? -204 : 0];
    }];

    if (targetMs > submittedAt + 1.0 && targetMs < submittedAt + 120.0) {
        [buffer presentDrawable:drawable atTime:targetMs / 1000.0];
    } else {
        [buffer presentDrawable:drawable];
    }
    [buffer commit];
    return YES;
}

- (void)render {
    XbxCandidate *candidate = nil;
    CVPixelBufferRef pixel = NULL;
    XbxRenderParams params;
    @synchronized (self) {
        _renderQueued = NO;
        if (self.stopped) return;
        params = renderParams;
        if (params.fg_enabled != 0u && _fgQueue.count > 0) {
            candidate = _fgQueue.firstObject;
            [_fgQueue removeObjectAtIndex:0];
        } else if (_latest) {
            candidate = _latest;
            _latest = nil;
        } else {
            return;
        }
        pixel = candidate->pixel ? CVPixelBufferRetain(candidate->pixel) : NULL;
        XbxPresent fact = candidate.fact;
        fact.replaced_count = _replacedCount;
        fact.effect_epoch = params.effect_epoch;
        fact.frame_kind = 0u;
        fact.fg_work_height = 0u;
        fact.fg_gpu_ms = 0.0f;
        fact.fg_scene_cut = 0u;
        candidate.fact = fact;
        [_inFlight addObject:candidate];
    }
    if (!pixel || self.stopped || !textureCache) {
        if (pixel) CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }

    // FG 关闭时立即确定性回收离屏光流池与历史引用，保证 0 残留与直通零回归。
    if (params.fg_enabled == 0u) {
        if (self.fgPool.allocatedBytes > 0) {
            [self.fgPool releaseAll];
        }
        self.fgPrevFrame = nil;
        self.fgTimelinePrimed = NO;
        self.fgSourceIntervalMs = 0.0;
    }

    // 1) 无锁获取单 Pass PSO；未命中时异步预热并优先沿用上一有效 PSO 过渡，绝不持锁阻塞解码或停顿呈现。
    NSNumber *liveKey = @(xbx_live_pipeline_key(&params));
    uint32_t effectiveEffectEpoch = params.effect_epoch;
    id<MTLRenderPipelineState> livePipeline = [self cachedPipelineForKey:liveKey
                                                                   cache:self.livePipelines
                                                                   order:self.livePipelineOrder];
    if (livePipeline) {
        self.lastLivePipeline = livePipeline;
        self.lastLiveEffectEpoch = params.effect_epoch;
    } else {
        [self warmPipelinesForParams:params];
        if (self.lastLivePipeline) {
            livePipeline = self.lastLivePipeline;
            effectiveEffectEpoch = self.lastLiveEffectEpoch;
        } else {
            livePipeline = [self compileAndStorePipelineWithFunctionName:@"xbx_fs"
                                                                  params:&params
                                                             pixelFormat:MTLPixelFormatBGRA8Unorm
                                                                     key:liveKey
                                                                   cache:self.livePipelines
                                                                   order:self.livePipelineOrder];
            if (livePipeline) {
                self.lastLivePipeline = livePipeline;
                self.lastLiveEffectEpoch = params.effect_epoch;
            }
        }
    }

    size_t srcW = CVPixelBufferGetWidthOfPlane(pixel, 0);
    size_t srcH = CVPixelBufferGetHeightOfPlane(pixel, 0);
    double origTargetMs = 0.0;

    // 1.5) Phase 4 固定前瞻帧生成（离屏单 CB Tier 1 双向光流 + 前导 G(A,B) 排程）
    if (params.fg_enabled != 0u) {
        double nowMs = xbx_mac_clock();
        XbxPresent curFact = candidate.fact;
        XbxDisplayClock dclock = [self snapshotDisplayClock];
        double refreshHz = (dclock.sample_count >= 3u && dclock.interval_ms > 0.0)
            ? (1000.0 / dclock.interval_ms)
            : (double)(dclock.maximum_hz > 0u ? dclock.maximum_hz : 60u);

        double rtpIntervalMs = 0.0;
        BOOL continuousRtp = NO;
        if (self.fgTimelinePrimed && curFact.format_epoch == self.fgLastFormatEpoch) {
            uint32_t ticks = curFact.rtp - self.fgLastRtp;
            if (ticks > 0u && ticks <= 45000u && (nowMs - self.fgLastArrivalMs) < 500.0) {
                rtpIntervalMs = (double)ticks / 90.0;
                continuousRtp = YES;
            }
        }
        if (continuousRtp) {
            if (self.fgSourceIntervalMs <= 0.0) {
                self.fgSourceIntervalMs = rtpIntervalMs;
            } else {
                self.fgSourceIntervalMs = self.fgSourceIntervalMs * 0.75 + rtpIntervalMs * 0.25;
            }
        }

        // 依据源节奏与屏幕刷新率识别 30->60 或 60->120 模式
        double slotMs = 0.0;
        if (self.fgSourceIntervalMs >= 26.0 && self.fgSourceIntervalMs <= 42.0 && refreshHz >= 58.0) {
            slotMs = 1000.0 / 60.0;
        } else if (self.fgSourceIntervalMs >= 13.0 && self.fgSourceIntervalMs <= 21.0 && refreshHz >= 115.0) {
            slotMs = 1000.0 / 120.0;
        }

        if (slotMs > 0.0) {
            uint32_t holdSlots = params.fg_hold_slots;
            if (holdSlots < 1u) holdSlots = 1u;
            if (holdSlots > 3u) holdSlots = 3u;
            double holdMs = (double)holdSlots * slotMs;
            double earliestMs = nowMs + 4.0;
            double latestMs = nowMs + holdMs + slotMs * 2.5;

            BOOL reanchored = NO;
            if (!continuousRtp || !self.fgTimelinePrimed) {
                origTargetMs = nowMs + holdMs;
                reanchored = YES;
            } else {
                double candidateTarget = self.fgLastTargetMs + rtpIntervalMs;
                if (candidateTarget < earliestMs || candidateTarget > latestMs) {
                    origTargetMs = nowMs + holdMs;
                    reanchored = YES;
                } else {
                    origTargetMs = candidateTarget;
                }
            }

            // 满足连续性、同格式、非治理 SourceOnly 降级且具备前帧 A 时，生成并排程 G(A,B)
            uint32_t workW = 0, workH = 0;
            BOOL canGen = !reanchored &&
                params.fg_degrade_level < 3u &&
                self.fgPrevFrame &&
                self.fgPrevFrame->pixel &&
                self.fgPrevFrame.fact.format_epoch == curFact.format_epoch &&
                xbx_resolve_fg_work_size((uint32_t)srcW, (uint32_t)srcH, params.fg_work_height, &workW, &workH);
            if (canGen) {
                if (![self hasAllFgComputePipelines]) {
                    [self warmPipelinesForParams:params];
                } else {
                    double genTargetMs = 0.5 * (self.fgLastTargetMs + origTargetMs);
                    if (genTargetMs > nowMs + 1.5 && genTargetMs < origTargetMs - 1.5) {
                        uint64_t totalBudget = params.sr_budget_bytes > 0 ? params.sr_budget_bytes : kXbxDefaultSrBudgetBytes;
                        uint64_t fgBudget = totalBudget > self.srPool.allocatedBytes ? (totalBudget - self.srPool.allocatedBytes) : 0;
                        id<MTLTexture> interpTex = [self dispatchFgSingleCbFrom:self.fgPrevFrame->pixel
                                                                             to:pixel
                                                                          workW:workW
                                                                          workH:workH
                                                                          phase:0.5f
                                                                    budgetBytes:fgBudget];
                        if (interpTex) {
                            [self presentRgbaTexture:interpTex
                                                srcW:srcW
                                                srcH:srcH
                                              params:&params
                                            baseFact:curFact
                                          workHeight:workH
                                            targetMs:genTargetMs];
                        }
                    }
                }
            }
            self.fgLastTargetMs = origTargetMs;
        } else {
            self.fgLastTargetMs = nowMs;
        }
        self.fgLastRtp = curFact.rtp;
        self.fgLastArrivalMs = nowMs;
        self.fgLastFormatEpoch = curFact.format_epoch;
        self.fgTimelinePrimed = YES;
    }

    // 2) Phase 3 离屏空间超分（严禁持有 Drawable 做预处理与超分）：仅在真实放大且预算内激活。
    CGSize layerSize = _metal.drawableSize;
    uint32_t dstW = (uint32_t)llround(layerSize.width);
    uint32_t dstH = (uint32_t)llround(layerSize.height);

    uint32_t srOutW = 0, srOutH = 0;
    BOOL wantsSr = xbx_resolve_sr_target((uint32_t)srcW, (uint32_t)srcH, dstW, dstH, &params, &srOutW, &srOutH);
    id<MTLTexture> preparedSrTex = nil;
    id<MTLRenderPipelineState> srPresentPipeline = nil;
    uint32_t srActiveBackend = 0u;

    if (!wantsSr) {
        if (self.srPool.allocatedBytes > 0) {
            [self.srPool releaseAll];
        }
    } else if (![self isSrInGpuBackoffForEpoch:params.effect_epoch]) {
        NSNumber *prepKey = @(xbx_sr_prep_pipeline_key(&params));
        NSNumber *presentKey = @(xbx_sr_present_pipeline_key(&params));
        id<MTLRenderPipelineState> srPrepPipeline = [self cachedPipelineForKey:prepKey
                                                                         cache:self.srPrepPipelines
                                                                         order:nil];
        srPresentPipeline = [self cachedPipelineForKey:presentKey
                                                 cache:self.srPresentPipelines
                                                 order:nil];
        if (!srPrepPipeline || !srPresentPipeline) {
            [self warmPipelinesForParams:params];
        } else {
            double prepStart = xbx_mac_clock();
            double prepBudget = self.srPrepareBudgetMs > 0.0 ? self.srPrepareBudgetMs : kXbxDefaultSrPrepareBudgetMs;
            uint64_t totalBudget = params.sr_budget_bytes > 0 ? params.sr_budget_bytes : kXbxDefaultSrBudgetBytes;
            uint64_t srBudget = totalBudget > self.fgPool.allocatedBytes ? (totalBudget - self.fgPool.allocatedBytes) : 0;
            BOOL poolOk = [self.srPool ensureForDevice:self.device
                                                  srcW:(uint32_t)srcW
                                                  srcH:(uint32_t)srcH
                                                  outW:srOutW
                                                  outH:srOutH
                                                srMode:params.sr_mode
                                           budgetBytes:srBudget];
            id<MTLComputePipelineState> fsr1Pipe = (poolOk && self.srPool.activeBackend == 2u)
                ? [self cachedFsr1Pipeline]
                : nil;
            if (poolOk && self.srPool.activeBackend == 2u && !fsr1Pipe) {
                [self warmPipelinesForParams:params];
                poolOk = NO;
            }
            if (poolOk) {
                NSUInteger idx = self.srPool.slotIndex % self.srPool.slotCount;
                self.srPool.slotIndex += 1;
                id<MTLTexture> inTex = self.srPool.inputTextures[idx];
                id<MTLTexture> outTex = self.srPool.outputTextures[idx];
                id<MTLCommandBuffer> prepBuf = [_commands commandBuffer];
                BOOL prepEncoded = prepBuf != nil && [self encodeNv12PassToTarget:inTex
                                                                            pixel:pixel
                                                                           params:&params
                                                                         pipeline:srPrepPipeline
                                                                          fitMode:2u
                                                                           buffer:prepBuf];
                BOOL upscaleEncoded = NO;
                if (prepEncoded) {
                    if (self.srPool.activeBackend == 1u && self.srPool.spatialScaler) {
                        self.srPool.spatialScaler.inputContentWidth = srcW;
                        self.srPool.spatialScaler.inputContentHeight = srcH;
                        self.srPool.spatialScaler.colorTexture = inTex;
                        self.srPool.spatialScaler.outputTexture = outTex;
                        [self.srPool.spatialScaler encodeToCommandBuffer:prepBuf];
                        upscaleEncoded = YES;
                    } else if (fsr1Pipe) {
                        upscaleEncoded = [self encodeFsr1UpscaleFrom:inTex
                                                                  to:outTex
                                                            pipeline:fsr1Pipe
                                                              buffer:prepBuf];
                    }
                }
                double prepElapsed = xbx_mac_clock() - prepStart;
                if (upscaleEncoded && prepElapsed <= prepBudget) {
                    __weak XbxMacSession *weakSelf = self;
                    [prepBuf addCompletedHandler:^(id<MTLCommandBuffer> done) {
                        if (done.status == MTLCommandBufferStatusCompleted &&
                            done.GPUEndTime > done.GPUStartTime) {
                            [weakSelf observeSrGpuDurationMs:(done.GPUEndTime - done.GPUStartTime) * 1000.0];
                        }
                    }];
                    [prepBuf commit];
                    preparedSrTex = outTex;
                    srActiveBackend = self.srPool.activeBackend;
                }
            }
        }
    }

    // 3) 短呈现阶段：仅在离屏准备就绪（或走单 Pass 直通）时才申请 Drawable。
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    id<MTLCommandBuffer> buffer = [_commands commandBuffer];
    if (!drawable || !buffer || (!preparedSrTex && !livePipeline)) {
        CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }

    BOOL encoded = NO;
    if (preparedSrTex && srPresentPipeline) {
        encoded = [self encodeSrPresentFrom:preparedSrTex
                                   toTarget:drawable.texture
                                       srcW:srcW
                                       srcH:srcH
                                     params:&params
                                   pipeline:srPresentPipeline
                                     buffer:buffer];
    } else {
        srActiveBackend = 0u;
        encoded = [self encodeNv12PassToTarget:drawable.texture
                                         pixel:pixel
                                        params:&params
                                      pipeline:livePipeline
                                       fitMode:params.fit_mode
                                        buffer:buffer];
    }

    // 固定前瞻开启时保留当前原帧供下一对 (A,B) 光流配对（最多额外持留 1 帧）。
    if (params.fg_enabled != 0u && encoded) {
        XbxCandidate *prevHolder = [XbxCandidate new];
        prevHolder.fact = candidate.fact;
        [prevHolder retainPixel:pixel];
        self.fgPrevFrame = prevHolder;
    }
    CVPixelBufferRelease(pixel);
    if (!encoded) {
        [self completeGpuFor:candidate status:-201];
        return;
    }

    uint64_t allocatedBytes = self.srPool.allocatedBytes + self.fgPool.allocatedBytes;
    double submittedAt = xbx_mac_clock();
    @synchronized (self) {
        XbxPresent fact = candidate.fact;
        fact.submit_count = ++_submitCount;
        fact.submitted = submittedAt;
        fact.effect_epoch = effectiveEffectEpoch;
        fact.sr_active = srActiveBackend;
        fact.allocated_texture_bytes = allocatedBytes;
        if (origTargetMs > 0.0) {
            fact.target = origTargetMs;
        }
        candidate.fact = fact;
    }

    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        NSArray<NSValue *> *ready = nil;
        @synchronized (self) {
            XbxPresent result = candidate.fact;
            if (result.status) return;
            result.presented = shown.presentedTime * 1000.0;
            if (result.presented <= 0) result.status = -203;
            candidate.fact = result;
            ready = [self drainReadyLocked];
        }
        [self emitReceipts:ready];
    }];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
        [self completeGpuFor:candidate status:done.status == MTLCommandBufferStatusError ? -204 : 0];
    }];

    if (params.fg_enabled != 0u && origTargetMs > submittedAt + 1.0 && origTargetMs < submittedAt + 120.0) {
        [buffer presentDrawable:drawable atTime:origTargetMs / 1000.0];
    } else {
        // 低延迟直通模式优先立即提交呈现，不等待音频锚也不受 DisplayLink 阻塞。
        [buffer presentDrawable:drawable];
    }
    [buffer commit];
}

- (int32_t)captureLatestFrame:(XbxCaptureOutput *)out {
    if (!out || self.stopped) return -1;
    CVPixelBufferRef pixel = NULL;
    XbxRenderParams params;
    @synchronized (self) {
        if (!lastDecodedPixel) return -2;
        pixel = CVPixelBufferRetain(lastDecodedPixel);
        params = renderParams;
    }
    // 截图按原始画面 1:1 比例导出，避免窗口黑边混入本地相册。
    params.fit_mode = 2u;

    __block int32_t rc = -3;
    dispatch_sync(_captureQueue, ^{
        @autoreleasepool {
            size_t width = CVPixelBufferGetWidth(pixel);
            size_t height = CVPixelBufferGetHeight(pixel);
            if (width < 1 || height < 1) return;

            NSNumber *key = @(xbx_live_pipeline_key(&params));
            // 锁外编译截图 PSO，避免阻塞解码或呈现。
            id<MTLRenderPipelineState> pipeline = [self compileAndStorePipelineWithFunctionName:@"xbx_fs"
                                                                                         params:&params
                                                                                    pixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                            key:key
                                                                                          cache:self.capturePipelines
                                                                                          order:nil];
            if (!pipeline) return;

            MTLTextureDescriptor *desc = [MTLTextureDescriptor
                texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                             width:width
                                            height:height
                                         mipmapped:NO];
            desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            desc.storageMode = MTLStorageModeShared;
            id<MTLTexture> tex = [self.device newTextureWithDescriptor:desc];
            id<MTLCommandBuffer> cmd = [self.captureCommands commandBuffer];
            if (!tex || !cmd) return;

            if (![self encodeNv12PassToTarget:tex
                                        pixel:pixel
                                       params:&params
                                     pipeline:pipeline
                                      fitMode:2u
                                       buffer:cmd]) {
                return;
            }
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) return;

            size_t bytesPerRow = width * 4;
            size_t totalBytes = bytesPerRow * height;
            uint8_t *rgba = (uint8_t *)malloc(totalBytes);
            if (!rgba) return;

            [tex getBytes:rgba
              bytesPerRow:bytesPerRow
               fromRegion:MTLRegionMake2D(0, 0, width, height)
              mipmapLevel:0];

            out->width = (uint32_t)width;
            out->height = (uint32_t)height;
            out->rgba = rgba;
            out->rgba_len = totalBytes;
            rc = 0;
        }
    });
    CVPixelBufferRelease(pixel);
    return rc;
}

@end

int32_t xbx_mac_update_config(void *session, const XbxRenderParams *params) {
    @autoreleasepool {
        XbxMacSession *p = (__bridge XbxMacSession *)session;
        return [p updateRenderParams:params];
    }
}

int32_t xbx_mac_capture(void *session, XbxCaptureOutput *out) {
    @autoreleasepool {
        XbxMacSession *p = (__bridge XbxMacSession *)session;
        return [p captureLatestFrame:out];
    }
}

void xbx_mac_capture_free(uint8_t *rgba) {
    if (rgba) free(rgba);
}
