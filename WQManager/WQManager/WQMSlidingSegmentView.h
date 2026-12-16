#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A capsule of choices on soft grey with a white pill that springs to the
/// chosen one. Sends UIControlEventValueChanged when the user picks another.
@interface WQMSlidingSegmentView : UIControl

- (instancetype)initWithTitles:(NSArray<NSString *> *)titles NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, readonly) NSUInteger selectedIndex;
/// Moves the pill without sending a value change.
- (void)setSelectedIndex:(NSUInteger)selectedIndex animated:(BOOL)animated;
/// Retitles one choice in place, e.g. "大文件 8".
- (void)setTitle:(NSString *)title atIndex:(NSUInteger)index;
/// The pill sits on white when the control is on the soft grey of a page,
/// and on the page colour when it is inside a white card.
@property (nonatomic) BOOL onCard;

@end

NS_ASSUME_NONNULL_END
