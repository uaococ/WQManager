#import "WQMCleanerBar.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Clean bar

// The clean button: a purple capsule with the title on the left and the broom
// on a white disc at the trailing end. While a finger is down the disc opens
// across the whole button, and closes again on release. Every measure is a
// multiple of the title's point size, so the button grows with the text.

static UIColor *WQMSweepRGB(CGFloat red, CGFloat green, CGFloat blue)
{
    return [UIColor colorWithRed:red / 255 green:green / 255 blue:blue / 255 alpha:1];
}

/// How long the disc takes to open or close, and the least time it stays open.
static const NSTimeInterval kWQMSweepDuration = 0.3;

@implementation WQMCleanSweepButton {
    UILabel *_label;
    CAShapeLayer *_shade;
    UIView *_disc;
    UIImageView *_icon;
    CGSize _laidOutSize;
    BOOL _open;
    BOOL _pressed;
    CFTimeInterval _pressedAt;
    NSUInteger _pressGeneration;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        // The darker edge inside the purple.
        _shade = [CAShapeLayer new];
        _shade.fillRule = kCAFillRuleEvenOdd;
        _shade.shadowOffset = CGSizeZero;
        _shade.shadowOpacity = 1;
        [self.layer addSublayer:_shade];
        _label = [UILabel new];
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];
        _disc = [UIView new];
        _disc.userInteractionEnabled = NO;
        _disc.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_disc];
        _icon = [[UIImageView alloc] initWithImage:[[UIImage imageNamed:@"Broom"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
                                                    ?: [UIImage systemImageNamed:@"trash"]];
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        [_disc addSubview:_icon];
        self.isAccessibilityElement = YES;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitPreferredContentSizeCategory.class]
                          withHandler:^(WQMCleanSweepButton *view, __unused UITraitCollection *previous) {
            [view applyTitle];
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (UIAccessibilityTraits)accessibilityTraits
{
    return UIAccessibilityTraitButton | (self.isEnabled && !_working ? 0 : UIAccessibilityTraitNotEnabled);
}

- (void)setWorking:(BOOL)working
{
    if (_working == working) return;
    _working = working;
    self.userInteractionEnabled = !working;
    _pressGeneration++;
    BOOL motion = !WQMTheme.shouldReduceMotion && self.window;
    UILabel *label = _label;
    if (!working) {
        [_icon.layer removeAnimationForKey:@"wqm.sweep"];
        self.alpha = 1;
        [self setOpen:NO pressed:NO animated:motion];
        if (motion) [UIView animateWithDuration:0.26 delay:0.16 options:0 animations:^{ label.alpha = 1; } completion:nil];
        else label.alpha = 1;
        return;
    }
    if (!motion) {
        self.alpha = 0.6;
        return;
    }
    [self setOpen:YES pressed:NO animated:YES];
    [UIView animateWithDuration:0.2 animations:^{ label.alpha = 0; }];
    // The broom sweeps from side to side, leaning into each stroke.
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    slide.fromValue = @(-9);
    slide.toValue = @9;
    CABasicAnimation *lean = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    lean.fromValue = @(-0.28);
    lean.toValue = @0.28;
    CAAnimationGroup *sweep = [CAAnimationGroup animation];
    sweep.animations = @[slide, lean];
    sweep.duration = 0.52;
    sweep.autoreverses = YES;
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_icon.layer addAnimation:sweep forKey:@"wqm.sweep"];
}

- (void)setDone:(BOOL)done
{
    if (_done == done) return;
    _done = done;
    _icon.image = done
        ? [UIImage systemImageNamed:@"checkmark" withConfiguration:
           [UIImageSymbolConfiguration configurationWithPointSize:self.unit * 0.8 weight:UIImageSymbolWeightBold]]
        : ([[UIImage imageNamed:@"Broom"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] ?: [UIImage systemImageNamed:@"trash"]);
    _icon.contentMode = done ? UIViewContentModeCenter : UIViewContentModeScaleAspectFit;
    if (done) WQMMotionPopIn(_icon, 0.3, 0.2);
}

- (void)nudge
{
    if (WQMTheme.shouldReduceMotion || !self.window || _working) return;
    [UIView performWithoutAnimation:^{ self.transform = CGAffineTransformMakeScale(0.95, 0.95); }];
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
}

- (void)setTitle:(NSString *)title
{
    if ([_title isEqualToString:title]) return;
    _title = [title copy];
    [self applyTitle];
}

- (void)applyTitle
{
    UIFont *font = WQMScaledFont(17, UIFontWeightMedium, UIFontTextStyleBody, 22);
    _label.attributedText = [[NSAttributedString alloc] initWithString:_title ?: @"" attributes:@{
        NSFontAttributeName: font, NSKernAttributeName: @(0.05 * font.pointSize)}];
    _label.textColor = self.isEnabled ? UIColor.whiteColor : UIColor.secondaryLabelColor;
    _laidOutSize = CGSizeZero;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGFloat)unit
{
    return WQMScaledFont(17, UIFontWeightMedium, UIFontTextStyleBody, 22).pointSize;
}

- (CGSize)intrinsicContentSize
{
    CGFloat unit = self.unit;
    return CGSizeMake(ceil(1.2 * unit + _label.intrinsicContentSize.width + 3.3 * unit), round(2.8 * unit));
}

- (void)applyColors
{
    BOOL enabled = self.isEnabled;
    UITraitCollection *traits = self.traitCollection;
    CGColorRef hairline = [WQMHairlineColor() resolvedColorWithTraitCollection:traits].CGColor;
    self.backgroundColor = enabled ? WQMSweepRGB(163, 112, 240) : WQMSoftFillColor();
    self.layer.borderColor = hairline;
    self.layer.borderWidth = enabled ? 0 : 1;
    _shade.hidden = !enabled;
    _shade.fillColor = WQMSweepRGB(113, 77, 166).CGColor;
    _shade.shadowColor = _shade.fillColor;
    _label.textColor = enabled ? UIColor.whiteColor : UIColor.secondaryLabelColor;
    _disc.backgroundColor = enabled ? UIColor.whiteColor : UIColor.systemBackgroundColor;
    _disc.layer.borderColor = hairline;
    _disc.layer.borderWidth = enabled ? 0 : 1;
    _disc.layer.shadowColor = WQMSweepRGB(123, 82, 185).CGColor;
    _disc.layer.shadowOpacity = enabled ? 1 : 0;
    _icon.tintColor = enabled ? WQMSweepRGB(123, 82, 185) : UIColor.secondaryLabelColor;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (CGSizeEqualToSize(size, _laidOutSize)) return;
    _laidOutSize = size;
    CGFloat unit = self.unit;
    self.layer.cornerRadius = size.height / 2;
    CGSize text = _label.intrinsicContentSize;
    _label.frame = CGRectMake(1.2 * unit, (size.height - text.height) / 2, text.width, text.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shade.frame = self.bounds;
    UIBezierPath *shade = [UIBezierPath bezierPathWithRect:CGRectInset(self.bounds, -3 * unit, -3 * unit)];
    [shade appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, -0.6 * unit, -0.6 * unit)
                                                 cornerRadius:size.height / 2 + 0.6 * unit]];
    _shade.path = shade.CGPath;
    _shade.shadowRadius = 0.8 * unit;
    _disc.layer.shadowOffset = CGSizeMake(0.1 * unit, 0.1 * unit);
    _disc.layer.shadowRadius = 0.3 * unit;
    [CATransaction commit];
    [self setOpen:_open pressed:_pressed animated:NO];
}

/// The disc: a circle at the trailing end, or opened across the whole button.
- (void)setOpen:(BOOL)open pressed:(BOOL)pressed animated:(BOOL)animated
{
    _open = open;
    _pressed = pressed;
    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    CGFloat unit = self.unit;
    CGFloat side = 2.2 * unit;
    CGFloat inset = (size.height - side) / 2;
    CGFloat width = open ? size.width - 2 * inset : side;
    CGRect bounds = CGRectMake(0, 0, width, side);
    CGPoint center = CGPointMake(size.width - inset - width / 2, size.height / 2);
    CGFloat spread = 0.2 * unit;
    CGPathRef glow = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, -spread, -spread)
                                                cornerRadius:side / 2 + spread].CGPath;
    UIView *disc = _disc;
    UIImageView *icon = _icon;
    void (^changes)(void) = ^{
        disc.transform = CGAffineTransformIdentity;
        disc.bounds = bounds;
        disc.center = center;
        disc.layer.cornerRadius = side / 2;
        disc.transform = pressed ? CGAffineTransformMakeScale(0.95, 0.95) : CGAffineTransformIdentity;
        icon.bounds = CGRectMake(0, 0, 1.1 * unit, 1.1 * unit);
        icon.center = CGPointMake(width / 2 + (open ? 0.1 * unit : 0), side / 2);
    };
    if (!animated) {
        [disc.layer removeAnimationForKey:@"shadowPath"];
        [UIView performWithoutAnimation:changes];
        disc.layer.shadowPath = glow;
        return;
    }
    // One ease curve for the disc and for its glow, so they move together.
    CABasicAnimation *glowing = [CABasicAnimation animationWithKeyPath:@"shadowPath"];
    CALayer *shown = disc.layer.presentationLayer ?: disc.layer;
    glowing.fromValue = (__bridge id)(shown.shadowPath ?: disc.layer.shadowPath);
    glowing.toValue = (__bridge id)glow;
    glowing.duration = kWQMSweepDuration;
    glowing.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :0.1 :0.25 :1];
    [disc.layer addAnimation:glowing forKey:@"shadowPath"];
    disc.layer.shadowPath = glow;
    UICubicTimingParameters *ease = [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.25, 0.1)
                                                                             controlPoint2:CGPointMake(0.25, 1)];
    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:kWQMSweepDuration timingParameters:ease];
    [animator addAnimations:changes];
    [animator startAnimation];
}

- (void)setHighlighted:(BOOL)highlighted
{
    BOOL was = self.isHighlighted;
    [super setHighlighted:highlighted];
    if (was == highlighted || !self.isEnabled || _working) return;
    if (WQMTheme.shouldReduceMotion) {
        self.alpha = highlighted ? 0.85 : 1;
        return;
    }
    NSUInteger generation = ++_pressGeneration;
    if (highlighted) {
        _pressedAt = CACurrentMediaTime();
        [self setOpen:YES pressed:YES animated:YES];
        return;
    }
    // A quick tap still shows the disc opening all the way before it closes.
    NSTimeInterval rest = kWQMSweepDuration - (CACurrentMediaTime() - _pressedAt);
    if (rest <= 0) {
        [self setOpen:NO pressed:NO animated:YES];
        return;
    }
    [self setOpen:YES pressed:NO animated:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(rest * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_pressGeneration != generation) return;
        [self setOpen:NO pressed:NO animated:YES];
    });
}

- (void)setEnabled:(BOOL)enabled
{
    BOOL was = self.isEnabled;
    [super setEnabled:enabled];
    if (was == enabled) return;
    [self applyColors];
    if (enabled) return;
    _pressGeneration++;
    self.alpha = 1;
    [self setOpen:NO pressed:NO animated:NO];
}

@end

@implementation WQMCleanerBar {
    UILabel *_caption;
    UILabel *_amount;
    WQMMotionCounter *_counter;
    double _shownBytes;
    double _targetBytes;
    NSString *_format;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _caption = [UILabel new];
        _caption.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _caption.textColor = UIColor.secondaryLabelColor;
        _caption.adjustsFontForContentSizeCategory = YES;
        _amount = [UILabel new];
        _amount.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:24 weight:UIFontWeightBold] maximumPointSize:34];
        _amount.adjustsFontForContentSizeCategory = YES;
        _amount.adjustsFontSizeToFitWidth = YES;
        _amount.minimumScaleFactor = 0.7;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_caption, _amount]];
        text.axis = UILayoutConstraintAxisVertical;
        text.userInteractionEnabled = NO;
        // The button reads the same out loud, so the text is not read twice.
        text.accessibilityElementsHidden = YES;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self addSubview:text];
        _button = [WQMCleanSweepButton new];
        _button.translatesAutoresizingMaskIntoConstraints = NO;
        [_button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self addSubview:_button];
        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
            [text.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [text.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor],
            [text.trailingAnchor constraintLessThanOrEqualToAnchor:_button.leadingAnchor constant:-12],
            [_button.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_button.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_button.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor],
        ]];
    }
    return self;
}

- (void)setCaption:(NSString *)caption bytes:(unsigned long long)bytes format:(NSString *)format
            dimmed:(BOOL)dimmed animated:(BOOL)animated duration:(NSTimeInterval)duration
{
    animated = animated && self.window && !WQMTheme.shouldReduceMotion;
    UILabel *captionLabel = _caption;
    if (animated && captionLabel.text.length && ![caption isEqualToString:captionLabel.text]) {
        WQMMotionSwapText(captionLabel, ^{ captionLabel.text = caption; });
    } else {
        captionLabel.text = caption;
    }
    _amount.textColor = dimmed ? UIColor.secondaryLabelColor : UIColor.labelColor;
    BOOL sameFormat = format == _format || [format isEqualToString:_format];
    _format = [format copy];
    double target = (double)bytes;
    if (!_counter) {
        _counter = [WQMMotionCounter new];
        _targetBytes = -1;
    }
    if (sameFormat && target == _targetBytes && _counter.running) return;   // Already on its way there.
    _targetBytes = target;
    if (!animated || target == _shownBytes) {
        [_counter stop];
        _shownBytes = target;
        [self showBytes:target];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_counter countFrom:_shownBytes to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_shownBytes = value;
        [self showBytes:value];
    }];
}

- (void)showBytes:(double)bytes
{
    NSString *figure = WQMFormatBytes((unsigned long long)bytes);
    _amount.text = _format ? [_format stringByReplacingOccurrencesOfString:@"%@" withString:figure] : figure;
}

@end
