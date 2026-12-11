#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <CoreImage/CoreImage.h>
#import <VideoToolbox/VideoToolbox.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#import "macos.h"

double xbx_mac_clock(void) { return CACurrentMediaTime() * 1000.0; }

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
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self resizeDrawable]; }
@end

@interface XbxCandidate : NSObject
@property(nonatomic, strong) CIImage *image;
@property(nonatomic) XbxPresent fact;
@property(nonatomic) BOOL gpuCompleted;
@end
@implementation XbxCandidate
@end

static char surfaceOwner;
static const NSUInteger maxFramesInFlight = 2;
@interface XbxMacSession : NSObject {
@public
    VTDecompressionSessionRef decoder;
    CMVideoFormatDescriptionRef format;
    const void *context;
    XbxReceipt receipt;
    XbxRelease releaseContext;
}
@property(nonatomic, weak) WKWebView *web;
@property(nonatomic, strong) XbxMetalView *surface;
@property(nonatomic, strong) CAMetalLayer *metal;
@property(nonatomic, strong) CIContext *ci;
@property(nonatomic, strong) id<MTLCommandQueue> commands;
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
    XbxCandidate *candidate = [XbxCandidate new];
    candidate.image = [CIImage imageWithCVPixelBuffer:pixel];
    if (!candidate.image) { fact.status = -201; receipt(context, &fact); return; }
    @synchronized (self) {
        if (self.stopped) return;
        fact.decoded_count = ++_decodedCount;
        if (_latest) ++_replacedCount;
        candidate.fact = fact;
        _latest = candidate;
        [self scheduleLocked];
    }
}
- (void)retireReadyLocked {
    // GPU 完成和系统呈现分别回调。按提交顺序交付，保证前端收到每个有效原帧的反馈。
    XbxCandidate *first;
    while ((first = _inFlight.firstObject) && first.gpuCompleted) {
        XbxPresent fact = first.fact;
        if (!fact.status && fact.presented <= 0) break;
        [_inFlight removeObjectAtIndex:0];
        if (!self.stopped) receipt(context, &fact);
    }
    [self scheduleLocked];
}
- (void)completeGpuFor:(XbxCandidate *)candidate status:(int32_t)status {
    @synchronized (self) {
        candidate.image = nil;
        candidate.gpuCompleted = YES;
        if (status) {
            XbxPresent fact = candidate.fact;
            fact.status = status;
            candidate.fact = fact;
        }
        [self retireReadyLocked];
    }
}
- (void)render {
    XbxCandidate *candidate;
    XbxPresent fact;
    @synchronized (self) {
        _renderQueued = NO;
        if (self.stopped || !_latest) return;
        candidate = _latest; _latest = nil;
        [_inFlight addObject:candidate];
        fact = candidate.fact; fact.replaced_count = _replacedCount;
    }
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    id<MTLCommandBuffer> buffer = [_commands commandBuffer];
    if (!drawable || !buffer) { [self completeGpuFor:candidate status:-202]; return; }
    id<MTLTexture> texture = drawable.texture;
    CGRect bounds = CGRectMake(0, 0, texture.width, texture.height);
    CGRect extent = candidate.image.extent;
    CGFloat scale = MIN(bounds.size.width / extent.size.width, bounds.size.height / extent.size.height);
    CGAffineTransform transform = CGAffineTransformMake(scale, 0, 0, scale,
        (bounds.size.width - extent.size.width * scale) / 2 - extent.origin.x * scale,
        (bounds.size.height - extent.size.height * scale) / 2 - extent.origin.y * scale);
    CIImage *fit = [candidate.image imageByApplyingTransform:transform];
    CIImage *black = [[CIImage imageWithColor:CIColor.blackColor] imageByCroppingToRect:bounds];
    [_ci render:[fit imageByCompositingOverImage:black] toMTLTexture:texture
        commandBuffer:buffer bounds:bounds colorSpace:_metal.colorspace];
    fact.submit_count = ++_submitCount;
    fact.submitted = xbx_mac_clock();
    candidate.fact = fact;
    // 音频给出的远期目标最多额外等待一个 60 Hz 周期。
    double deadline = MIN(fact.target, fact.submitted + 1000.0 / 60);
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        @synchronized (self) {
            XbxPresent result = candidate.fact;
            if (result.status) return;
            result.presented = shown.presentedTime * 1000;
            if (result.presented <= 0) result.status = -203;
            candidate.fact = result;
            [self retireReadyLocked];
        }
    }];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
        [self completeGpuFor:candidate status:done.status == MTLCommandBufferStatusError ? -204 : 0];
    }];
    if (deadline > fact.submitted) [buffer presentDrawable:drawable atTime:deadline / 1000.0];
    else [buffer presentDrawable:drawable];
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
    p.ci = [CIContext contextWithMTLCommandQueue:p.commands options:@{kCIContextCacheIntermediates:@NO}];
    if (!p.ci) return NULL;
    p.surface = [[XbxMetalView alloc] initWithFrame:web.frame];
    p.surface.wantsLayer = YES;
    p.metal = (CAMetalLayer *)p.surface.layer;
    p.metal.device = device;
    p.metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    p.metal.framebufferOnly = NO;
    // 一个 drawable 可由合成器持有，另外两个可服务相邻的原帧。
    p.metal.maximumDrawableCount = maxFramesInFlight + 1;
    p.metal.displaySyncEnabled = YES;
    p.metal.colorspace = NSColorSpace.sRGBColorSpace.CGColorSpace;
    p.renderQueue = dispatch_queue_create("xbxrc.hybrid.metal", DISPATCH_QUEUE_SERIAL);
    p.inFlight = [NSMutableArray arrayWithCapacity:maxFramesInFlight];
    XbxMacSession *previous = objc_getAssociatedObject(web, &surfaceOwner);
    // 开发版沿用 WKWebView 的 drawsBackground 开关，结束后恢复原值。
    @try {
        p.oldDraws = previous ? previous.oldDraws : [web valueForKey:@"drawsBackground"];
        p.oldColor = previous ? previous.oldColor : web.underPageBackgroundColor;
        [web setValue:@NO forKey:@"drawsBackground"];
    } @catch (NSException *exception) { return NULL; }
    web.underPageBackgroundColor = NSColor.clearColor;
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
            if (key && (type == 7 || type == 8)) {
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
        }
        if (!p->decoder) return kVTInvalidSessionErr;
        // flags=0 要求在调用返回前完成解码，借用 IPC 缓冲只跨越这次调用。
        CMBlockBufferRef block = NULL;
        OSStatus status = CMBlockBufferCreateWithMemoryBlock(NULL, (void *)data, size,
            kCFAllocatorNull, NULL, 0, size, 0, &block);
        if (status) return status;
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
