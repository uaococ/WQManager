#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#if DEBUG
/// DEBUG builds only: measures frames dropped while a scroll view is dragged or decelerating,
/// to compare scrolling before and after a change, on the simulator and on a device. Every
/// frame that took more than 1.5 display intervals counts its extra time as a hitch. A small
/// pill in the top-left corner of the window shows the running result; UI tests read it as
/// "debug.frame.probe", and each finished scroll also writes it to tmp/frame-probe.txt.
@interface WQMFrameProbe : NSObject
/// Starts measuring `scrollView`; `name` says what is measured in the file.
+ (instancetype)probeForScrollView:(UIScrollView *)scrollView name:(NSString *)name;
- (void)stop;
@end
#endif

NS_ASSUME_NONNULL_END
