#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Small views

UILabel *WQMFlowLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = WQMScaledFont(size, weight, UIFontTextStyleBody, size + 8);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    return label;
}

UIButton *WQMFlowButton(NSString *title, BOOL primary, void (^handler)(void))
{
    UIButtonConfiguration *configuration = primary ? [UIButtonConfiguration filledButtonConfiguration]
                                                   : [UIButtonConfiguration plainButtonConfiguration];
    configuration.title = title;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.baseBackgroundColor = WQMTheme.inverseSurfaceColor;
    configuration.baseForegroundColor = primary ? WQMTheme.inverseTextColor : UIColor.labelColor;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(primary ? 16 : 11, 20, primary ? 16 : 11, 20);
    configuration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = WQMScaledFont(primary ? 17 : 15, UIFontWeightSemibold, UIFontTextStyleBody, 24);
        return result;
    };
    return [UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
        handler();
    }]];
}

/// A tinted notice: a round mark, a line, a smaller line.
UIView *WQMFlowChip(UIColor *tint, NSString *mark, NSString *title, NSString *detail)
{
    UIView *chip = [UIView new];
    chip.backgroundColor = [tint colorWithAlphaComponent:0.14];
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *badge = WQMFlowLabel(mark, 13, UIFontWeightBold, UIColor.whiteColor);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.backgroundColor = tint;
    badge.layer.cornerRadius = 11;
    badge.clipsToBounds = YES;
    UILabel *line = WQMFlowLabel(title, 14, UIFontWeightSemibold, UIColor.labelColor);
    UILabel *small = WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    small.hidden = detail.length == 0;   // a title alone
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[line, small]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    for (UIView *view in @[badge, texts]) { view.translatesAutoresizingMaskIntoConstraints = NO; [chip addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [badge.widthAnchor constraintEqualToConstant:22], [badge.heightAnchor constraintEqualToConstant:22],
        [badge.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:13], [badge.centerYAnchor constraintEqualToAnchor:chip.centerYAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:9], [texts.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-13],
        [texts.topAnchor constraintEqualToAnchor:chip.topAnchor constant:10], [texts.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-10],
    ]];
    return chip;
}

@implementation WQMFlowHoldButton {
    UIView *_fill;
    UILabel *_label;
    CADisplayLink *_link;
    CFTimeInterval _start;
    NSString *_title;
    UIColor *_tint;
    NSTimeInterval _duration;
    double _progress;
}

- (instancetype)initWithTitle:(NSString *)title tint:(UIColor *)tint duration:(NSTimeInterval)duration
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _title = [title copy];
    _tint = tint;
    _duration = MAX(duration, 0.3);
    _activeTextColor = UIColor.whiteColor;
    self.layer.cornerRadius = 28;
    self.clipsToBounds = YES;
    self.backgroundColor = [tint colorWithAlphaComponent:0.14];
    // The fill is sized by hand from the progress (-placeFill), as WQMFlowBar's is. Scaled
    // about a moved anchor point under Auto Layout it started at the button's middle on a
    // device: Auto Layout places a view by its centre, whatever its anchor point.
    _fill = [UIView new];
    _fill.backgroundColor = tint;
    _fill.userInteractionEnabled = NO;
    [self addSubview:_fill];
    _label = WQMFlowLabel(title, 16, UIFontWeightSemibold, tint);
    _label.textAlignment = NSTextAlignmentCenter;
    _label.userInteractionEnabled = NO;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:56],
        [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor], [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_label.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:16],
    ]];
    self.accessibilityLabel = title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.isAccessibilityElement = YES;
    [self reset];
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [self placeFill];
}

/// From the leading edge, as wide as the progress; the button's rounded shape clips it.
- (void)placeFill
{
    CGFloat whole = CGRectGetWidth(self.bounds), width = whole * MAX(0, MIN(1, _progress));
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _fill.frame = CGRectMake(rtl ? whole - width : 0, 0, width, CGRectGetHeight(self.bounds));
}

- (void)setEnabled:(BOOL)enabled
{
    [super setEnabled:enabled];
    self.alpha = enabled ? 1 : 0.38;
    // VoiceOver (and UI tests) hear it as dimmed until it can be held.
    self.accessibilityTraits = enabled ? UIAccessibilityTraitButton : (UIAccessibilityTraitButton | UIAccessibilityTraitNotEnabled);
}

- (void)reset
{
    [_link invalidate];
    _link = nil;
    _progress = 0;
    [self placeFill];
    _label.textColor = _tint;
    _label.text = _title;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    if (!self.enabled) return NO;
    _start = CACurrentMediaTime();
    [_link invalidate];
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _label.textColor = self.activeTextColor;
    return YES;
}

- (void)tick
{
    double progress = MIN(1, (CACurrentMediaTime() - _start) / _duration);
    _progress = progress;
    [self placeFill];
    _label.text = progress < 1 ? [NSString stringWithFormat:WQML(@"BACKUP_FLOW_HOLD_LEFT", @"继续按住… %.1f 秒"), _duration * (1 - progress)]
                               : (self.releaseTitle ?: WQML(@"BACKUP_FLOW_HOLD_RELEASE", @"松开"));
    if (progress >= 1) {
        [_link invalidate];
        _link = nil;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeWarning];
        if (self.completed) self.completed();
    }
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    if (_link) [self reset];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
    if (_link) [self reset];
}

@end

/// A thin track whose fill grows from the leading edge.

@implementation WQMFlowBar {
    UIView *_fill;
}

- (instancetype)init
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.backgroundColor = UIColor.tertiarySystemFillColor;
    self.layer.cornerRadius = 2.5;
    self.clipsToBounds = YES;
    _fill = [UIView new];
    _fill.layer.cornerRadius = 2.5;
    _fill.backgroundColor = UIColor.labelColor;
    [self addSubview:_fill];
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 5);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds) * MAX(0, MIN(1, self.fraction));
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _fill.frame = CGRectMake(rtl ? CGRectGetWidth(self.bounds) - width : 0, 0, width, CGRectGetHeight(self.bounds));
}

- (void)setFraction:(double)fraction
{
    _fraction = fraction;
    [self setNeedsLayout];
    [UIView animateWithDuration:WQMTheme.shouldReduceMotion ? 0 : 0.25 animations:^{ [self layoutIfNeeded]; }];
}

- (void)setFillColor:(UIColor *)fillColor
{
    _fillColor = fillColor;
    _fill.backgroundColor = fillColor;
}

@end


#pragma mark - Sheet

@implementation WQMFlowSheetViewController {
    UIScrollView *_scroll;
    NSLayoutConstraint *_pageBottom;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    // The sheet is as tall as the page it shows; a page taller than the screen scrolls.
    _scroll = [UIScrollView new];
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
    ]];
    UISheetPresentationController *sheet = self.sheetPresentationController;
    __weak typeof(self) weakSelf = self;
    sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"fit"
        resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return [weakSelf fittingHeightWithin:context.maximumDetentValue];
        }]];
    sheet.prefersGrabberVisible = YES;
}

- (void)closeTapped
{
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}


static const CGFloat kWQMFlowTop = 24, kWQMFlowBottom = 14, kWQMFlowSide = 20;

/// The current page's height plus its margins, at most what the screen allows.
- (CGFloat)fittingHeightWithin:(CGFloat)maximum
{
    if (!_currentPage) return MIN(380, maximum);
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) width = CGRectGetWidth(self.presentingViewController.view.bounds);
    width -= self.view.safeAreaInsets.left + self.view.safeAreaInsets.right + kWQMFlowSide * 2;
    CGFloat height = [_currentPage systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                          withHorizontalFittingPriority:UILayoutPriorityRequired
                                verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    return MIN(ceil(height + kWQMFlowTop + kWQMFlowBottom), maximum);
}

/// The sheet follows the page's height, animated.
- (void)fitSheet
{
    UISheetPresentationController *sheet = self.sheetPresentationController;
    if (!sheet) return;
    if (WQMTheme.shouldReduceMotion || !self.view.window) { [sheet invalidateDetents]; return; }
    [sheet animateChanges:^{ [sheet invalidateDetents]; }];
}

/// Puts `page` in place of the current one: it rises a little and fades in.
- (void)showPage:(UIView *)page
{
    UIView *old = _currentPage;
    _currentPage = page;
    page.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:page];
    _pageBottom.active = NO;   // the old page keeps its place while it fades
    _pageBottom = [page.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-kWQMFlowBottom];
    [NSLayoutConstraint activateConstraints:@[
        [page.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:kWQMFlowSide],
        [page.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-kWQMFlowSide * 2],
        [page.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:kWQMFlowTop],
        _pageBottom,
    ]];
    _scroll.contentOffset = CGPointZero;
    [self fitSheet];
    if (!old || WQMTheme.shouldReduceMotion) {
        [old removeFromSuperview];
        return;
    }
    page.alpha = 0;
    page.transform = CGAffineTransformMakeTranslation(0, 28);
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.3 options:0 animations:^{
        page.alpha = 1;
        page.transform = CGAffineTransformIdentity;
        old.alpha = 0;
    } completion:^(BOOL finished) { [old removeFromSuperview]; }];
}

/// Title, one line under it, and a close button.
- (UIView *)headerWithTitle:(NSString *)title subtitle:(nullable NSString *)subtitle closable:(BOOL)closable
{
    UILabel *heading = WQMFlowLabel(title, 22, UIFontWeightBold, UIColor.labelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[heading]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    if (subtitle.length) [texts addArrangedSubview:WQMFlowLabel(subtitle, 13.5, UIFontWeightRegular, UIColor.secondaryLabelColor)];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[texts]];
    row.alignment = UIStackViewAlignmentTop;
    row.spacing = 12;
    if (closable) {
        UIButton *close = [UIButton systemButtonWithImage:[UIImage systemImageNamed:@"xmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]
                                                   target:self action:@selector(closeTapped)];
        close.tintColor = UIColor.secondaryLabelColor;
        close.backgroundColor = UIColor.tertiarySystemFillColor;
        close.layer.cornerRadius = 18;
        close.accessibilityLabel = WQML(@"CLOSE", @"关闭");
        [close.widthAnchor constraintEqualToConstant:36].active = YES;
        [close.heightAnchor constraintEqualToConstant:36].active = YES;
        [row addArrangedSubview:close];
    }
    return row;
}

- (UIStackView *)column:(NSArray<UIView *> *)views
{
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    return stack;
}

/// A gap before the buttons (the stack's spacing on both sides adds to it).
- (UIView *)spacer
{
    UIView *spacer = [UIView new];
    [spacer.heightAnchor constraintEqualToConstant:4].active = YES;
    return spacer;
}

- (UILabel *)note:(NSString *)text
{
    UILabel *label = WQMFlowLabel(text, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

@end
