#import "WQMTheme.h"
#import <CoreText/CoreText.h>

static UIColor *WQMDynamicColor(UIColor *light, UIColor *dark)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

const CGFloat WQMSettingsLargeTitleTopSpacing = 36;

void WQMSettingsApplyLargeTitleTopSpacing(UITableView *tableView, CGFloat firstContentOffset)
{
    UIEdgeInsets inset = tableView.contentInset;
    inset.top = MAX(inset.top, WQMSettingsLargeTitleTopSpacing - firstContentOffset);
    tableView.contentInset = inset;
}

void WQMSettingsStyleListContent(UIListContentConfiguration *content)
{
    content.textProperties.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
    content.secondaryTextProperties.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    content.textToSecondaryTextVerticalPadding = 1;
    NSDirectionalEdgeInsets margins = content.directionalLayoutMargins;
    margins.top = 9;
    margins.bottom = 9;
    content.directionalLayoutMargins = margins;
}

void WQMSettingsApplyMinimumRowHeight(UITableViewCell *cell)
{
    for (NSLayoutConstraint *constraint in cell.contentView.constraints) {
        if ([constraint.identifier isEqualToString:@"wqm.settings.rowHeight"]) return;
    }
    NSLayoutConstraint *height = [cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:58];
    height.identifier = @"wqm.settings.rowHeight";
    height.priority = 999;
    height.active = YES;
}

@implementation WQMTheme

+ (UIColor *)canvasColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.95 alpha:1.0],
                           [UIColor colorWithWhite:0.035 alpha:1.0]);
}

+ (UIColor *)surfaceColor
{
    return WQMDynamicColor(UIColor.whiteColor,
                           [UIColor colorWithWhite:0.095 alpha:1.0]);
}

+ (UIColor *)heroCardColor
{
    return WQMDynamicColor(UIColor.whiteColor,
                           [UIColor colorWithRed:0.11 green:0.11 blue:0.118 alpha:1.0]);
}

+ (UIColor *)textPrimaryColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.055 alpha:1.0],
                           [UIColor colorWithWhite:0.97 alpha:1.0]);
}

+ (UIColor *)textSecondaryColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.46 alpha:1.0],
                           [UIColor colorWithWhite:0.64 alpha:1.0]);
}

+ (UIColor *)separatorColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.88 alpha:1.0],
                           [UIColor colorWithWhite:0.22 alpha:1.0]);
}

+ (UIColor *)inverseSurfaceColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.08 alpha:1.0],
                           [UIColor colorWithWhite:0.94 alpha:1.0]);
}

+ (UIColor *)inverseTextColor
{
    return WQMDynamicColor([UIColor colorWithWhite:0.98 alpha:1.0],
                           [UIColor colorWithWhite:0.06 alpha:1.0]);
}

+ (UIColor *)dangerColor
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:1.0 green:0.36 blue:0.34 alpha:1.0]
            : [UIColor colorWithRed:0.77 green:0.12 blue:0.12 alpha:1.0];
    }];
}

+ (UIColor *)accentColor { return self.textPrimaryColor; }

+ (UIColor *)highlightColor
{
    return WQMDynamicColor([UIColor colorWithRed:0.10 green:0.34 blue:0.24 alpha:1.0],
                           [UIColor colorWithRed:0.36 green:0.78 blue:0.58 alpha:1.0]);
}

+ (CGFloat)smallRadius { return 14.0; }
+ (CGFloat)mediumRadius { return 20.0; }
+ (CGFloat)largeRadius { return 28.0; }


+ (BOOL)shouldReduceMotion { return UIAccessibilityIsReduceMotionEnabled(); }

+ (void)prewarmContextMenu
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Every symbol the file long-press menus use (SpaceLens, the
        // shared file-operation menu, global search, the paste menu).
        NSArray<NSString *> *symbols = @[
            @"chevron.right.circle", @"square.and.arrow.up", @"doc.on.doc",
            @"scissors", @"pencil", @"archivebox", @"archivebox.fill",
            @"trash", @"doc.on.clipboard", @"xmark.circle",
        ];
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray new];
        for (NSString *symbol in symbols) {
            [actions addObject:[UIAction actionWithTitle:@""
                                                   image:[UIImage systemImageNamed:symbol]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {}]];
        }
        // Kept for the process lifetime so the loaded symbols and the
        // menu machinery stay warm; a few small images only.
        static UIMenu *warmMenu;
        warmMenu = [UIMenu menuWithChildren:actions];
        static UIContextMenuConfiguration *warmConfiguration;
        warmConfiguration = [UIContextMenuConfiguration
            configurationWithIdentifier:nil
                        previewProvider:nil
                         actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            return warmMenu;
        }];
        // The targeted-preview path: layout, parameters, rounded
        // visible path and the snapshot the system takes of the card.
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 76)];
        card.backgroundColor = self.surfaceColor;
        card.layer.cornerRadius = 20;
        [card layoutIfNeeded];
        UIPreviewParameters *parameters = [UIPreviewParameters new];
        parameters.backgroundColor = UIColor.clearColor;
        parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:card.bounds
                                                            cornerRadius:20];
        static UITargetedPreview *warmPreview;
        warmPreview = [[UITargetedPreview alloc] initWithView:card parameters:parameters];
        (void)[card snapshotViewAfterScreenUpdates:NO];
    });
}

+ (void)configureNavigationBar:(UINavigationBar *)navigationBar
{
    if (!navigationBar) return;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithDefaultBackground];
    appearance.backgroundColor = [self.canvasColor colorWithAlphaComponent:0.18];
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{NSForegroundColorAttributeName: self.textPrimaryColor};
    appearance.largeTitleTextAttributes = @{
        NSForegroundColorAttributeName: self.textPrimaryColor,
        NSFontAttributeName: [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle]
                              scaledFontForFont:[UIFont systemFontOfSize:34 weight:UIFontWeightBold]],
    };
    navigationBar.standardAppearance = appearance;
    navigationBar.compactAppearance = appearance;
    navigationBar.scrollEdgeAppearance = appearance;
    navigationBar.tintColor = self.textPrimaryColor;
    navigationBar.translucent = YES;
}

+ (void)animateEntrance:(UIView *)view delay:(NSTimeInterval)delay
{
    if (!view || self.shouldReduceMotion) return;
    view.alpha = 0;
    view.transform = CGAffineTransformMakeTranslation(0, 10);
    [UIView animateWithDuration:0.38
                          delay:delay
         usingSpringWithDamping:0.9
          initialSpringVelocity:0.25
                        options:UIViewAnimationOptionCurveEaseOut |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    } completion:nil];
}

+ (void)animatePress:(UIView *)view pressed:(BOOL)pressed
{
    if (!view) return;
    if (self.shouldReduceMotion) {
        view.transform = CGAffineTransformIdentity;
        view.alpha = pressed ? 0.92 : 1.0;
        return;
    }
    [UIView animateWithDuration:pressed ? 0.11 : 0.18
                          delay:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionCurveEaseOut
                     animations:^{
        view.transform = pressed
            ? CGAffineTransformConcat(CGAffineTransformMakeScale(0.985, 0.985),
                                      CGAffineTransformMakeTranslation(0, 1))
            : CGAffineTransformIdentity;
        view.alpha = pressed ? 0.94 : 1.0;
    } completion:nil];
}

+ (void)styleRefreshControl:(UIRefreshControl *)control
{
    if (!control) return;
    control.tintColor = self.accentColor;
}

+ (void)impactHaptic:(UIImpactFeedbackStyle)style
{
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [generator prepare];
    [generator impactOccurred];
}

+ (void)notifyHaptic:(UINotificationFeedbackType)type
{
    UINotificationFeedbackGenerator *generator = [UINotificationFeedbackGenerator new];
    [generator prepare];
    [generator notificationOccurred:type];
}

@end

#pragma mark - Hero card

@implementation WQMHeroCardView

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = WQMTheme.heroCardColor;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1;
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOffset = CGSizeMake(0, 2);
        self.layer.shadowRadius = 5;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMHeroCardView *card, __unused UITraitCollection *previous) {
            [card updateAppearance];
        }];
        [self updateAppearance];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds
                                                      cornerRadius:self.layer.cornerRadius].CGPath;
}

- (void)updateAppearance
{
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.layer.borderColor = [UIColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.12 : 0.08].CGColor;
    // The shadow stays at the lightest step; in dark the hairline carries the edge alone.
    self.layer.shadowOpacity = dark ? 0 : 0.04;
}

@end

#pragma mark - Shared styling

UIFont *WQMScaledFont(CGFloat size, UIFontWeight weight, UIFontTextStyle style, CGFloat maximum)
{
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight]
                                                       maximumPointSize:maximum];
}

UIColor *WQMSoftFillColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1]
            : [UIColor colorWithRed:0.957 green:0.957 blue:0.965 alpha:1];
    }];
}

UIColor *WQMHairlineColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1 alpha:0.12]
            : [UIColor colorWithWhite:0 alpha:0.08];
    }];
}

UILabel *WQMMakeLabel(UIFont *font, UIColor *color, NSInteger lines)
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = lines;
    return label;
}

UIView *WQMMakeSymbolDisc(CGFloat diameter, UIColor *fill, NSString *symbol,
                          CGFloat pointSize, UIImageSymbolWeight weight, UIImageView *__strong *imageOut)
{
    UIView *disc = [UIView new];
    disc.backgroundColor = fill;
    disc.layer.cornerRadius = diameter / 2;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *image = [UIImageView new];
    image.tintColor = UIColor.labelColor;
    image.contentMode = UIViewContentModeCenter;
    if (pointSize > 0) {
        image.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight];
    }
    if (symbol) image.image = [UIImage systemImageNamed:symbol];
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [disc addSubview:image];
    [NSLayoutConstraint activateConstraints:@[
        [disc.widthAnchor constraintEqualToConstant:diameter],
        [disc.heightAnchor constraintEqualToConstant:diameter],
        [image.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
        [image.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
    ]];
    if (imageOut) *imageOut = image;
    return disc;
}

UIButtonConfiguration *WQMPillConfiguration(BOOL primary, NSString *title, CGFloat titleSize,
                                            UIFontTextStyle style, CGFloat maximum)
{
    UIButtonConfiguration *pill = primary ? [UIButtonConfiguration glassButtonConfiguration]
                                          : [UIButtonConfiguration plainButtonConfiguration];
    pill.title = title;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.baseForegroundColor = UIColor.labelColor;
    // Taken again on every update, so the title follows a Dynamic Type change.
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(titleSize, UIFontWeightSemibold, style, maximum);
        return attributes;
    };
    return pill;
}

#pragma mark - Motion

/// The curve of the app's moves: quick off the mark, a long soft landing.
UICubicTimingParameters *WQMMotionEaseOut(void)
{
    return [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.22, 1) controlPoint2:CGPointMake(0.36, 1)];
}

CAMediaTimingFunction *WQMMotionEaseOutFunction(void)
{
    return [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
}

void WQMMotionAnimate(NSTimeInterval duration, NSTimeInterval delay, void (^changes)(void), void (^completion)(void))
{
    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:WQMMotionEaseOut()];
    [animator addAnimations:changes];
    if (completion) [animator addCompletion:^(__unused UIViewAnimatingPosition position) { completion(); }];
    [animator startAnimationAfterDelay:delay];
}

/// Fades a view in while it rises into place.
void WQMMotionRiseIn(UIView *view, NSTimeInterval duration, NSTimeInterval delay)
{
    if (!view || WQMTheme.shouldReduceMotion) return;
    // The starting state is set at once, even inside someone else's animation.
    [UIView performWithoutAnimation:^{
        view.alpha = 0;
        view.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, 16), 0.985, 0.985);
    }];
    WQMMotionAnimate(duration, delay, ^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }, nil);
}

/// Pops a view in from a smaller size, a little past its size and back.
void WQMMotionPopIn(UIView *view, CGFloat scale, NSTimeInterval delay)
{
    if (!view || WQMTheme.shouldReduceMotion) return;
    [UIView performWithoutAnimation:^{
        view.alpha = 0;
        view.transform = CGAffineTransformMakeScale(scale, scale);
    }];
    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:0.42 dampingRatio:0.62 animations:^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }];
    [animator startAnimationAfterDelay:delay];
}

/// Changes a label's text at once, with no sliding or ghost copy
/// (ucoooa 2026-12-15: the swap animation ghosted while typing in search).
void WQMMotionSwapText(UILabel *label, void (^update)(void))
{
    (void)label;
    if (update) update();
}

/// Uncovers a view from its leading edge: a bar that grows to its length.
void WQMMotionReveal(UIView *view, NSTimeInterval duration, NSTimeInterval delay)
{
    if (!view.window || WQMTheme.shouldReduceMotion) return;
    [view layoutIfNeeded];
    CGRect bounds = view.bounds;
    if (bounds.size.width <= 0) return;
    BOOL rightToLeft = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CALayer *mask = [CALayer layer];
    mask.backgroundColor = UIColor.blackColor.CGColor;
    mask.anchorPoint = CGPointMake(rightToLeft ? 1 : 0, 0.5);
    mask.position = CGPointMake(rightToLeft ? CGRectGetMaxX(bounds) : 0, CGRectGetMidY(bounds));
    mask.bounds = bounds;
    view.layer.mask = mask;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ if (view.layer.mask == mask) view.layer.mask = nil; }];
    CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"bounds.size.width"];
    grow.fromValue = @0;
    grow.toValue = @(bounds.size.width);
    grow.duration = duration;
    grow.beginTime = CACurrentMediaTime() + delay;
    grow.fillMode = kCAFillModeBackwards;
    grow.timingFunction = WQMMotionEaseOutFunction();
    [mask addAnimation:grow forKey:@"reveal"];
    [CATransaction commit];
}

/// The same font with digits of one width, so a figure that is counting does not push its neighbours about.
UIFont *WQMMotionTabularFont(UIFont *font)
{
    UIFontDescriptor *descriptor = [font.fontDescriptor fontDescriptorByAddingAttributes:@{
        UIFontDescriptorFeatureSettingsAttribute: @[@{UIFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
                                                     UIFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)}]}];
    return [UIFont fontWithDescriptor:descriptor size:font.pointSize];
}

void WQMMotionPress(UIView *view, BOOL pressed)
{
    if (!view) return;
    if (WQMTheme.shouldReduceMotion) {
        [WQMTheme animatePress:view pressed:pressed];
        return;
    }
    UIViewAnimationOptions options = UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState;
    if (pressed) {
        [UIView animateWithDuration:0.12 delay:0 options:options | UIViewAnimationOptionCurveEaseOut animations:^{
            view.transform = CGAffineTransformMakeScale(0.965, 0.965);
            view.alpha = 0.9;
        } completion:nil];
        return;
    }
    // Let go: back to size with a small bounce.
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0 options:options animations:^{
        view.transform = CGAffineTransformIdentity;
        view.alpha = 1;
    } completion:nil];
}

@implementation WQMMotionCounter {
    CADisplayLink *_link;
    CFTimeInterval _start;
    NSTimeInterval _duration;
    double _from;
    double _to;
    void (^_update)(double, BOOL);
}

- (BOOL)running
{
    return _link != nil;
}

- (void)countFrom:(double)from to:(double)to duration:(NSTimeInterval)duration
           update:(void (^)(double value, BOOL finished))update
{
    // Numbers land on their final value at once; the counting animation
    // is gone everywhere (ucoooa 2026-12-15).
    (void)from; (void)duration;
    [self stop];
    if (update) update(to, YES);
}

- (void)tick
{
    double progress = MIN(1, (CACurrentMediaTime() - _start) / _duration);
    void (^update)(double, BOOL) = _update;
    if (progress >= 1) {
        double to = _to;
        [self stop];
        if (update) update(to, YES);
        return;
    }
    if (update) update(_from + (_to - _from) * (1 - pow(1 - progress, 4)), NO);
}

- (void)stop
{
    [_link invalidate];
    _link = nil;
    _update = nil;
}

@end
