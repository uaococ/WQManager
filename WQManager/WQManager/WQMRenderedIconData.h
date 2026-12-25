//
//  WQMRenderedIconData.h
//  WQManager
//
//  The bitmap the system already rendered, inside LaunchServices icon data.
//
//  `iconDataForVariant:` answers with a 48-byte header, the pixels, and for
//  layered (Liquid Glass) icons the layer stack after them as a BOMStore:
//
//      0   uint32  version (9)
//      4   uint32  pixel bytes
//      8   uint32  BOMStore bytes (0 when there is none)
//      12  uint32  flags
//      16  float   width     20  float  height
//      24  float   insets ×2 32  float  canvas width, height
//      48  pixels  (width × height × 8 or 4 bytes), then the BOMStore
//
//  8 bytes per pixel are half-float RGBA, premultiplied, in extended sRGB;
//  4 bytes per pixel are 8-bit BGRA, premultiplied. The pixels are the
//  system's own finished rendering of the icon, glyph and glass included,
//  which redrawing the layer stack by hand does not reproduce on iOS 26.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// The rendered bitmap in `data`, or NULL when the data is not version 9, is
/// truncated, or has a pixel size other than 4 or 8 bytes. Follows the Create
/// rule: release the result with CGImageRelease.
FOUNDATION_EXPORT CGImageRef _Nullable WQMCreateRenderedIconImage(NSData *data) CF_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END
