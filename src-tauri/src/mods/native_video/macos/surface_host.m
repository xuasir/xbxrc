#import "internal.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

static char kSurfaceOwnerKey;

extern double xbx_process_monotonic_clock_ms(void);

double xbx_mac_clock(void) {
    return xbx_process_monotonic_clock_ms();
}

static uint32_t xbx_screen_max_hz(NSWindow *window) {
    NSScreen *screen = window.screen ?: NSScreen.mainScreen;
    if (screen && [screen respondsToSelector:@selector(maximumFramesPerSecond)]) {
        NSInteger hz = screen.maximumFramesPerSecond;
        if (hz >= 30 && hz <= 480) return (uint32_t)hz;
    }
    return 60;
}

@implementation XbxMetalView
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (void)resizeDrawable {
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    if (!layer) return;
    NSSize size = [self convertSizeToBacking:self.bounds.size];
    layer.contentsScale = self.window.backingScaleFactor ?: 1.0;
    layer.drawableSize = CGSizeMake(MAX(1.0, size.width), MAX(1.0, size.height));
}
- (void)layout {
    [super layout];
    [self resizeDrawable];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self resizeDrawable];
    if (self.onDisplayClockReset) {
        self.onDisplayClockReset(xbx_screen_max_hz(self.window));
    }
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self resizeDrawable];
    if (self.onDisplayClockReset) {
        self.onDisplayClockReset(xbx_screen_max_hz(self.window));
    }
}
@end

static CVReturn xbx_display_link_cb(
    CVDisplayLinkRef link,
    const CVTimeStamp *inNow,
    const CVTimeStamp *inOutputTime,
    CVOptionFlags flagsIn,
    CVOptionFlags *flagsOut,
    void *ctx
) {
    (void)link;
    (void)flagsIn;
    (void)flagsOut;
    if (!ctx || !inNow || !inOutputTime) return kCVReturnSuccess;
    XbxMacSession *session = (__bridge XbxMacSession *)ctx;
    if (session.stopped) return kCVReturnSuccess;
    if (inNow->videoTimeScale > 0 && inNow->videoRefreshPeriod > 0) {
        double intervalMs = ((double)inNow->videoRefreshPeriod / (double)inNow->videoTimeScale) * 1000.0;
        double nowMs = xbx_mac_clock();
        if (intervalMs >= 3.0 && intervalMs <= 50.0) {
            [session observeDisplayTickAtMs:nowMs nextMs:nowMs + intervalMs maxHz:0];
        }
    }
    return kCVReturnSuccess;
}

@implementation XbxMacSession (SurfaceHost)

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (void)startDisplayClock {
    os_unfair_lock_lock(&clockLock);
    displayClock.epoch = 1;
    displayClock.maximum_hz = xbx_screen_max_hz(self.surface.window);
    os_unfair_lock_unlock(&clockLock);

    CVDisplayLinkRef link = NULL;
    if (CVDisplayLinkCreateWithActiveCGDisplays(&link) == kCVReturnSuccess && link) {
        CVDisplayLinkSetOutputCallback(link, xbx_display_link_cb, (__bridge void *)self);
        CVDisplayLinkStart(link);
        displayLink = link;
    }
}

- (void)stopDisplayClock {
    if (displayLink) {
        CVDisplayLinkStop(displayLink);
        CVDisplayLinkRelease(displayLink);
        displayLink = NULL;
    }
}
#pragma clang diagnostic pop

- (void)observeDisplayTickAtMs:(double)tsMs nextMs:(double)nextMs maxHz:(uint32_t)maxHz {
    double interval = nextMs - tsMs;
    if (interval < 3.0 || interval > 50.0) return;
    os_unfair_lock_lock(&clockLock);
    if (maxHz >= 30) displayClock.maximum_hz = maxHz;
    if (tsMs > displayClock.sampled_at_ms) {
        if (displayClock.interval_ms > 0.0 && fabs(interval - displayClock.interval_ms) < displayClock.interval_ms * 0.08) {
            if (displayClock.sample_count < 8) displayClock.sample_count += 1;
        } else {
            displayClock.epoch += 1;
            displayClock.interval_ms = interval;
            displayClock.sample_count = 1;
        }
        displayClock.sampled_at_ms = tsMs;
        displayClock.next_display_at_ms = nextMs;
    }
    os_unfair_lock_unlock(&clockLock);
}

- (void)bumpDisplayClockEpoch:(uint32_t)maxHz {
    os_unfair_lock_lock(&clockLock);
    displayClock.epoch += 1;
    if (maxHz >= 30) displayClock.maximum_hz = maxHz;
    os_unfair_lock_unlock(&clockLock);
}

- (XbxDisplayClock)snapshotDisplayClock {
    os_unfair_lock_lock(&clockLock);
    XbxDisplayClock copy = displayClock;
    os_unfair_lock_unlock(&clockLock);
    return copy;
}

- (int32_t)applyOverlayVisible:(BOOL)visible {
    if (self.stopped) return -1;
    BOOL changed = NO;
    @synchronized (self) {
        changed = (self.overlayVisible != visible);
        self.overlayVisible = visible;
    }
    if (!changed) return 0;

    [self bumpDisplayClockEpoch:0];
    WKWebView *web = self.web;
    if (!web) return 1;
    void (^apply)(void) = ^{
        web.hidden = !visible;
        if (visible && web.window) {
            [web.window makeFirstResponder:web];
        }
    };
    if (NSThread.isMainThread) {
        apply();
    } else {
        dispatch_async(dispatch_get_main_queue(), apply);
    }
    return 1;
}

@end

void *xbx_mac_open(
    void *webview,
    const char *shader_source,
    size_t shader_len,
    const void *context,
    XbxReceipt receipt,
    XbxRelease release
) {
    WKWebView *web = (__bridge WKWebView *)webview;
    NSView *parent = web.superview;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!NSThread.isMainThread || !parent || !device || !shader_source || shader_len == 0) {
        return NULL;
    }

    XbxMacSession *p = [XbxMacSession new];
    p->clockLock = OS_UNFAIR_LOCK_INIT;
    p->srBudgetLock = OS_UNFAIR_LOCK_INIT;
    p.device = device;
    p.web = web;
    p.overlayVisible = YES;
    p.formatEpoch = 1;
    p->renderParams.fit_mode = 0;
    p->renderParams.sharpen_mode = 0;
    p->renderParams.flags = 0;
    p->renderParams.effect_epoch = 1;
    p->renderParams.sr_mode = 0;
    p->renderParams.sr_budget_bytes = kXbxDefaultSrBudgetBytes;
    p->renderParams.color_row0[0] = 1.0f;
    p->renderParams.color_row1[1] = 1.0f;
    p->renderParams.color_row2[2] = 1.0f;
    p->renderParams.fg_enabled = 0;
    p->renderParams.fg_hold_slots = 2;
    p->renderParams.fg_work_height = 0;
    p->renderParams.fg_degrade_level = 0;
    p.commands = [device newCommandQueue];
    p.captureCommands = [device newCommandQueue];
    if (!p.commands || !p.captureCommands) return NULL;

    NSString *sourceStr = [[NSString alloc] initWithBytes:shader_source
                                                   length:shader_len
                                                 encoding:NSUTF8StringEncoding];
    if (!sourceStr) return NULL;

    NSError *shaderErr = nil;
    p.shaderLibrary = [device newLibraryWithSource:sourceStr options:nil error:&shaderErr];
    p.vertexFunction = [p.shaderLibrary newFunctionWithName:@"xbx_vs"];
    if (!p.shaderLibrary || !p.vertexFunction) return NULL;

    p.pipelineLock = [NSObject new];
    p.livePipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.livePipelineOrder = [NSMutableArray arrayWithCapacity:kXbxMaxCachedPipelines];
    p.capturePipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.srPrepPipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.srPresentPipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.rgbaPresentPipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.srPrepRgbaPipelines = [NSMutableDictionary dictionaryWithCapacity:kXbxMaxCachedPipelines];
    p.warmingKeys = [NSMutableSet set];
    p.srPool = [XbxSrPool new];
    p.fgPool = [XbxFgPool new];
    p.fgQueue = [NSMutableArray arrayWithCapacity:kXbxFgQueueCapacity];
    p.srPrepareBudgetMs = kXbxDefaultSrPrepareBudgetMs;

    if (CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, device, NULL, &p->textureCache) != kCVReturnSuccess) {
        return NULL;
    }

    p.surface = [[XbxMetalView alloc] initWithFrame:web.frame];
    p.surface.wantsLayer = YES;
    p.metal = (CAMetalLayer *)p.surface.layer;
    p.metal.device = device;
    p.metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    // 对齐 Apple 官方直显/合成建议：底层视频层声明不透明。
    p.metal.opaque = YES;
    p.metal.framebufferOnly = YES;
    p.metal.maximumDrawableCount = kXbxMaxFramesInFlight + 1;
    p.metal.displaySyncEnabled = YES;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
    if (cs) {
        p.metal.colorspace = cs;
        CGColorSpaceRelease(cs);
    } else {
        p.metal.colorspace = NSColorSpace.sRGBColorSpace.CGColorSpace;
    }

    __weak XbxMacSession *weakSession = p;
    p.surface.onDisplayClockReset = ^(uint32_t maxHz) {
        [weakSession bumpDisplayClockEpoch:maxHz];
    };

    p.renderQueue = dispatch_queue_create("xbxrc.native_video.metal", DISPATCH_QUEUE_SERIAL);
    p.captureQueue = dispatch_queue_create("xbxrc.native_video.capture", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_attr_t warmAttr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0
    );
    p.psoWarmQueue = dispatch_queue_create("xbxrc.native_video.pso_warm", warmAttr);
    p.inFlight = [NSMutableArray arrayWithCapacity:kXbxMaxFramesInFlight];

    XbxMacSession *previous = objc_getAssociatedObject(web, &kSurfaceOwnerKey);
    NSNumber *savedDraws = nil;
    NSColor *savedColor = nil;
    @try {
        savedDraws = previous ? previous.oldDraws : [web valueForKey:@"drawsBackground"];
        savedColor = previous ? previous.oldColor : web.underPageBackgroundColor;
        p.oldDraws = savedDraws;
        p.oldColor = savedColor;
        [web setValue:@NO forKey:@"drawsBackground"];
        web.underPageBackgroundColor = NSColor.clearColor;
    } @catch (NSException *exception) {
        (void)exception;
        if (savedDraws) {
            @try { [web setValue:savedDraws forKey:@"drawsBackground"]; } @catch (NSException *ignored) { (void)ignored; }
        }
        if (savedColor) web.underPageBackgroundColor = savedColor;
        return NULL;
    }

    objc_setAssociatedObject(web, &kSurfaceOwnerKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [parent addSubview:p.surface positioned:NSWindowBelow relativeTo:web];
    p.surface.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [p.surface.leadingAnchor constraintEqualToAnchor:web.leadingAnchor],
        [p.surface.trailingAnchor constraintEqualToAnchor:web.trailingAnchor],
        [p.surface.topAnchor constraintEqualToAnchor:web.topAnchor],
        [p.surface.bottomAnchor constraintEqualToAnchor:web.bottomAnchor],
    ]];
    [p.surface resizeDrawable];
    [p startDisplayClock];

    p->context = context;
    p->receipt = receipt;
    p->releaseContext = release;
    // 在首帧到达前即异步预热默认 PSO，避免冷编译占用首个呈现周期。
    [p warmPipelinesForParams:p->renderParams];
    return (__bridge_retained void *)p;
}

int32_t xbx_mac_set_overlay_visible(void *session, uint32_t visible) {
    @autoreleasepool {
        XbxMacSession *p = (__bridge XbxMacSession *)session;
        return [p applyOverlayVisible:visible != 0];
    }
}

void xbx_mac_display_clock(void *session, XbxDisplayClock *out) {
    if (!session || !out) return;
    XbxMacSession *p = (__bridge XbxMacSession *)session;
    *out = [p snapshotDisplayClock];
}

void xbx_mac_close(void *session) {
    XbxMacSession *p = (__bridge_transfer XbxMacSession *)session;
    p.stopped = YES;
    [p stopDisplayClock];
    if (p->decoder) { VTDecompressionSessionInvalidate(p->decoder); CFRelease(p->decoder); p->decoder = NULL; }
    if (p->format) { CFRelease(p->format); p->format = NULL; }
    p->pendingSps = nil; p->pendingPps = nil;
    @synchronized (p) {
        p.latest = nil;
        [p.fgQueue removeAllObjects];
        p.fgPrevFrame = nil;
        if (p->lastDecodedPixel) {
            CVPixelBufferRelease(p->lastDecodedPixel);
            p->lastDecodedPixel = NULL;
        }
    }
    if (p.renderQueue) {
        dispatch_async(p.renderQueue, ^{
            [p.srPool releaseAll];
            [p.fgPool releaseAll];
            p.fgPrevFrame = nil;
        });
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [p.surface removeFromSuperview];
        WKWebView *web = p.web;
        if (web && objc_getAssociatedObject(web, &kSurfaceOwnerKey) == p) {
            web.hidden = NO;
            [web setValue:p.oldDraws forKey:@"drawsBackground"];
            web.underPageBackgroundColor = p.oldColor;
            objc_setAssociatedObject(web, &kSurfaceOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    });
}
