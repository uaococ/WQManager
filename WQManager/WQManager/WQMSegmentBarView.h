#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A thin bar of coloured segments over a track, as on the Apps and Backups cards.
@interface WQMSegmentBarView : UIView
/// Fractions of the whole, in order; what is left shows the track.
- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors;
@end

NS_ASSUME_NONNULL_END
