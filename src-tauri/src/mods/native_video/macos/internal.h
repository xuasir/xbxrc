#pragma once
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#import <os/lock.h>
#import "macos.h"

static const NSUInteger kXbxMaxFramesInFlight = 2;
static const NSUInteger kXbxMaxCachedPipelines = 8;
static const uint32_t kXbxSrMaxWidth = 3840;
static const uint32_t kXbxSrMaxHeight = 2160;
static const uint64_t kXbxDefaultSrBudgetBytes = 256ULL * 1024ULL * 1024ULL;
static const double kXbxDefaultSrPrepareBudgetMs = 8.0;
static const NSUInteger kXbxFgQueueCapacity = 4;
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

typedef struct {
    float srcSize[2];
    float outSize[2];
    float invSrcSize[2];
    float invOutSize[2];
} XbxFsr1Uniform;

typedef struct {
    float yuvRow0[4];
    float yuvRow1[4];
    float yuvRow2[4];
    float yuvOffset[4];
    uint32_t srcSize[2];
    uint32_t workSize[2];
    uint32_t levelSize[2];
    uint32_t prevLevelSize[2];
    float phase;
    float flowScale;
    float hudDecay;
    float sceneCutThreshold;
} XbxFgUniform;

typedef struct {
    uint32_t sadAccum;
    uint32_t highDiffCount;
    uint32_t pixelCount;
    uint32_t _pad;
} XbxFgSceneCutStats;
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

/// 离屏空间超分纹理池（由 renderQueue 独占访问，按显存硬预算分配并在关闭或尺寸变化时确定性回收）。
@interface XbxSrPool : NSObject
@property(nonatomic) uint32_t srcWidth;
@property(nonatomic) uint32_t srcHeight;
@property(nonatomic) uint32_t outWidth;
@property(nonatomic) uint32_t outHeight;
@property(nonatomic) uint32_t srMode;
@property(nonatomic) uint32_t activeBackend; // 0 = off, 1 = metalfx, 2 = fsr1
@property(nonatomic) NSUInteger slotCount;
@property(nonatomic) NSUInteger slotIndex;
@property(nonatomic) uint64_t allocatedBytes;
@property(nonatomic, strong) NSMutableArray<id<MTLTexture>> *inputTextures;
@property(nonatomic, strong) NSMutableArray<id<MTLTexture>> *outputTextures;
@property(nonatomic, strong) id<MTLFXSpatialScaler> spatialScaler;
- (BOOL)ensureForDevice:(id<MTLDevice>)device
                   srcW:(uint32_t)srcW
                   srcH:(uint32_t)srcH
                   outW:(uint32_t)outW
                   outH:(uint32_t)outH
                 srMode:(uint32_t)srMode
            budgetBytes:(uint64_t)budgetBytes;
- (void)releaseAll;
@end

/// 桌面 Tier 1 双向光流私有纹理池（由 renderQueue 独占访问，与 XbxSrPool 共享 256 MiB 显存硬预算）。
@interface XbxFgPool : NSObject
@property(nonatomic) uint32_t srcWidth;
@property(nonatomic) uint32_t srcHeight;
@property(nonatomic) uint32_t workWidth;
@property(nonatomic) uint32_t workHeight;
@property(nonatomic) uint64_t allocatedBytes;
@property(nonatomic) NSUInteger hudIndex;
@property(nonatomic) NSUInteger interpIndex;
@property(nonatomic, strong) id<MTLTexture> prevL0;
@property(nonatomic, strong) id<MTLTexture> prevL1;
@property(nonatomic, strong) id<MTLTexture> prevL2;
@property(nonatomic, strong) id<MTLTexture> prevL3;
@property(nonatomic, strong) id<MTLTexture> currL0;
@property(nonatomic, strong) id<MTLTexture> currL1;
@property(nonatomic, strong) id<MTLTexture> currL2;
@property(nonatomic, strong) id<MTLTexture> currL3;
@property(nonatomic, strong) id<MTLTexture> flowF3;
@property(nonatomic, strong) id<MTLTexture> flowB3;
@property(nonatomic, strong) id<MTLTexture> flowF2;
@property(nonatomic, strong) id<MTLTexture> flowB2;
@property(nonatomic, strong) id<MTLTexture> flowF1;
@property(nonatomic, strong) id<MTLTexture> flowB1;
@property(nonatomic, strong) id<MTLTexture> flowF0;
@property(nonatomic, strong) id<MTLTexture> flowB0;
@property(nonatomic, strong) id<MTLTexture> flowFSmooth;
@property(nonatomic, strong) id<MTLTexture> flowBSmooth;
@property(nonatomic, strong) NSMutableArray<id<MTLTexture>> *hudProbs;
@property(nonatomic, strong) NSMutableArray<id<MTLTexture>> *interpTextures;
@property(nonatomic, strong) id<MTLBuffer> sceneCutBuffer;
- (BOOL)ensureForDevice:(id<MTLDevice>)device
                   srcW:(uint32_t)srcW
                   srcH:(uint32_t)srcH
                  workW:(uint32_t)workW
                  workH:(uint32_t)workH
            budgetBytes:(uint64_t)budgetBytes;
- (void)resetTemporalHistoryWithQueue:(id<MTLCommandQueue>)queue;
- (void)releaseAll;
@end
@interface XbxMacSession : NSObject {
@public
    VTDecompressionSessionRef decoder;
    NSData *pendingSps;
    NSData *pendingPps;
    CMVideoFormatDescriptionRef format;
    CVMetalTextureCacheRef textureCache;
    CVDisplayLinkRef displayLink;
    os_unfair_lock clockLock;
    os_unfair_lock srBudgetLock;
    XbxDisplayClock displayClock;
    uint32_t srOverBudgetStreak;
    uint32_t srLastEffectEpoch;
    double srBackoffUntilMs;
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
@property(nonatomic, strong) NSObject *pipelineLock;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *livePipelines;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *livePipelineOrder;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *capturePipelines;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *srPrepPipelines;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *srPresentPipelines;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *rgbaPresentPipelines;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *srPrepRgbaPipelines;
@property(nonatomic, strong) id<MTLComputePipelineState> fsr1Pipeline;
@property(nonatomic, strong) id<MTLComputePipelineState> fgPyramidL0Pso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgPyramidDownPso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgSceneCutPso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgCoarsePso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgRefineLkPso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgBilateralPso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgHudMaskPso;
@property(nonatomic, strong) id<MTLComputePipelineState> fgWarpPso;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *warmingKeys;
@property(nonatomic, strong) id<MTLRenderPipelineState> lastLivePipeline;
@property(nonatomic) uint32_t lastLiveEffectEpoch;
@property(nonatomic, strong) XbxSrPool *srPool;
@property(nonatomic, strong) XbxFgPool *fgPool;
@property(nonatomic) double srPrepareBudgetMs;
@property(nonatomic, strong) dispatch_queue_t renderQueue;
@property(nonatomic, strong) dispatch_queue_t captureQueue;
@property(nonatomic, strong) dispatch_queue_t psoWarmQueue;
@property(nonatomic, strong) XbxCandidate *latest;
@property(nonatomic, strong) NSMutableArray<XbxCandidate *> *fgQueue;
@property(nonatomic, strong) XbxCandidate *fgPrevFrame;
@property(nonatomic, strong) NSMutableArray<XbxCandidate *> *inFlight;
@property(nonatomic) double fgLastTargetMs;
@property(nonatomic) double fgLastArrivalMs;
@property(nonatomic) double fgSourceIntervalMs;
@property(nonatomic) double fgLastGpuMs;
@property(nonatomic) uint32_t fgLastRtp;
@property(nonatomic) uint32_t fgLastFormatEpoch;
@property(nonatomic) uint32_t fgLastSceneCut;
@property(nonatomic) BOOL fgTimelinePrimed;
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
- (void)warmPipelinesForParams:(XbxRenderParams)params;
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
