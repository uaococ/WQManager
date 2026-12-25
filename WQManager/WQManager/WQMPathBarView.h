#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One path row for every path page (ucoooa 2026-12-15): the segments sit on
/// a single line that scrolls sideways, scrolled to the last segment by
/// default; the copy button stays fixed at the right. The
/// font size is the one the pages already used, a leading slash appears
/// once, and the slashes sit tight against the segment text.
@interface WQMPathBarView : UIView

/// Segment titles left to right. The last one is the current level; when
/// `rootIsBold` the first (a root label like an app name) is bold too.
/// Tapping a segment calls `segmentHandler` with its index.
@property (nonatomic, copy, nullable) void (^segmentHandler)(NSInteger index);
/// NO 时路径段不能点击（共享容器两页），复制按钮不受影响。
@property (nonatomic) BOOL segmentsTappable;
@property (nonatomic, copy, nullable) dispatch_block_t copyHandler;

- (void)setSegments:(NSArray<NSString *> *)segments rootIsBold:(BOOL)rootIsBold;
/// Accessibility identifier for the copy button and for the segment at
/// `locationIndex` (-1 for none).
- (void)setCopyAccessibilityIdentifier:(nullable NSString *)copyID
                      locationSegmentIndex:(NSInteger)locationIndex;
- (void)scrollToEnd;

@end

NS_ASSUME_NONNULL_END
