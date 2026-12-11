#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#import "macos.h"

double xbx_mac_clock(void) { return CACurrentMediaTime() * 1000.0; }

static NSString *const kNv12ShaderSource = @"\
#include <metal_stdlib>\n\
using namespace metal;\n\
struct VertexOut { float4 pos [[position]]; float2 uv; };\n\
struct ScaleUniform { float2 scale; };\n\
struct ColorUniform { float3 rCoeff; float3 gCoeff; float3 bCoeff; float3 offset; };\n\
vertex VertexOut xbx_vs(uint vid [[vertex_id]], constant ScaleUniform &u [[buffer(0)]]) {\n\
    constexpr float2 pos[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };\n\
    constexpr float2 uv[4]  = { float2(0, 1),   float2(1, 1),  float2(0, 0),  float2(1, 0) };\n\
    VertexOut o;\n\
    o.pos = float4(pos[vid] * u.scale, 0.0, 1.0);\n\
    o.uv = uv[vid];\n\
    return o;\n\
}\n\
fragment float4 xbx_fs(VertexOut in [[stage_in]],\n\
                       texture2d<float> yTex [[texture(0)]],\n\
                       texture2d<float> uvTex [[texture(1)]],\n\
                       constant ColorUniform &c [[buffer(0)]]) {\n\
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);\n\
    float y = yTex.sample(s, in.uv).r;\n\
    float2 uv = uvTex.sample(s, in.uv).rg;\n\
    float3 yuv = float3(y, uv.x, uv.y) - c.offset;\n\
    float3 rgb = float3(dot(c.rCoeff, yuv), dot(c.gCoeff, yuv), dot(c.bCoeff, yuv));\n\
    return float4(saturate(rgb), 1.0);\n\
}\n";

typedef struct {
    float scale[2];
} XbxScaleUniform;

typedef struct {
    float rCoeff[4];
    float gCoeff[4];
    float bCoeff[4];
    float offset[4];
} XbxColorUniform;

static XbxColorUniform xbx_color_uniform_for(CVPixelBufferRef pixel) {
    OSType fmt = CVPixelBufferGetPixelFormatType(pixel);
    BOOL fullRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
    CFTypeRef matrix = CVBufferCopyAttachment(pixel, kCVImageBufferYCbCrMatrixKey, NULL);
    BOOL bt601 = (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4));
    if (matrix) CFRelease(matrix);

    const float yOff = fullRange ? 0.0f : (16.0f / 255.0f);
    const float uvOff = 128.0f / 255.0f;
    if (bt601) {
        if (fullRange) {
            return (XbxColorUniform){
                {1.0f, 0.0f, 1.4020000f, 0.0f},
                {1.0f, -0.3441363f, -0.7141363f, 0.0f},
                {1.0f, 1.7720000f, 0.0f, 0.0f},
                {yOff, uvOff, uvOff, 0.0f},
            };
        }
        return (XbxColorUniform){
            {1.1643836f, 0.0f, 1.5960268f, 0.0f},
            {1.1643836f, -0.3917623f, -0.8129676f, 0.0f},
            {1.1643836f, 2.0172321f, 0.0f, 0.0f},
            {yOff, uvOff, uvOff, 0.0f},
        };
    }
    if (fullRange) {
        return (XbxColorUniform){
            {1.0f, 0.0f, 1.5748000f, 0.0f},
            {1.0f, -0.1873243f, -0.4681243f, 0.0f},
            {1.0f, 1.8556000f, 0.0f, 0.0f},
            {yOff, uvOff, uvOff, 0.0f},
        };
    }
    return (XbxColorUniform){
        {1.1643836f, 0.0f, 1.7927411f, 0.0f},
        {1.1643836f, -0.2132486f, -0.5329093f, 0.0f},
        {1.1643836f, 2.1124018f, 0.0f, 0.0f},
        {yOff, uvOff, uvOff, 0.0f},
    };
}

@interface XbxMetalView : NSView
@end
@implementation XbxMetalView
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (void)resizeDrawable {
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    if (!layer) return;
    NSSize size = [self convertSizeToBacking:self.bounds.size];
    layer.contentsScale = self.window.backingScaleFactor ?: 1;
    layer.drawableSize = CGSizeMake(MAX(1, size.width), MAX(1, size.height));
}
- (void)layout { [super layout]; [self resizeDrawable]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self resizeDrawable]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self resizeDrawable]; }
@end

@interface XbxCandidate : NSObject {
@public
    CVPixelBufferRef pixel;
}
@property(nonatomic) XbxPresent fact;
@property(nonatomic) BOOL gpuCompleted;
- (void)retainPixel:(CVPixelBufferRef)buffer;
- (void)releasePixel;
@end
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

static char surfaceOwner;
static const NSUInteger maxFramesInFlight = 2;
@interface XbxMacSession : NSObject {
@public
    VTDecompressionSessionRef decoder;
    CMVideoFormatDescriptionRef format;
    CVMetalTextureCacheRef textureCache;
    const void *context;
    XbxReceipt receipt;
    XbxRelease releaseContext;
}
@property(nonatomic, weak) WKWebView *web;
@property(nonatomic, strong) XbxMetalView *surface;
@property(nonatomic, strong) CAMetalLayer *metal;
@property(nonatomic, strong) id<MTLCommandQueue> commands;
@property(nonatomic, strong) id<MTLRenderPipelineState> pipeline;
@property(nonatomic, strong) dispatch_queue_t renderQueue;
@property(nonatomic, strong) XbxCandidate *latest;
@property(nonatomic, strong) NSMutableArray<XbxCandidate *> *inFlight;
@property(nonatomic, strong) NSData *sps;
@property(nonatomic, strong) NSData *pps;
@property(nonatomic, strong) NSColor *oldColor;
@property(nonatomic, strong) NSNumber *oldDraws;
@property(atomic) BOOL stopped;
@property(nonatomic) BOOL renderQueued;
@property(nonatomic) uint32_t decodedCount, replacedCount, submitCount;
@end

@implementation XbxMacSession
- (void)dealloc {
    if (decoder) { VTDecompressionSessionInvalidate(decoder); CFRelease(decoder); }
    if (format) CFRelease(format);
    if (textureCache) CFRelease(textureCache);
    if (releaseContext) releaseContext(context);
}
- (OSStatus)configureSPS:(NSData *)sps pps:(NSData *)pps {
    if (decoder && [self.sps isEqual:sps] && [self.pps isEqual:pps]) return noErr;
    const uint8_t *sets[] = { sps.bytes, pps.bytes };
    const size_t sizes[] = { sps.length, pps.length };
    CMVideoFormatDescriptionRef next = NULL;
    OSStatus status = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &next);
    if (status) return status;
    CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(next);
    if (dims.width < 1 || dims.height < 1 || dims.width > 8192 || dims.height > 4320) {
        CFRelease(next); return kVTVideoDecoderUnsupportedDataFormatErr;
    }
    NSDictionary *spec = @{(__bridge id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
    NSDictionary *attrs = @{
        (__bridge id)kCVPixelBufferPixelFormatTypeKey: @[@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)],
        (__bridge id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (__bridge id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    VTDecompressionSessionRef nextDecoder = NULL;
    status = VTDecompressionSessionCreate(NULL, next, (__bridge CFDictionaryRef)spec,
        (__bridge CFDictionaryRef)attrs, NULL, &nextDecoder);
    if (status) { CFRelease(next); return status; }
    VTSessionSetProperty(nextDecoder, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
    if (decoder) { VTDecompressionSessionInvalidate(decoder); CFRelease(decoder); }
    if (format) CFRelease(format);
    decoder = nextDecoder; format = next;
    self.sps = sps; self.pps = pps;
    return noErr;
}
- (void)scheduleLocked {
    if (_renderQueued || _inFlight.count >= maxFramesInFlight || !_latest || self.stopped) return;
    _renderQueued = YES;
    dispatch_async(_renderQueue, ^{ @autoreleasepool { [self render]; } });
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
        fact.decoded_count = ++_decodedCount;
        if (_latest) ++_replacedCount;
        candidate.fact = fact;
        _latest = candidate;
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
    // 保留此入口兼容离屏回执顺序冒烟测试；生产回调路径统一使用 drainReadyLocked + 锁外 emitReceipts。
    NSArray<NSValue *> *ready = [self drainReadyLocked];
    [self emitReceipts:ready];
}
- (void)completeGpuFor:(XbxCandidate *)candidate status:(int32_t)status {
    NSArray<NSValue *> *ready = nil;
    @synchronized (self) {
        [candidate releasePixel];
        candidate.gpuCompleted = YES;
        if (status) {
            XbxPresent fact = candidate.fact;
            fact.status = status;
            candidate.fact = fact;
        }
        ready = [self drainReadyLocked];
    }
    [self emitReceipts:ready];
}
- (void)render {
    XbxCandidate *candidate;
    CVPixelBufferRef pixel = NULL;
    @synchronized (self) {
        _renderQueued = NO;
        if (self.stopped || !_latest) return;
        candidate = _latest; _latest = nil;
        pixel = candidate->pixel ? CVPixelBufferRetain(candidate->pixel) : NULL;
        XbxPresent fact = candidate.fact;
        fact.replaced_count = _replacedCount;
        candidate.fact = fact;
        [_inFlight addObject:candidate];
    }
    if (!pixel || self.stopped) {
        if (pixel) CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    id<MTLCommandBuffer> buffer = [_commands commandBuffer];
    if (!drawable || !buffer || !_pipeline || !textureCache) {
        CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }
    size_t yWidth = CVPixelBufferGetWidthOfPlane(pixel, 0);
    size_t yHeight = CVPixelBufferGetHeightOfPlane(pixel, 0);
    size_t uvWidth = CVPixelBufferGetWidthOfPlane(pixel, 1);
    size_t uvHeight = CVPixelBufferGetHeightOfPlane(pixel, 1);
    if (yWidth < 1 || yHeight < 1 || uvWidth < 1 || uvHeight < 1) {
        CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-201];
        return;
    }
    CVMetalTextureRef yRef = NULL, uvRef = NULL;
    CVReturn yErr = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, pixel,
        NULL, MTLPixelFormatR8Unorm, yWidth, yHeight, 0, &yRef);
    CVReturn uvErr = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, pixel,
        NULL, MTLPixelFormatRG8Unorm, uvWidth, uvHeight, 1, &uvRef);
    id<MTLTexture> yTex = yRef ? CVMetalTextureGetTexture(yRef) : nil;
    id<MTLTexture> uvTex = uvRef ? CVMetalTextureGetTexture(uvRef) : nil;
    if (yErr || uvErr || !yTex || !uvTex) {
        if (yRef) CFRelease(yRef);
        if (uvRef) CFRelease(uvRef);
        CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }

    id<MTLTexture> targetTex = drawable.texture;
    double srcAspect = (double)yWidth / (double)yHeight;
    double dstAspect = (double)MAX(1ul, targetTex.width) / (double)MAX(1ul, targetTex.height);
    XbxScaleUniform scaleUniform = {
        { dstAspect > srcAspect ? (float)(srcAspect / dstAspect) : 1.0f,
          dstAspect > srcAspect ? 1.0f : (float)(dstAspect / srcAspect) }
    };
    XbxColorUniform colorUniform = xbx_color_uniform_for(pixel);

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = targetTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
    id<MTLRenderCommandEncoder> enc = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) {
        CFRelease(yRef); CFRelease(uvRef); CVPixelBufferRelease(pixel);
        [self completeGpuFor:candidate status:-202];
        return;
    }
    [enc setRenderPipelineState:_pipeline];
    [enc setVertexBytes:&scaleUniform length:sizeof(scaleUniform) atIndex:0];
    [enc setFragmentTexture:yTex atIndex:0];
    [enc setFragmentTexture:uvTex atIndex:1];
    [enc setFragmentBytes:&colorUniform length:sizeof(colorUniform) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    CFRelease(yRef);
    CFRelease(uvRef);
    CVPixelBufferRelease(pixel);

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
    // 低延迟远程游戏场景优先立即提交呈现，避免音频锚额外推迟上屏导致在途名额占满与长尾掉帧。
    [buffer presentDrawable:drawable];
    [buffer commit];
}
@end

void *xbx_mac_open(void *webview, const void *context, XbxReceipt receipt, XbxRelease release) {
    WKWebView *web = (__bridge WKWebView *)webview;
    NSView *parent = web.superview;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!NSThread.isMainThread || !parent || !device) return NULL;
    XbxMacSession *p = [XbxMacSession new];
    p.web = web;
    p.commands = [device newCommandQueue];
    if (!p.commands) return NULL;
    NSError *shaderErr = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:kNv12ShaderSource options:nil error:&shaderErr];
    id<MTLFunction> vs = [lib newFunctionWithName:@"xbx_vs"];
    id<MTLFunction> fs = [lib newFunctionWithName:@"xbx_fs"];
    if (!lib || !vs || !fs) return NULL;
    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = vs;
    desc.fragmentFunction = fs;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    p.pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&shaderErr];
    if (!p.pipeline) return NULL;
    if (CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, device, NULL, &p->textureCache) != kCVReturnSuccess) {
        return NULL;
    }

    p.surface = [[XbxMetalView alloc] initWithFrame:web.frame];
    p.surface.wantsLayer = YES;
    p.metal = (CAMetalLayer *)p.surface.layer;
    p.metal.device = device;
    p.metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    p.metal.framebufferOnly = YES;
    // 一个 drawable 可由合成器持有，另外两个可服务相邻的原帧。
    p.metal.maximumDrawableCount = maxFramesInFlight + 1;
    p.metal.displaySyncEnabled = YES;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
    if (cs) {
        p.metal.colorspace = cs;
        CGColorSpaceRelease(cs);
    } else {
        p.metal.colorspace = NSColorSpace.sRGBColorSpace.CGColorSpace;
    }
    p.renderQueue = dispatch_queue_create("xbxrc.hybrid.metal", DISPATCH_QUEUE_SERIAL);
    p.inFlight = [NSMutableArray arrayWithCapacity:maxFramesInFlight];

    XbxMacSession *previous = objc_getAssociatedObject(web, &surfaceOwner);
    NSNumber *savedDraws = nil;
    NSColor *savedColor = nil;
    // 开发版沿用 WKWebView 的 drawsBackground 开关，结束后恢复原值；异常时回滚。
    @try {
        savedDraws = previous ? previous.oldDraws : [web valueForKey:@"drawsBackground"];
        savedColor = previous ? previous.oldColor : web.underPageBackgroundColor;
        p.oldDraws = savedDraws;
        p.oldColor = savedColor;
        [web setValue:@NO forKey:@"drawsBackground"];
        web.underPageBackgroundColor = NSColor.clearColor;
    } @catch (NSException *exception) {
        if (savedDraws) { @try { [web setValue:savedDraws forKey:@"drawsBackground"]; } @catch (NSException *ignored) {} }
        if (savedColor) web.underPageBackgroundColor = savedColor;
        return NULL;
    }
    objc_setAssociatedObject(web, &surfaceOwner, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [parent addSubview:p.surface positioned:NSWindowBelow relativeTo:web];
    p.surface.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [p.surface.leadingAnchor constraintEqualToAnchor:web.leadingAnchor],
        [p.surface.trailingAnchor constraintEqualToAnchor:web.trailingAnchor],
        [p.surface.topAnchor constraintEqualToAnchor:web.topAnchor],
        [p.surface.bottomAnchor constraintEqualToAnchor:web.bottomAnchor],
    ]];
    [p.surface resizeDrawable];
    p->context = context; p->receipt = receipt; p->releaseContext = release;
    return (__bridge_retained void *)p;
}

int32_t xbx_mac_frame(void *session, const uint8_t *data, size_t size, const XbxPresent *info, uint32_t key) {
    @autoreleasepool {
        XbxMacSession *p = (__bridge XbxMacSession *)session;
        if (p.stopped) return kVTInvalidSessionErr;
        size_t offset = 0;
        NSData *sps = nil, *pps = nil;
        BOOL idr = NO;
        while (offset < size) {
            if (size - offset < 5) return kVTVideoDecoderBadDataErr;
            uint32_t length; memcpy(&length, data + offset, 4); length = ntohl(length);
            offset += 4;
            if (length < 1 || length > size - offset) return kVTVideoDecoderBadDataErr;
            uint8_t type = data[offset] & 31;
            if (type == 7 || type == 8) {
                NSData *set = [NSData dataWithBytes:data + offset length:length];
                if (type == 7) sps = set; else pps = set;
            }
            idr |= type == 5;
            offset += length;
        }
        if (key) {
            if (!idr || !sps || !pps) return kVTVideoDecoderBadDataErr;
            OSStatus status = [p configureSPS:sps pps:pps];
            if (status) return status;
        } else if (sps && pps) {
            OSStatus status = [p configureSPS:sps pps:pps];
            if (status) return status;
        }
        if (!p->decoder) return kVTInvalidSessionErr;
        // 复制压缩帧到独立 CMBlockBuffer，彻底避免潜在重排/异步引用造成的悬垂指针。
        CMBlockBufferRef block = NULL;
        OSStatus status = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, size,
            kCFAllocatorDefault, NULL, 0, size, 0, &block);
        if (status) return status;
        status = CMBlockBufferReplaceDataBytes(data, block, 0, size);
        if (status) { CFRelease(block); return status; }
        CMSampleBufferRef sample = NULL;
        status = CMSampleBufferCreateReady(NULL, block, p->format, 1, 0, NULL, 1, &size, &sample);
        CFRelease(block);
        if (status) return status;
        XbxPresent input = *info;
        input.decode_start = xbx_mac_clock();
        __block OSStatus outputStatus = noErr;
        status = VTDecompressionSessionDecodeFrameWithOutputHandler(p->decoder, sample, 0, NULL,
            ^(OSStatus result, VTDecodeInfoFlags flags, CVImageBufferRef pixel, CMTime pts, CMTime duration) {
                (void)pts; (void)duration;
                if (result || !pixel || (flags & kVTDecodeInfo_FrameDropped)) {
                    outputStatus = result ?: kVTVideoDecoderBadDataErr; return;
                }
                XbxPresent output = input;
                output.decoded = xbx_mac_clock();
                output.width = (uint32_t)CVPixelBufferGetWidth(pixel);
                output.height = (uint32_t)CVPixelBufferGetHeight(pixel);
                [p offer:pixel fact:output];
            });
        CFRelease(sample);
        if (status || outputStatus) {
            VTDecompressionSessionInvalidate(p->decoder);
            CFRelease(p->decoder);
            p->decoder = NULL;
        }
        return status ?: outputStatus;
    }
}

void xbx_mac_close(void *session) {
    XbxMacSession *p = (__bridge_transfer XbxMacSession *)session;
    p.stopped = YES;
    @synchronized (p) {
        p.latest = nil;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [p.surface removeFromSuperview];
        WKWebView *web = p.web;
        if (web && objc_getAssociatedObject(web, &surfaceOwner) == p) {
            [web setValue:p.oldDraws forKey:@"drawsBackground"];
            web.underPageBackgroundColor = p.oldColor;
            objc_setAssociatedObject(web, &surfaceOwner, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    });
}
