#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The totals of the last few scans as one line with a soft fill under it and
/// a dot on the latest. Fewer than two values draw nothing.
@interface WQMSparklineView : UIView
- (void)setValues:(NSArray<NSNumber *> *)values color:(UIColor *)color;
@end

NS_ASSUME_NONNULL_END
