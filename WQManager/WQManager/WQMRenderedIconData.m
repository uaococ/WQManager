//
//  WQMRenderedIconData.m
//  WQManager
//

#import "WQMRenderedIconData.h"

enum {
    kWQMRenderedIconHeaderBytes = 48,
    kWQMRenderedIconVersion = 9,
};
// Larger than any icon variant; guards the size arithmetic below.
static const float kWQMRenderedIconMaxSide = 4096;

CGImageRef WQMCreateRenderedIconImage(NSData *data)
{
    if (data.length < kWQMRenderedIconHeaderBytes) return NULL;
    const uint8_t *bytes = data.bytes;
    uint32_t version = 0, pixelBytes = 0;
    float width = 0, height = 0;
    memcpy(&version, bytes, 4);
    memcpy(&pixelBytes, bytes + 4, 4);
    memcpy(&width, bytes + 16, 4);
    memcpy(&height, bytes + 20, 4);
    if (version != kWQMRenderedIconVersion || pixelBytes == 0) return NULL;
    if (!(width >= 1 && height >= 1 && width <= kWQMRenderedIconMaxSide && height <= kWQMRenderedIconMaxSide)) return NULL;
    size_t w = (size_t)width, h = (size_t)height;
    if ((float)w != width || (float)h != height) return NULL;
    if ((NSUInteger)pixelBytes > data.length - kWQMRenderedIconHeaderBytes) return NULL;
    size_t bytesPerPixel = pixelBytes / (w * h);
    if (bytesPerPixel * w * h != pixelBytes || (bytesPerPixel != 8 && bytesPerPixel != 4)) return NULL;

    NSData *pixels = [data subdataWithRange:NSMakeRange(kWQMRenderedIconHeaderBytes, pixelBytes)];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    if (!provider) return NULL;
    BOOL wide = bytesPerPixel == 8;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(wide ? kCGColorSpaceExtendedSRGB : kCGColorSpaceSRGB);
    CGBitmapInfo info = wide
        ? (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little
        : (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    CGImageRef image = space
        ? CGImageCreate(w, h, wide ? 16 : 8, bytesPerPixel * 8, w * bytesPerPixel, space, info,
                        provider, NULL, true, kCGRenderingIntentDefault)
        : NULL;
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}
