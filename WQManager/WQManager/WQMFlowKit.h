#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Pieces shared by the backup and restore sheets: labels, buttons, notices,
/// "hold to confirm", and a thin progress track.

FOUNDATION_EXPORT UILabel *WQMFlowLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color);
/// A capsule button: filled (primary) or plain.
FOUNDATION_EXPORT UIButton *WQMFlowButton(NSString *title, BOOL primary, void (^handler)(void));
/// A tinted notice: a round mark, a line, a smaller line.
FOUNDATION_EXPORT UIView *WQMFlowChip(UIColor *tint, NSString *mark, NSString *title, NSString *detail);

/// "Hold for N seconds": fills from the left while held, starts over when let go.
@interface WQMFlowHoldButton : UIControl
@property (nonatomic, copy, nullable) void (^completed)(void);
/// Label colour while held (over the fill); white unless set.
@property (nonatomic, strong) UIColor *activeTextColor;
/// Shown when the time is up; "松开" unless set.
@property (nonatomic, copy, nullable) NSString *releaseTitle;
- (instancetype)initWithTitle:(NSString *)title tint:(UIColor *)tint duration:(NSTimeInterval)duration;
- (void)reset;
@end

/// A thin track whose fill grows from the leading edge.
@interface WQMFlowBar : UIView
@property (nonatomic) double fraction;
@property (nonatomic, strong) UIColor *fillColor;
@end

/// A page sheet as tall as the page it shows (a taller page scrolls), whose pages
/// replace each other rising and fading in. Subclasses build pages with the helpers
/// below and override -closeTapped.
@interface WQMFlowSheetViewController : UIViewController
@property (nonatomic, readonly, nullable) UIView *currentPage;
- (void)showPage:(UIView *)page;
/// The sheet follows the current page's height again (after the page changed size).
- (void)fitSheet;
/// Title, one line under it, and (when closable) a close button that calls -closeTapped.
- (UIView *)headerWithTitle:(NSString *)title subtitle:(nullable NSString *)subtitle closable:(BOOL)closable;
- (UIStackView *)column:(NSArray<UIView *> *)views;
/// A small gap before the buttons.
- (UIView *)spacer;
/// A centred small grey line.
- (UILabel *)note:(NSString *)text;
- (void)closeTapped;
@end

NS_ASSUME_NONNULL_END
