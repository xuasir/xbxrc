// 直接驱动产品呈现器。三个只读 NV12 IOSurface 循环供帧，计量只使用真实 Metal 回执。
#import "../../../../src-tauri/src/mods/native_video/macos/unity.m"
#import <mach/mach_time.h>

enum { warmupFrames = 48, sampleFrames = 150 };
static NSMutableArray<NSValue *> *receipts;

static void record(const void *context, const XbxPresent *fact) {
    if (fact->rtp <= warmupFrames) return;
    @synchronized (receipts) {
        [receipts addObject:[NSValue valueWithBytes:fact objCType:@encode(XbxPresent)]];
    }
}

// 先完成后一张 drawable，检查 GPU 错误、零呈现和回执乱序时的名额归还。
static int checkReceiptOrder(void) {
    XbxMacSession *session = [XbxMacSession new];
    session.inFlight = [NSMutableArray array];
    session->receipt = record;
    int32_t expectedStatus[] = {0, 0, -203, -204};
    for (unsigned pair = 0; pair < 2; pair++) {
        XbxCandidate *first = [XbxCandidate new], *second = [XbxCandidate new];
        uint32_t sequence = warmupFrames + 1 + pair * 2;
        first.fact = (XbxPresent){.rtp = sequence, .submit_count = sequence};
        second.fact = (XbxPresent){.rtp = sequence + 1, .submit_count = sequence + 1, .presented = pair ? 0 : 101};
        [session.inFlight addObjectsFromArray:@[first, second]];
        [session completeGpuFor:second status:pair ? -204 : 0];
        [session completeGpuFor:first status:0];
        if (receipts.count != pair * 2 || session.inFlight.count != 2) return 1;
        XbxPresent result = first.fact;
        result.presented = pair ? 0 : 100;
        result.status = expectedStatus[pair * 2];
        first.fact = result;
        [session retireReadyLocked];
        [session retireReadyLocked];
        if (session.inFlight.count || receipts.count != pair * 2 + 2) return 1;
    }
    for (unsigned i = 0; i < receipts.count; i++) {
        XbxPresent result;
        [receipts[i] getValue:&result size:sizeof(result)];
        if (result.rtp != warmupFrames + i + 1 || result.status != expectedStatus[i]) return 1;
    }
    puts("{\"ok\":true,\"orderedReceipts\":4,\"slotsInUseAtEnd\":0}");
    return 0;
}

static int report(unsigned offered, double elapsed, CGSize drawable, NSInteger screenMaxFps,
                  BOOL visibleAtStart, BOOL visibleAtEnd) {
    NSMutableArray<NSNumber *> *latencies = [NSMutableArray array];
    unsigned zeroTime = 0, errors = 0, orderErrors = 0, lastRtp = 0, lastSubmit = 0;
    @synchronized (receipts) {
        for (NSValue *row in receipts) {
            XbxPresent frame;
            [row getValue:&frame size:sizeof(frame)];
            if (frame.status == -203) { zeroTime++; continue; }
            if (frame.status || frame.presented <= 0) { errors++; continue; }
            if (frame.rtp <= lastRtp || frame.submit_count <= lastSubmit) orderErrors++;
            lastRtp = frame.rtp;
            lastSubmit = frame.submit_count;
            [latencies addObject:@(frame.presented - frame.submitted)];
        }
    }
    [latencies sortUsingSelector:@selector(compare:)];
    NSUInteger count = latencies.count;
    BOOL ok = offered >= sampleFrames * .95 && count >= offered * .95 && !errors && !orderErrors;
    NSDictionary *result = @{
        @"ok": @(ok), @"dimensions": @[@(drawable.width), @(drawable.height)],
        @"screenMaximumFps": @(screenMaxFps), @"targetLeadMs": @50,
        @"windowVisibleAtStart": @(visibleAtStart), @"windowVisibleAtEnd": @(visibleAtEnd),
        @"expected": @(sampleFrames), @"offered": @(offered), @"confirmed": @(count),
        @"zeroTime": @(zeroTime), @"errors": @(errors), @"feedbackOrderErrors": @(orderErrors),
        @"rateFps": @(count * 1000.0 / elapsed),
        @"submitToPresentedP95Ms": count ? latencies[(NSUInteger)ceil(count * .95) - 1] : NSNull.null,
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    fwrite(json.bytes, 1, json.length, stdout);
    puts("");
    return ok ? 0 : 1;
}

static void run(NSPanel *panel, WKWebView *web) {
    NSString *shaderPath = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    shaderPath = [shaderPath stringByAppendingPathComponent:@"../../../../src-tauri/src/mods/native_video/macos/shaders/streaming.metal"];
    NSData *shaderData = [NSData dataWithContentsOfFile:shaderPath];
    void *handle = xbx_mac_open((__bridge void *)web, (const char *)shaderData.bytes, shaderData.length, NULL, record, NULL);
    if (!handle) exit(2);
    XbxMacSession *session = (__bridge XbxMacSession *)handle;
    [panel.contentView layoutSubtreeIfNeeded];
    [session.surface resizeDrawable];
    CGSize drawable = session.metal.drawableSize;
    NSInteger screenMaxFps = panel.screen.maximumFramesPerSecond;
    BOOL visibleAtStart = (panel.occlusionState & NSWindowOcclusionStateVisible) != 0;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CVPixelBufferRef pixels[3] = {};
        NSDictionary *attrs = @{(__bridge id)kCVPixelBufferIOSurfacePropertiesKey: @{},
                                (__bridge id)kCVPixelBufferMetalCompatibilityKey: @YES};
        for (unsigned i = 0; i < 3; i++) {
            if (CVPixelBufferCreate(NULL, 2560, 1440, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    (__bridge CFDictionaryRef)attrs, &pixels[i]) || !CVPixelBufferGetIOSurface(pixels[i])) exit(2);
        }
        mach_timebase_info_data_t scale;
        mach_timebase_info(&scale);
        double period = (1e9 / 60) * scale.denom / scale.numer;
        uint64_t start = mach_absolute_time() + llround(2 * period);
        double measurementStart = 0;
        unsigned offered = 0;
        for (unsigned i = 0; i < warmupFrames + sampleFrames; i++) {
            @autoreleasepool {
                uint64_t tick = start + llround(i * period);
                mach_wait_until(tick);
                if (i == warmupFrames) measurementStart = xbx_mac_clock();
                if (mach_absolute_time() > tick + period) continue;
                XbxPresent f = {.rtp = i + 1, .ssrc = 1, .width = 2560, .height = 1440};
                f.ingress = f.decoded = xbx_mac_clock();
                f.target = f.ingress + 50;
                [session offer:pixels[i % 3] fact:f];
                if (i >= warmupFrames) offered++;
            }
        }
        mach_wait_until(start + llround((warmupFrames + sampleFrames) * period));
        double elapsed = xbx_mac_clock() - measurementStart;
        for (unsigned i = 0; i < 3; i++) CVPixelBufferRelease(pixels[i]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            BOOL visibleAtEnd = (panel.occlusionState & NSWindowOcclusionStateVisible) != 0;
            int code = report(offered, elapsed, drawable, screenMaxFps, visibleAtStart, visibleAtEnd);
            xbx_mac_close(handle);
            [panel orderOut:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ exit(code); });
        });
    });
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        receipts = [NSMutableArray array];
        if (argc == 2 && strcmp(argv[1], "--receipt-order") == 0) return checkReceiptOrder();
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app finishLaunching];
        if (!NSScreen.mainScreen) return 2;
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 720)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        panel.title = @"XBXRC · Metal 呈现冒烟";
        panel.level = NSFloatingWindowLevel;
        panel.ignoresMouseEvents = YES;
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        WKWebView *web = [[WKWebView alloc] initWithFrame:panel.contentView.bounds configuration:config];
        [panel.contentView addSubview:web];
        [web loadHTMLString:@"<style>html,body{background:transparent}</style>" baseURL:nil];
        [panel center];
        [panel orderFrontRegardless];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            run(panel, web);
        });
        [app run];
    }
    return 0;
}
