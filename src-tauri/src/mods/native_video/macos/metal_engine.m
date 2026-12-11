#import "internal.h"
#include <math.h>
#include <stdlib.h>

static const uint32_t kWarmTagLive = 1u << 24;
static const uint32_t kWarmTagSrPrep = 2u << 24;
static const uint32_t kWarmTagSrPresent = 3u << 24;
static const uint32_t kWarmTagFsr1 = 4u << 24;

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

@implementation XbxMacSession

- (void)dealloc {
    [self stopDisplayClock];
    [self.srPool releaseAll];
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

- (void)warmPipelinesForParams:(XbxRenderParams)params {
    if (self.stopped || !self.psoWarmQueue) return;

    NSNumber *liveKey = @(xbx_live_pipeline_key(&params));
    NSNumber *liveTag = @(kWarmTagLive | liveKey.unsignedIntValue);
    BOOL needLive = NO;
    BOOL needSrPrep = NO;
    BOOL needSrPresent = NO;
    BOOL needFsr1 = NO;
    NSNumber *prepKey = @(xbx_sr_prep_pipeline_key(&params));
    NSNumber *prepTag = @(kWarmTagSrPrep | prepKey.unsignedIntValue);
    NSNumber *presentKey = @(xbx_sr_present_pipeline_key(&params));
    NSNumber *presentTag = @(kWarmTagSrPresent | presentKey.unsignedIntValue);
    NSNumber *fsr1Tag = @(kWarmTagFsr1);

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
    }

    if (!needLive && !needSrPrep && !needSrPresent && !needFsr1) {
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
            @synchronized (strongSelf.pipelineLock) {
                if (needLive) [strongSelf.warmingKeys removeObject:liveTag];
                if (needSrPrep) [strongSelf.warmingKeys removeObject:prepTag];
                if (needSrPresent) [strongSelf.warmingKeys removeObject:presentTag];
                if (needFsr1) [strongSelf.warmingKeys removeObject:fsr1Tag];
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
    if (_renderQueued || _inFlight.count >= kXbxMaxFramesInFlight || !_latest || self.stopped) return;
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
        if (_latest) ++_replacedCount;
        candidate.fact = fact;
        _latest = candidate;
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

- (void)render {
    XbxCandidate *candidate = nil;
    CVPixelBufferRef pixel = NULL;
    XbxRenderParams params;
    @synchronized (self) {
        _renderQueued = NO;
        if (self.stopped || !_latest) return;
        candidate = _latest;
        _latest = nil;
        pixel = candidate->pixel ? CVPixelBufferRetain(candidate->pixel) : NULL;
        params = renderParams;
        XbxPresent fact = candidate.fact;
        fact.replaced_count = _replacedCount;
        fact.effect_epoch = params.effect_epoch;
        candidate.fact = fact;
        [_inFlight addObject:candidate];
    }
    if (!pixel || self.stopped || !textureCache) {
        if (pixel) CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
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
            // 仅会话极早首帧在锁外同步编译，确保 VideoToolbox offer 永不阻塞。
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

    // 2) Phase 3 离屏空间超分（严禁持有 Drawable 做预处理与超分）：仅在真实放大且预算内激活。
    size_t srcW = CVPixelBufferGetWidthOfPlane(pixel, 0);
    size_t srcH = CVPixelBufferGetHeightOfPlane(pixel, 0);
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
            BOOL poolOk = [self.srPool ensureForDevice:self.device
                                                  srcW:(uint32_t)srcW
                                                  srcH:(uint32_t)srcH
                                                  outW:srOutW
                                                  outH:srOutH
                                                srMode:params.sr_mode
                                           budgetBytes:params.sr_budget_bytes];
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
    CVPixelBufferRelease(pixel);
    if (!encoded) {
        [self completeGpuFor:candidate status:-201];
        return;
    }

    uint64_t allocatedBytes = self.srPool.allocatedBytes;
    double submittedAt = xbx_mac_clock();
    @synchronized (self) {
        XbxPresent fact = candidate.fact;
        fact.submit_count = ++_submitCount;
        fact.submitted = submittedAt;
        fact.effect_epoch = effectiveEffectEpoch;
        fact.sr_active = srActiveBackend;
        fact.allocated_texture_bytes = allocatedBytes;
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

    // 低延迟直通模式优先立即提交呈现，不等待音频锚也不受 DisplayLink 阻塞。
    [buffer presentDrawable:drawable];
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
