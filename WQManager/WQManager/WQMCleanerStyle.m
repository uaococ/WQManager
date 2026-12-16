#import "WQMCleanerStyle.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// Apps at or above this size are picked by "50 MB 以上".
const unsigned long long kWQMCleanLargeBytes = 50ULL * 1024 * 1024;

/// The green of selection: the tab bar's selected colour.
UIColor *WQMCleanAccentColor(void)
{
    return WQMTheme.highlightColor;
}

/// Text on the green: white in light mode, near black on the light green of dark mode.
static UIColor *WQMCleanOnAccentColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.02 green:0.08 blue:0.05 alpha:1] : UIColor.whiteColor;
    }];
}

/// The purple of the clean button: it also marks a clean in progress.
UIColor *WQMCleanSweepColor(void)
{
    return [UIColor colorWithRed:163.0 / 255 green:112.0 / 255 blue:240.0 / 255 alpha:1];
}

/// Colours of the ring: the three apps with the most to clean, then the rest.
NSArray<UIColor *> *WQMCleanSegmentColors(void)
{
    return @[
        [UIColor colorWithRed:1.00 green:0.35 blue:0.12 alpha:1],
        [UIColor colorWithRed:0.69 green:0.29 blue:1.00 alpha:1],
        [UIColor colorWithRed:0.24 green:0.55 blue:1.00 alpha:1],
        UIColor.systemGray3Color,
    ];
}

BOOL WQMCleanLargeText(UITraitCollection *traits)
{
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

NSString *WQMCleanTargetName(WQMCleanTarget *target)
{
    if ([target.relativePath isEqualToString:@"Library/Caches"]) return WQML(@"CLEAN_CHIP_CACHE", @"缓存");
    if ([target.relativePath isEqualToString:@"tmp"]) return WQML(@"CLEAN_CHIP_TMP", @"临时");
    return target.relativePath.lastPathComponent ?: @"";
}

/// The places of an item worth showing: those that exist or hold data.
NSArray<WQMCleanTarget *> *WQMCleanVisibleTargets(WQMCleanItem *item)
{
    NSMutableArray<WQMCleanTarget *> *targets = [NSMutableArray new];
    for (WQMCleanTarget *target in item.targets) {
        if (target.existed || target.bytes > 0) [targets addObject:target];
    }
    return targets;
}

WQMCleanCheckState WQMCleanItemCheckState(WQMCleanItem *item)
{
    NSUInteger selected = 0, count = 0;
    for (WQMCleanTarget *target in WQMCleanVisibleTargets(item)) {
        count++;
        if (target.selected) selected++;
    }
    if (!count) return item.selected ? WQMCleanCheckOn : WQMCleanCheckOff;
    if (!selected) return WQMCleanCheckOff;
    return selected == count ? WQMCleanCheckOn : WQMCleanCheckPartial;
}

#pragma mark - Check mark

@implementation WQMCleanCheckView {
    UIImageView *_mark;
    CGFloat _diameter;
}

- (instancetype)initWithDiameter:(CGFloat)diameter
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _diameter = diameter;
        self.layer.cornerRadius = diameter / 2;
        self.userInteractionEnabled = NO;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _mark = [UIImageView new];
        _mark.contentMode = UIViewContentModeCenter;
        _mark.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_mark];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
            [_mark.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_mark.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanCheckView *view, __unused UITraitCollection *previous) {
            [view applyState];
        }];
        self.state = WQMCleanCheckOff;
    }
    return self;
}

- (void)setState:(WQMCleanCheckState)state
{
    _state = state;
    [self applyState];
}

- (void)setDone:(BOOL)done
{
    _done = done;
    [self applyState];
}

- (void)applyState
{
    BOOL filled = _done || _state != WQMCleanCheckOff;
    self.backgroundColor = _done ? UIColor.systemGreenColor : filled ? WQMCleanAccentColor() : UIColor.clearColor;
    self.layer.borderWidth = filled ? 0 : 1.6;
    self.layer.borderColor = [UIColor.systemGray3Color resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    NSString *symbol = _done || _state == WQMCleanCheckOn ? @"checkmark" : _state == WQMCleanCheckPartial ? @"minus" : nil;
    _mark.image = symbol ? [UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:_diameter * 0.46 weight:UIImageSymbolWeightBold]] : nil;
    _mark.tintColor = _done ? UIColor.whiteColor : WQMCleanOnAccentColor();
}

- (void)pop
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    UIView *mark = _mark;
    [UIView performWithoutAnimation:^{
        self.transform = CGAffineTransformMakeScale(0.6, 0.6);
        mark.transform = CGAffineTransformRotate(CGAffineTransformMakeScale(0.3, 0.3), -0.5);
        mark.alpha = 0;
    }];
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.transform = CGAffineTransformIdentity;
        mark.transform = CGAffineTransformIdentity;
        mark.alpha = 1;
    } completion:nil];
}

@end

#pragma mark - Ring

@implementation WQMCleanRingView {
    CGFloat _diameter;
    CGFloat _lineWidth;
    CAShapeLayer *_track;
    NSMutableArray<CAShapeLayer *> *_segments;
    NSArray<UIColor *> *_colors;
    UILabel *_valueLabel;
    UILabel *_captionLabel;
    UIStackView *_center;
    CAShapeLayer *_doneRing;
    CAShapeLayer *_tick;
}

- (instancetype)initWithDiameter:(CGFloat)diameter lineWidth:(CGFloat)lineWidth showsCenter:(BOOL)showsCenter
{
    self = [super initWithFrame:CGRectMake(0, 0, diameter, diameter)];
    if (self) {
        _diameter = diameter;
        _lineWidth = lineWidth;
        _segments = [NSMutableArray new];
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _track = [CAShapeLayer layer];
        _track.fillColor = UIColor.clearColor.CGColor;
        _track.lineWidth = lineWidth;
        [self.layer addSublayer:_track];
        if (showsCenter) {
            _valueLabel = [UILabel new];
            _valueLabel.font = WQMMotionTabularFont(WQMScaledFont(diameter > 100 ? 17 : 13, UIFontWeightBold, UIFontTextStyleHeadline, 22));
            _valueLabel.adjustsFontSizeToFitWidth = YES;
            _valueLabel.minimumScaleFactor = 0.6;
            _valueLabel.textAlignment = NSTextAlignmentCenter;
            _captionLabel = [UILabel new];
            _captionLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 16);
            _captionLabel.textColor = UIColor.secondaryLabelColor;
            _captionLabel.textAlignment = NSTextAlignmentCenter;
            UIStackView *center = [[UIStackView alloc] initWithArrangedSubviews:@[_valueLabel, _captionLabel]];
            center.axis = UILayoutConstraintAxisVertical;
            center.spacing = 1;
            center.translatesAutoresizingMaskIntoConstraints = NO;
            _center = center;
            [self addSubview:center];
            [NSLayoutConstraint activateConstraints:@[
                [center.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
                [center.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:3],
                [center.widthAnchor constraintLessThanOrEqualToConstant:diameter - lineWidth * 2 - 10],
            ]];
        }
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanRingView *view, __unused UITraitCollection *previous) {
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat radius = (_diameter - _lineWidth) / 2;
    CGPoint center = CGPointMake(_diameter / 2, _diameter / 2);
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:center radius:radius
                                                    startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES];
    _track.frame = self.bounds;
    _track.path = path.CGPath;
    for (CAShapeLayer *segment in _segments) {
        segment.frame = self.bounds;
        segment.path = path.CGPath;
    }
}

- (void)applyColors
{
    UITraitCollection *traits = self.traitCollection;
    _track.strokeColor = [UIColor.tertiarySystemFillColor resolvedColorWithTraitCollection:traits].CGColor;
    for (NSUInteger index = 0; index < _segments.count && index < _colors.count; index++) {
        _segments[index].strokeColor = [_colors[index] resolvedColorWithTraitCollection:traits].CGColor;
    }
}

- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors picked:(NSArray<NSNumber *> *)picked
{
    while (_segments.count < fractions.count) {
        CAShapeLayer *segment = [CAShapeLayer layer];
        segment.fillColor = UIColor.clearColor.CGColor;
        segment.lineWidth = _lineWidth;
        segment.strokeStart = 0;
        segment.strokeEnd = 0;
        [self.layer addSublayer:segment];
        [_segments addObject:segment];
    }
    _colors = colors;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [CATransaction begin];
    [CATransaction setDisableActions:WQMTheme.shouldReduceMotion || !self.window];
    [CATransaction setAnimationDuration:0.45];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithControlPoints:0.3 :0.8 :0.3 :1]];
    // A small gap between segments, when there is more than one.
    CGFloat gap = fractions.count > 1 ? MIN(0.012, 3 / (M_PI * _diameter)) : 0;
    CGFloat start = 0;
    for (NSUInteger index = 0; index < _segments.count; index++) {
        CAShapeLayer *segment = _segments[index];
        if (index >= fractions.count) {
            segment.strokeStart = segment.strokeEnd = 0;
            continue;
        }
        CGFloat length = MAX(0, MIN(1, fractions[index].doubleValue));
        segment.strokeStart = start;
        segment.strokeEnd = MAX(start, start + length - gap);
        segment.opacity = index < picked.count && picked[index].boolValue ? 1 : 0.22;
        start += length;
    }
    [CATransaction commit];
    [self applyColors];
}

- (void)setCenterText:(NSString *)text caption:(NSString *)caption
{
    _valueLabel.text = text;
    _captionLabel.text = caption;
    _captionLabel.hidden = caption.length == 0;
}

- (void)drawIn
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    CFTimeInterval begin = CACurrentMediaTime() + 0.16;
    for (CAShapeLayer *segment in _segments) {
        CGFloat length = segment.strokeEnd - segment.strokeStart;
        if (length <= 0) continue;
        // In place of the ordinary change: the segment starts empty at its own start.
        [segment removeAnimationForKey:@"strokeStart"];
        [segment removeAnimationForKey:@"strokeEnd"];
        NSTimeInterval duration = MAX(0.18, 0.9 * length);
        CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
        draw.fromValue = @(segment.strokeStart);
        draw.toValue = @(segment.strokeEnd);
        draw.duration = duration;
        draw.beginTime = begin;
        draw.fillMode = kCAFillModeBackwards;
        draw.timingFunction = WQMMotionEaseOutFunction();
        [segment addAnimation:draw forKey:@"wqm.draw"];
        begin += duration * 0.55;
    }
}

- (void)shrinkSegmentAtIndex:(NSUInteger)index byFraction:(CGFloat)fraction duration:(NSTimeInterval)duration
{
    if (index >= _segments.count) return;
    CAShapeLayer *segment = _segments[index];
    [CATransaction begin];
    [CATransaction setDisableActions:WQMTheme.shouldReduceMotion || !self.window];
    [CATransaction setAnimationDuration:duration];
    [CATransaction setAnimationTimingFunction:WQMMotionEaseOutFunction()];
    segment.strokeEnd = MAX(segment.strokeStart, segment.strokeEnd - fraction);
    [CATransaction commit];
}

- (void)showCompletionAnimated:(BOOL)animated
{
    animated = animated && !WQMTheme.shouldReduceMotion && self.window;
    [self hideCompletion];
    CGColorRef purple = WQMCleanSweepColor().CGColor;
    CGFloat radius = (_diameter - _lineWidth) / 2;
    CGPoint middle = CGPointMake(_diameter / 2, _diameter / 2);
    _doneRing = [CAShapeLayer layer];
    _doneRing.frame = self.bounds;
    _doneRing.path = [UIBezierPath bezierPathWithArcCenter:middle radius:radius
                                                startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES].CGPath;
    _doneRing.fillColor = UIColor.clearColor.CGColor;
    _doneRing.strokeColor = purple;
    _doneRing.lineWidth = _lineWidth;
    _doneRing.lineCap = kCALineCapRound;
    [self.layer addSublayer:_doneRing];
    UIBezierPath *tick = [UIBezierPath bezierPath];
    [tick moveToPoint:CGPointMake(_diameter * 0.34, _diameter * 0.52)];
    [tick addLineToPoint:CGPointMake(_diameter * 0.455, _diameter * 0.635)];
    [tick addLineToPoint:CGPointMake(_diameter * 0.675, _diameter * 0.385)];
    _tick = [CAShapeLayer layer];
    _tick.frame = self.bounds;
    _tick.path = tick.CGPath;
    _tick.fillColor = UIColor.clearColor.CGColor;
    _tick.strokeColor = purple;
    _tick.lineWidth = MAX(3, _diameter * 0.058);
    _tick.lineCap = kCALineCapRound;
    _tick.lineJoin = kCALineJoinRound;
    [self.layer addSublayer:_tick];

    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:0.3];
    for (CAShapeLayer *segment in _segments) segment.opacity = 0;
    [CATransaction commit];
    if (!animated) {
        _center.alpha = 0;
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{ self->_center.alpha = 0; }];
    CFTimeInterval now = CACurrentMediaTime();
    CABasicAnimation *circle = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    circle.fromValue = @0;
    circle.toValue = @1;
    circle.duration = 0.62;
    circle.timingFunction = WQMMotionEaseOutFunction();
    [_doneRing addAnimation:circle forKey:@"wqm.draw"];
    CABasicAnimation *stroke = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    stroke.fromValue = @0;
    stroke.toValue = @1;
    stroke.duration = 0.42;
    stroke.beginTime = now + 0.3;
    stroke.fillMode = kCAFillModeBackwards;
    stroke.timingFunction = WQMMotionEaseOutFunction();
    [_tick addAnimation:stroke forKey:@"wqm.draw"];
    CASpringAnimation *pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.4;
    pop.toValue = @1;
    pop.stiffness = 260;
    pop.damping = 16;
    pop.duration = pop.settlingDuration;
    pop.beginTime = now + 0.26;
    pop.fillMode = kCAFillModeBackwards;
    [_tick addAnimation:pop forKey:@"wqm.pop"];

    // A few sparks leave the ring, in the ring's own colours.
    NSMutableArray<UIColor *> *palette = [WQMCleanSegmentColors() mutableCopy];
    palette[palette.count - 1] = WQMCleanSweepColor();
    NSUInteger count = 14;
    for (NSUInteger index = 0; index < count; index++) {
        CALayer *spark = [CALayer layer];
        spark.bounds = CGRectMake(0, 0, 7, 7);
        spark.cornerRadius = 3.5;
        spark.position = middle;
        spark.opacity = 0;
        spark.backgroundColor = palette[index % palette.count].CGColor;
        [self.layer addSublayer:spark];
        CGFloat angle = (CGFloat)index / count * 2 * M_PI + 0.3;
        CGFloat reach = _diameter * (0.54 + 0.14 * (index % 3));
        CGPoint end = CGPointMake(middle.x + cos(angle) * reach, middle.y + sin(angle) * reach);
        CABasicAnimation *fly = [CABasicAnimation animationWithKeyPath:@"position"];
        fly.fromValue = [NSValue valueWithCGPoint:middle];
        fly.toValue = [NSValue valueWithCGPoint:end];
        CAKeyframeAnimation *glow = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        glow.values = @[@0, @1, @0];
        glow.keyTimes = @[@0, @0.35, @1];
        CAKeyframeAnimation *size = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        size.values = @[@0.4, @1, @0.5];
        size.keyTimes = @[@0, @0.35, @1];
        CAAnimationGroup *burst = [CAAnimationGroup animation];
        burst.animations = @[fly, glow, size];
        burst.duration = 0.9;
        burst.beginTime = now + 0.38 + (index % 4) * 0.04;
        burst.timingFunction = WQMMotionEaseOutFunction();
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{ [spark removeFromSuperlayer]; }];
        [spark addAnimation:burst forKey:@"wqm.burst"];
        [CATransaction commit];
    }
}

- (void)hideCompletion
{
    [_doneRing removeFromSuperlayer];
    [_tick removeFromSuperlayer];
    _doneRing = nil;
    _tick = nil;
    _center.alpha = 1;
}

@end
