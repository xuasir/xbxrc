#import "internal.h"
#include <stdlib.h>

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

@implementation XbxMacSession

- (void)dealloc {
    [self stopDisplayClock];
    if (decoder) {
        VTDecompressionSessionInvalidate(decoder);
        CFRelease(decoder);
    }
    if (format) CFRelease(format);
    if (textureCache) CFRelease(textureCache);
    if (lastDecodedPixel) CFRelease(lastDecodedPixel);
    if (releaseContext) releaseContext(context);
}

static uint32_t xbx_pipeline_key(const XbxRenderParams *params) {
    return (params->flags & 0x7u) | ((params->sharpen_mode & 0x3u) << 4);
}

- (id<MTLRenderPipelineState>)pipelineForParams:(const XbxRenderParams *)params
                                    pixelFormat:(MTLPixelFormat)pixelFormat
                                          cache:(NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *)cache
                                          order:(NSMutableArray<NSNumber *> *)order {
    NSNumber *key = @(xbx_pipeline_key(params));
    id<MTLRenderPipelineState> existing = cache[key];
    if (existing) {
        if (order) {
            [order removeObject:key];
            [order addObject:key];
        }
        return existing;
    }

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
    id<MTLFunction> fs = [self.shaderLibrary newFunctionWithName:@"xbx_fs"
                                                  constantValues:constants
                                                           error:&err];
    if (!fs) return nil;

    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = self.vertexFunction;
    desc.fragmentFunction = fs;
    desc.colorAttachments[0].pixelFormat = pixelFormat;
    id<MTLRenderPipelineState> pso = [self.device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!pso) return nil;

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

- (int32_t)updateRenderParams:(const XbxRenderParams *)params {
    if (!params || self.stopped) return -1;
    @synchronized (self) {
        renderParams = *params;
    }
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

- (BOOL)encodeSinglePassToTarget:(id<MTLTexture>)targetTex
                           pixel:(CVPixelBufferRef)pixel
                          params:(const XbxRenderParams *)params
                        pipeline:(id<MTLRenderPipelineState>)pipeline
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
        yWidth, yHeight, targetTex.width, targetTex.height, params->fit_mode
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
    if (!pixel || self.stopped) {
        if (pixel) CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }

    id<MTLRenderPipelineState> pipeline = nil;
    @synchronized (self) {
        pipeline = [self pipelineForParams:&params
                               pixelFormat:MTLPixelFormatBGRA8Unorm
                                     cache:self.livePipelines
                                     order:self.livePipelineOrder];
    }
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    id<MTLCommandBuffer> buffer = [_commands commandBuffer];
    if (!drawable || !buffer || !pipeline || !textureCache) {
        CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }

    BOOL encoded = [self encodeSinglePassToTarget:drawable.texture
                                            pixel:pixel
                                           params:&params
                                         pipeline:pipeline
                                           buffer:buffer];
    CVPixelBufferRelease(pixel);
    if (!encoded) {
        [self completeGpuFor:candidate status:-201];
        return;
    }

    double submittedAt = xbx_mac_clock();
    @synchronized (self) {
        XbxPresent fact = candidate.fact;
        fact.submit_count = ++_submitCount;
        fact.submitted = submittedAt;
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

            id<MTLRenderPipelineState> pipeline = nil;
            @synchronized (self) {
                pipeline = [self pipelineForParams:&params
                                       pixelFormat:MTLPixelFormatRGBA8Unorm
                                             cache:self.capturePipelines
                                             order:nil];
            }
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

            if (![self encodeSinglePassToTarget:tex pixel:pixel params:&params pipeline:pipeline buffer:cmd]) {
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
