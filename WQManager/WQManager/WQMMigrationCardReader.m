#import "WQMMigrationCardReader.h"
#import "WQMMigrationTransfer.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <Vision/Vision.h>

/// Screenshots of the sender screen and photos of a screen both keep the code large enough
/// for Vision, but a code cropped small inside a chat screenshot needs a nudge.
static const CGFloat WQMMigrationReaderUpscaleWidth = 720.0;

/// A picker can hand over a 40 MB HEIC that decodes to hundreds of megapixels. Both the
/// decode and the upscale pass are bounded here so a big photo cannot exhaust memory.
static const double WQMMigrationReaderPixelLimit = 24.0 * 1000.0 * 1000.0;
static const CGFloat WQMMigrationReaderMaxSide = 2400.0;

/// A long GIF or a burst can carry hundreds of frames; a screenshot never needs more than a
/// handful of candidates, and decoding every frame of a long animation would stall the queue.
static const size_t WQMMigrationReaderFrameLimit = 12;

@implementation WQMMigrationCardReader

+ (nullable NSString *)codeInImageData:(NSData *)data
{
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSString *found = nil;
    size_t frames = CGImageSourceGetCount(source);
    if (frames > WQMMigrationReaderFrameLimit) frames = WQMMigrationReaderFrameLimit;
    for (size_t index = 0; index < frames && !found; index++) {
        CGImagePropertyOrientation orientation = [self orientationOfSource:source atIndex:index];
        CGImageRef image = [self imageFromSource:source atIndex:index orientation:&orientation];
        if (!image) continue;
        @autoreleasepool {
            found = [self codeInImage:image orientation:orientation];
        }
        CGImageRelease(image);
    }
    CFRelease(source);
    return found;
}

/// Reads one frame, switching to a bounded thumbnail when the full decode would be huge.
+ (nullable CGImageRef)imageFromSource:(CGImageSourceRef)source
                               atIndex:(size_t)index
                          orientation:(CGImagePropertyOrientation *)orientation
{
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
    double width = [properties[(NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double height = [properties[(NSString *)kCGImagePropertyPixelHeight] doubleValue];
    if (width > 0 && height > 0 && width * height > WQMMigrationReaderPixelLimit) {
        NSDictionary *options = @{
            (NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (NSString *)kCGImageSourceThumbnailMaxPixelSize: @(WQMMigrationReaderMaxSide),
        };
        CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, (__bridge CFDictionaryRef)options);
        // The thumbnail is already rotated, so the pixels no longer need an EXIF hint.
        if (thumbnail && orientation) *orientation = kCGImagePropertyOrientationUp;
        return thumbnail;
    }
    return CGImageSourceCreateImageAtIndex(source, index, NULL);
}

+ (nullable NSString *)codeInImage:(CGImageRef)image orientation:(CGImagePropertyOrientation)orientation
{
    if (!image) return nil;
    NSString *found = [self codeInImage:image orientation:orientation upscaled:NO];
    if (found) return found;
    return [self codeInImage:image orientation:orientation upscaled:YES];
}

+ (nullable NSString *)codeInImage:(CGImageRef)image
                       orientation:(CGImagePropertyOrientation)orientation
                          upscaled:(BOOL)upscaled
{
    CGImageRef target = image;
    if (upscaled) {
        CGFloat width = (CGFloat)CGImageGetWidth(image);
        CGFloat height = (CGFloat)CGImageGetHeight(image);
        if (width <= 0 || height <= 0) return nil;
        // Only worth doing for small crops; a full-size photo is already above the threshold.
        if (width >= WQMMigrationReaderUpscaleWidth) return nil;
        // A narrow, very tall crop would otherwise scale to an enormous bitmap.
        CGFloat scale = WQMMigrationReaderUpscaleWidth / width;
        if (height * scale > WQMMigrationReaderMaxSide) scale = WQMMigrationReaderMaxSide / height;
        if (scale <= 1) return nil;
        CIImage *scaled = [[CIImage imageWithCGImage:image] imageByApplyingTransform:
            CGAffineTransformMakeScale(scale, scale)];
        CGImageRef created = [[CIContext context] createCGImage:scaled fromRect:scaled.extent];
        if (!created) return nil;
        target = created;
    }
    VNDetectBarcodesRequest *request = [VNDetectBarcodesRequest new];
    request.symbologies = @[VNBarcodeSymbologyQR];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:target
        orientation:orientation options:@{}];
    NSError *error = nil;
    NSString *found = nil;
    if ([handler performRequests:@[request] error:&error]) {
        for (VNBarcodeObservation *item in request.results) {
            NSString *payload = item.payloadStringValue;
            // The caller decides what a valid code is; the reader only filters out noise
            // so a stray QR in the same frame cannot shadow the transfer code.
            if ([payload hasPrefix:@"wqmanager://receive?"] && ([WQMMigrationCode parse:payload] || [WQMMigrationCode isLegacyCode:payload])) {
                found = payload;
                break;
            }
        }
    }
    if (upscaled) CGImageRelease(target);
    return found;
}

+ (CGImagePropertyOrientation)orientationOfSource:(CGImageSourceRef)source atIndex:(size_t)index
{
    CGImagePropertyOrientation orientation = kCGImagePropertyOrientationUp;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
    NSNumber *value = properties[(NSString *)kCGImagePropertyOrientation];
    if ([value isKindOfClass:NSNumber.class] && value.integerValue >= 1 && value.integerValue <= 8) {
        orientation = (CGImagePropertyOrientation)value.integerValue;
    }
    return orientation;
}

@end
