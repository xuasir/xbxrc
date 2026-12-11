#pragma once
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <os/lock.h>
#import "macos.h"

static const NSUInteger kXbxMaxFramesInFlight = 2;
static const NSUInteger kXbxMaxCachedPipelines = 8;

typedef struct {
    float scale[2];
} XbxScaleUniform;

typedef struct {
    float yuvRow0[4];
    float yuvRow1[4];
    float yuvRow2[4];
    float yuvOffset[4];
    float colorRow0[4];
    float colorRow1[4];
    float colorRow2[4];
    float colorOffset[4];
    float texelSize[2];
    float sharpenStrength;
    float _pad;
} XbxFragmentUniform;

@interface XbxMetalView : NSView
@property(nonatomic, copy) void (^onDisplayClockReset)(uint32_t maxHz);
- (void)resizeDrawable;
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

@interface XbxMacSession : NSObject {
@public
    VTDecompressionSessionRef decoder;
    CMVideoFormatDescriptionRef format;
    CVMetalTextureCacheRef textureCache;
    CVDisplayLinkRef displayLink;
    os_unfair_lock clockLock;
    XbxDisplayClock displayClock;
    CVPixelBufferRef lastDecodedPixel;
    XbxRenderParams renderParams;
    const void *context;
    XbxReceipt receipt;
    XbxRelease releaseContext;
}
@property(nonatomic, weak) WKWebView *web;
@property(nonatomic, strong) XbxMetalView *surface;
@property(nonatomic, strong) CAMetalLayer *metal;
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, strong) id<MTLCommandQueue> commands;
@property(nonatomic, strong) id<MTLCommandQueue> captureCommands;
@property(nonatomic, strong) id<MTLLibrary> shaderLibrary;
@property(nonatomic, strong) id<MTLFunction> vertexFunction;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *livePipelines;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *livePipelineOrder;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *capturePipelines;
@property(nonatomic, strong) dispatch_queue_t renderQueue;
@property(nonatomic, strong) dispatch_queue_t captureQueue;
@property(nonatomic, strong) XbxCandidate *latest;
@property(nonatomic, strong) NSMutableArray<XbxCandidate *> *inFlight;
@property(nonatomic, strong) NSData *sps;
@property(nonatomic, strong) NSData *pps;
@property(nonatomic, strong) NSColor *oldColor;
@property(nonatomic, strong) NSNumber *oldDraws;
@property(atomic) BOOL stopped;
@property(nonatomic) BOOL renderQueued;
@property(nonatomic) BOOL overlayVisible;
@property(nonatomic) uint32_t decodedCount, replacedCount, submitCount;
@property(nonatomic) uint32_t formatEpoch, lastWidth, lastHeight;

// metal_engine.m
- (void)offer:(CVPixelBufferRef)pixel fact:(XbxPresent)fact;
- (void)scheduleLocked;
- (NSArray<NSValue *> *)drainReadyLocked;
- (void)emitReceipts:(NSArray<NSValue *> *)ready;
- (void)retireReadyLocked;
- (void)completeGpuFor:(XbxCandidate *)candidate status:(int32_t)status;
- (int32_t)updateRenderParams:(const XbxRenderParams *)params;
- (int32_t)captureLatestFrame:(XbxCaptureOutput *)out;
- (void)render;
@end

@interface XbxMacSession (DecoderVT)
- (OSStatus)configureSPS:(NSData *)sps pps:(NSData *)pps;
- (int32_t)decodeAccessUnit:(const uint8_t *)data size:(size_t)size info:(const XbxPresent *)info key:(uint32_t)key;
@end

@interface XbxMacSession (SurfaceHost)
- (void)startDisplayClock;
- (void)stopDisplayClock;
- (void)observeDisplayTickAtMs:(double)tsMs nextMs:(double)nextMs maxHz:(uint32_t)maxHz;
- (XbxDisplayClock)snapshotDisplayClock;
- (void)bumpDisplayClockEpoch:(uint32_t)maxHz;
- (int32_t)applyOverlayVisible:(BOOL)visible;
@end

XbxScaleUniform xbx_scale_uniform_for(size_t srcW, size_t srcH, size_t dstW, size_t dstH, uint32_t fitMode);
void xbx_fill_yuv_uniform(CVPixelBufferRef pixel, XbxFragmentUniform *u);
