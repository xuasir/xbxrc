#import "internal.h"
#include <arpa/inet.h>

@implementation XbxMacSession (DecoderVT)

- (OSStatus)configureSPS:(NSData *)sps pps:(NSData *)pps {
    if (decoder && [self.sps isEqual:sps] && [self.pps isEqual:pps]) return noErr;
    const uint8_t *sets[] = { sps.bytes, pps.bytes };
    const size_t sizes[] = { sps.length, pps.length };
    CMVideoFormatDescriptionRef next = NULL;
    OSStatus status = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &next);
    if (status) return status;
    CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(next);
    if (dims.width < 1 || dims.height < 1 || dims.width > 8192 || dims.height > 4320) {
        CFRelease(next);
        return kVTVideoDecoderUnsupportedDataFormatErr;
    }
    NSDictionary *spec = @{
        (__bridge id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES
    };
    NSDictionary *attrs = @{
        (__bridge id)kCVPixelBufferPixelFormatTypeKey: @[
            @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ],
        (__bridge id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (__bridge id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    VTDecompressionSessionRef nextDecoder = NULL;
    status = VTDecompressionSessionCreate(
        NULL,
        next,
        (__bridge CFDictionaryRef)spec,
        (__bridge CFDictionaryRef)attrs,
        NULL,
        &nextDecoder
    );
    if (status) {
        CFRelease(next);
        return status;
    }
    VTSessionSetProperty(nextDecoder, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
    if (decoder) {
        VTDecompressionSessionInvalidate(decoder);
        CFRelease(decoder);
    }
    if (format) CFRelease(format);
    decoder = nextDecoder;
    format = next;
    self.sps = sps;
    self.pps = pps;
    return noErr;
}

- (int32_t)decodeAccessUnit:(const uint8_t *)data
                       size:(size_t)size
                       info:(const XbxPresent *)info
                        key:(uint32_t)key {
    if (self.stopped) return kVTInvalidSessionErr;
    size_t offset = 0;
    NSData *sps = nil, *pps = nil;
    BOOL idr = NO;
    while (offset < size) {
        if (size - offset < 5) return kVTVideoDecoderBadDataErr;
        uint32_t length = 0;
        memcpy(&length, data + offset, 4);
        length = ntohl(length);
        offset += 4;
        if (length < 1 || length > size - offset) return kVTVideoDecoderBadDataErr;
        uint8_t type = data[offset] & 31;
        if (type == 7 || type == 8) {
            NSData *set = [NSData dataWithBytes:data + offset length:length];
            if (type == 7) sps = set;
            else pps = set;
        }
        idr |= (type == 5);
        offset += length;
    }
    (void)key;
    if (sps) pendingSps = sps;
    if (pps) pendingPps = pps;
    if (pendingSps && pendingPps) {
        OSStatus status = [self configureSPS:pendingSps pps:pendingPps];
        pendingSps = nil; pendingPps = nil;
        if (status) return status;
    }
    if (!decoder || !format) return kVTInvalidSessionErr;
    (void)idr;

    // 复制压缩帧到独立 CMBlockBuffer，彻底避免潜在重排/异步引用造成的悬垂指针。
    CMBlockBufferRef block = NULL;
    OSStatus status = CMBlockBufferCreateWithMemoryBlock(
        kCFAllocatorDefault, NULL, size, kCFAllocatorDefault, NULL, 0, size, 0, &block
    );
    if (status) return status;
    status = CMBlockBufferReplaceDataBytes(data, block, 0, size);
    if (status) {
        CFRelease(block);
        return status;
    }
    CMSampleBufferRef sample = NULL;
    status = CMSampleBufferCreateReady(NULL, block, format, 1, 0, NULL, 1, &size, &sample);
    CFRelease(block);
    if (status) return status;

    XbxPresent input = *info;
    input.decode_start = xbx_mac_clock();
    __block OSStatus outputStatus = noErr;
    status = VTDecompressionSessionDecodeFrameWithOutputHandler(
        decoder,
        sample,
        0,
        NULL,
        ^(OSStatus result, VTDecodeInfoFlags flags, CVImageBufferRef pixel, CMTime pts, CMTime duration) {
            (void)pts;
            (void)duration;
            if (result || !pixel || (flags & kVTDecodeInfo_FrameDropped)) {
                outputStatus = result ?: kVTVideoDecoderBadDataErr;
                return;
            }
            XbxPresent output = input;
            output.decoded = xbx_mac_clock();
            output.width = (uint32_t)CVPixelBufferGetWidth(pixel);
            output.height = (uint32_t)CVPixelBufferGetHeight(pixel);
            [self offer:pixel fact:output];
        }
    );
    CFRelease(sample);
    OSStatus failure = status ?: outputStatus;
    if (failure == kVTInvalidSessionErr || failure == kVTVideoDecoderMalfunctionErr ||
        failure == kVTVideoDecoderUnsupportedDataFormatErr || failure == kVTVideoDecoderNotAvailableNowErr) {
        VTDecompressionSessionInvalidate(decoder);
        CFRelease(decoder);
        decoder = NULL;
    }
    return status ?: outputStatus;
}

@end

int32_t xbx_mac_frame(
    void *session,
    const uint8_t *data,
    size_t size,
    const XbxPresent *info,
    uint32_t key
) {
    @autoreleasepool {
        XbxMacSession *p = (__bridge XbxMacSession *)session;
        return [p decodeAccessUnit:data size:size info:info key:key];
    }
}
