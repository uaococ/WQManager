#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMCleanSweepButton : UIControl
@property (nonatomic, copy) NSString *title;
/// A clean is running: the disc stays open and the broom sweeps from side to side. Not tappable.
@property (nonatomic) BOOL working;
/// The clean is over: a tick in place of the broom.
@property (nonatomic) BOOL done;
/// A small bounce: what the button would clean has just changed.
- (void)nudge;
@end

/// What is picked on the left, the clean button on the right. It floats above the tab bar.
@interface WQMCleanerBar : UIView
@property (nonatomic, strong, readonly) WQMCleanSweepButton *button;
/// `format` wraps the figure ("已释放 %@"); nil shows the figure alone. Animated,
/// the figure counts to its new value over `duration` and a new caption slides in.
- (void)setCaption:(NSString *)caption bytes:(unsigned long long)bytes format:(nullable NSString *)format
            dimmed:(BOOL)dimmed animated:(BOOL)animated duration:(NSTimeInterval)duration;
@end

NS_ASSUME_NONNULL_END
