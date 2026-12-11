// 无窗口冒烟。复用产品的 VT 会话，截取解码输出，验证首个 IDR 的实际像素和 IOSurface。
#import "../../../../src-tauri/src/mods/native_video/macos/unity.m"

@interface DecodeProbe : XbxMacSession
@property(nonatomic) size_t width, height;
@property(nonatomic) OSType pixelFormat;
@property(nonatomic) BOOL ioSurface;
@end

@implementation DecodeProbe
- (void)offer:(CVPixelBufferRef)pixel fact:(XbxPresent)fact {
    self.width = CVPixelBufferGetWidth(pixel);
    self.height = CVPixelBufferGetHeight(pixel);
    self.pixelFormat = CVPixelBufferGetPixelFormatType(pixel);
    self.ioSurface = CVPixelBufferGetIOSurface(pixel) != NULL;
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        NSData *accessUnit = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        if (!accessUnit.length) return 2;
        DecodeProbe *probe = [DecodeProbe new];
        XbxPresent frame = { .rtp = 90000, .ssrc = 1 };
        void *session = (__bridge void *)probe;
        int32_t status = xbx_mac_frame(session, accessUnit.bytes, accessUnit.length, &frame, 1);
        CFTypeRef hardware = NULL;
        if (probe->decoder) VTSessionCopyProperty(probe->decoder, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, NULL, &hardware);
        BOOL accelerated = hardware && CFEqual(hardware, kCFBooleanTrue);
        if (hardware) CFRelease(hardware);
        BOOL nv12 = probe.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || probe.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
        BOOL ok = !status && accelerated && nv12 && probe.ioSurface && probe.width && probe.height;
        NSDictionary *report = @{@"ok": @(ok), @"status": @(status), @"hardware": @(accelerated),
            @"nv12": @(nv12), @"ioSurface": @(probe.ioSurface), @"width": @(probe.width), @"height": @(probe.height)};
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        puts("");
        return ok ? 0 : 1;
    }
}
