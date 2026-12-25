#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

NS_ASSUME_NONNULL_BEGIN

/// Reads a WQManager transfer code out of a still image (screenshot, photo of a screen).
/// Only codes that pass `WQMMigrationCode` parsing are returned.
@interface WQMMigrationCardReader : NSObject

/// Synchronous; call from a worker queue. Supports HEIC/PNG/JPEG, any EXIF orientation,
/// and multi-frame sources. Returns nil when the image holds no valid transfer code.
+ (nullable NSString *)codeInImageData:(NSData *)data;

/// Same contract for a decoded bitmap; `orientation` describes the pixel layout.
+ (nullable NSString *)codeInImage:(CGImageRef)image orientation:(CGImagePropertyOrientation)orientation;

@end

NS_ASSUME_NONNULL_END
