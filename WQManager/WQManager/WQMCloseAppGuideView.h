#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// How to close an app, shown with a small phone on a 9-second loop beside three
/// steps that light up in turn: swipe up and pause, swipe the app away, come back.
/// On phones with a Home button the first step is a double press. With Reduce Motion
/// it shows one still frame and all three steps.
@interface WQMCloseAppGuideView : UIView

- (instancetype)initWithAppName:(NSString *)appName;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)startAnimating;
- (void)stopAnimating;

@end

NS_ASSUME_NONNULL_END
