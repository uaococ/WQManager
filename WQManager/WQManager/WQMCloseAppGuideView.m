#import "WQMCloseAppGuideView.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

static const CFTimeInterval kWQMGuideLoop = 9;
static const CGFloat kWQMMiniWidth = 128, kWQMMiniHeight = 272;
/// The phone is drawn at full size and shown smaller, so the card stays short.
static const CGFloat kWQMPhoneScale = 0.72;

/// A keyframe animation over the whole 9-second loop, eased between keyframes.
static CAKeyframeAnimation *WQMLoop(NSString *keyPath, NSArray<NSNumber *> *times, NSArray *values)
{
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:keyPath];
    animation.keyTimes = times;
    animation.values = values;
    NSMutableArray *timing = [NSMutableArray new];
    for (NSUInteger index = 1; index < times.count; index++) {
        [timing addObject:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    }
    animation.timingFunctions = timing;
    animation.duration = kWQMGuideLoop;
    animation.repeatCount = HUGE_VALF;
    animation.removedOnCompletion = NO;
    animation.fillMode = kCAFillModeBoth;
    return animation;
}

/// A card in the switcher: translated by fractions of its own size, then scaled.
static NSValue *WQMCard(CGFloat x, CGFloat y, CGFloat scale)
{
    CATransform3D transform = CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1),
                                                  CATransform3DMakeTranslation(x * kWQMMiniWidth, y * kWQMMiniHeight, 0));
    return [NSValue valueWithCATransform3D:transform];
}

static NSValue *WQMPoint(CGFloat x, CGFloat y)
{
    return [NSValue valueWithCGPoint:CGPointMake(x / 100 * kWQMMiniWidth, y / 100 * kWQMMiniHeight)];
}

@implementation WQMCloseAppGuideView {
    NSString *_appName;
    UIView *_screen;
    UIView *_me, *_target, *_other;
    UIView *_finger;
    UILabel *_closed;
    NSArray<UIView *> *_steps;
    UILabel *_firstStep;
    BOOL _homeButton;
    BOOL _animating;
}

- (instancetype)initWithAppName:(NSString *)appName
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _appName = [appName copy];
    self.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.layer.cornerRadius = 24;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    // The small phone.
    UIView *holder = [UIView new];
    holder.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *phone = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kWQMMiniWidth + 10, kWQMMiniHeight + 10)];
    phone.backgroundColor = [UIColor colorWithWhite:0.04 alpha:1];
    phone.layer.cornerRadius = 30;
    phone.layer.cornerCurve = kCACornerCurveContinuous;
    phone.layer.anchorPoint = CGPointZero;
    phone.layer.position = CGPointZero;
    phone.transform = CGAffineTransformMakeScale(kWQMPhoneScale, kWQMPhoneScale);
    [holder addSubview:phone];
    _screen = [[UIView alloc] initWithFrame:CGRectMake(5, 5, kWQMMiniWidth, kWQMMiniHeight)];
    _screen.layer.cornerRadius = 25;
    _screen.layer.cornerCurve = kCACornerCurveContinuous;
    _screen.clipsToBounds = YES;
    CAGradientLayer *wallpaper = [CAGradientLayer layer];
    wallpaper.frame = _screen.bounds;
    wallpaper.colors = @[(id)[UIColor colorWithRed:0.43 green:0.49 blue:0.61 alpha:1].CGColor,
                         (id)[UIColor colorWithRed:0.16 green:0.18 blue:0.25 alpha:1].CGColor];
    wallpaper.startPoint = CGPointMake(0.2, 0);
    wallpaper.endPoint = CGPointMake(0.8, 1);
    [_screen.layer addSublayer:wallpaper];
    [phone addSubview:_screen];

    _other = [self cardNamed:WQML(@"CLOSE_GUIDE_OTHER_APP", @"其他 App") colors:@[UIColor.systemTealColor, UIColor.systemBlueColor] rows:2];
    _target = [self cardNamed:_appName colors:@[UIColor.systemOrangeColor, UIColor.systemPinkColor] rows:4];
    _me = [self cardNamed:@"WQManager" colors:nil rows:4];
    for (UIView *card in @[_other, _target, _me]) [_screen addSubview:card];

    _closed = [UILabel new];
    _closed.text = [NSString stringWithFormat:@"✓ %@", WQML(@"CLOSE_GUIDE_CLOSED", @"已关闭")];
    _closed.textAlignment = NSTextAlignmentCenter;
    _closed.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    _closed.textColor = UIColor.whiteColor;
    _closed.backgroundColor = UIColor.systemGreenColor;
    _closed.layer.cornerRadius = 10;
    _closed.clipsToBounds = YES;
    _closed.frame = CGRectMake(8, 54, kWQMMiniWidth - 16, 24);
    _closed.alpha = 0;
    [_screen addSubview:_closed];

    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake((kWQMMiniWidth - 46) / 2, kWQMMiniHeight - 8, 46, 3)];
    bar.backgroundColor = [UIColor colorWithWhite:1 alpha:0.8];
    bar.layer.cornerRadius = 1.5;
    [_screen addSubview:bar];

    _finger = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
    _finger.backgroundColor = [UIColor colorWithWhite:1 alpha:0.55];
    _finger.layer.cornerRadius = 14;
    _finger.layer.borderWidth = 2;
    _finger.layer.borderColor = [UIColor colorWithWhite:0 alpha:0.28].CGColor;
    _finger.alpha = 0;
    [_screen addSubview:_finger];

    // The three steps.
    _firstStep = [UILabel new];
    UIView *one = [self stepNumber:1 label:_firstStep];
    UILabel *secondLabel = [UILabel new];
    secondLabel.attributedText = [self boldText:[NSString stringWithFormat:WQML(@"CLOSE_GUIDE_STEP_2", @"找到%@，向上划走"), _appName]
                                           bold:@[_appName, WQML(@"CLOSE_GUIDE_STEP_2_BOLD", @"向上划走")]];
    UIView *two = [self stepNumber:2 label:secondLabel];
    UILabel *thirdLabel = [UILabel new];
    thirdLabel.attributedText = [self boldText:WQML(@"CLOSE_GUIDE_STEP_3", @"回到 WQManager") bold:@[@"WQManager"]];
    UIView *three = [self stepNumber:3 label:thirdLabel];
    _steps = @[one, two, three];
    UIStackView *steps = [[UIStackView alloc] initWithArrangedSubviews:_steps];
    steps.axis = UILayoutConstraintAxisVertical;
    steps.spacing = 4;
    steps.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:holder];
    [self addSubview:steps];
    [NSLayoutConstraint activateConstraints:@[
        [holder.widthAnchor constraintEqualToConstant:ceil((kWQMMiniWidth + 10) * kWQMPhoneScale)],
        [holder.heightAnchor constraintEqualToConstant:ceil((kWQMMiniHeight + 10) * kWQMPhoneScale)],
        [holder.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [holder.topAnchor constraintEqualToAnchor:self.topAnchor constant:16],
        [holder.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16],
        [steps.leadingAnchor constraintEqualToAnchor:holder.trailingAnchor constant:12],
        [steps.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [steps.centerYAnchor constraintEqualToAnchor:holder.centerYAnchor],
        [steps.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:12],
    ]];
    [self updateFirstStep];
    return self;
}

- (NSAttributedString *)boldText:(NSString *)text bold:(NSArray<NSString *> *)parts
{
    UIFont *font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 22);
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.labelColor}];
    for (NSString *part in parts) {
        NSRange range = [text rangeOfString:part];
        if (range.location != NSNotFound) {
            [result addAttribute:NSFontAttributeName value:WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 22) range:range];
        }
    }
    return result;
}

- (UIView *)stepNumber:(NSInteger)number label:(UILabel *)label
{
    UIView *row = [UIView new];
    row.layer.cornerRadius = 13;
    row.layer.cornerCurve = kCACornerCurveContinuous;
    // A dark disc with the number on it: a view and a label, so the disc never takes the label's colors.
    UIView *badge = [UIView new];
    badge.backgroundColor = UIColor.labelColor;
    badge.layer.cornerRadius = 10;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *digit = [UILabel new];
    digit.text = [NSString stringWithFormat:@"%ld", (long)number];
    digit.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
    digit.textColor = UIColor.systemBackgroundColor;
    digit.translatesAutoresizingMaskIntoConstraints = NO;
    [badge addSubview:digit];
    [NSLayoutConstraint activateConstraints:@[[digit.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
                                              [digit.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor]]];
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:badge];
    [row addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [badge.widthAnchor constraintEqualToConstant:20],
        [badge.heightAnchor constraintEqualToConstant:20],
        [badge.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:8],
        [badge.topAnchor constraintEqualToAnchor:row.topAnchor constant:9],
        [label.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:7],
        [label.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-6],
        [label.topAnchor constraintEqualToAnchor:row.topAnchor constant:9],
        [label.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-9],
    ]];
    row.alpha = 0.42;
    return row;
}

/// One app in the switcher: its name above, a header and a few rows inside.
- (UIView *)cardNamed:(NSString *)name colors:(nullable NSArray<UIColor *> *)colors rows:(NSInteger)rows
{
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kWQMMiniWidth, kWQMMiniHeight)];
    UIView *face = [[UIView alloc] initWithFrame:card.bounds];
    face.backgroundColor = UIColor.systemBackgroundColor;
    face.layer.cornerRadius = 25;
    face.layer.cornerCurve = kCACornerCurveContinuous;
    face.clipsToBounds = YES;
    [card addSubview:face];
    CGFloat headerHeight = colors ? 54 : 46;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kWQMMiniWidth, headerHeight)];
    if (colors) {
        CAGradientLayer *gradient = [CAGradientLayer layer];
        gradient.frame = header.bounds;
        gradient.colors = @[(id)colors[0].CGColor, (id)colors[1].CGColor];
        gradient.startPoint = CGPointZero;
        gradient.endPoint = CGPointMake(1, 1);
        [header.layer addSublayer:gradient];
    }
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(10, 22, kWQMMiniWidth - 20, 16)];
    title.text = name;
    title.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    title.textColor = colors ? UIColor.whiteColor : UIColor.labelColor;
    [header addSubview:title];
    [face addSubview:header];
    for (NSInteger row = 0; row < rows; row++) {
        UIView *line = [[UIView alloc] initWithFrame:CGRectMake(8, headerHeight + 6 + row * 32, kWQMMiniWidth - 16, 26)];
        line.backgroundColor = UIColor.tertiarySystemFillColor;
        line.layer.cornerRadius = 8;
        [face addSubview:line];
    }
    // The app's name above its card, as in the switcher.
    UILabel *caption = [[UILabel alloc] initWithFrame:CGRectMake(4, -34, kWQMMiniWidth + 60, 24)];
    caption.text = name;
    caption.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    caption.textColor = UIColor.whiteColor;
    [card addSubview:caption];
    return card;
}

- (void)updateFirstStep
{
    NSString *text = _homeButton ? WQML(@"CLOSE_GUIDE_STEP_1_HOME", @"连按两次主屏幕按钮")
                                 : WQML(@"CLOSE_GUIDE_STEP_1", @"从底部上滑，在中间停一下");
    _firstStep.attributedText = [self boldText:text bold:@[_homeButton ? WQML(@"CLOSE_GUIDE_STEP_1_HOME_BOLD", @"连按两次")
                                                                      : WQML(@"CLOSE_GUIDE_STEP_1_BOLD", @"上滑")]];
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    if (!self.window) return;
    BOOL home = self.window.safeAreaInsets.bottom <= 0;
    if (home != _homeButton) {
        _homeButton = home;
        [self updateFirstStep];
        if (_animating) { [self stopAnimating]; [self startAnimating]; }
    }
}

- (void)stopAnimating
{
    _animating = NO;
    for (UIView *view in @[_me, _target, _other, _finger, _closed]) [view.layer removeAllAnimations];
    for (UIView *step in _steps) [step.layer removeAllAnimations];
}

- (void)startAnimating
{
    [self stopAnimating];
    _animating = YES;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        // One still frame, the app being swiped away, every step readable.
        _me.layer.transform = WQMCard(0.76, 0, 0.68).CATransform3DValue;
        _target.layer.transform = WQMCard(0, -0.5, 0.68).CATransform3DValue;
        _target.alpha = 0.6;
        _other.layer.transform = WQMCard(-0.76, 0, 0.68).CATransform3DValue;
        _finger.center = WQMPoint(50, 38).CGPointValue;
        _finger.alpha = 1;
        for (UIView *step in _steps) step.alpha = 1;
        return;
    }
    [_me.layer addAnimation:WQMLoop(@"transform", @[@0, @0.08, @0.20, @0.24, @0.36, @0.56, @0.64, @0.70, @0.80, @1],
        @[WQMCard(0, 0, 1), WQMCard(0, 0, 1), WQMCard(0, 0, 0.68), WQMCard(0, 0, 0.68), WQMCard(0.76, 0, 0.68),
          WQMCard(0.76, 0, 0.68), WQMCard(0, 0, 0.68), WQMCard(0, 0, 0.68), WQMCard(0, 0, 1), WQMCard(0, 0, 1)]) forKey:@"guide"];
    [_target.layer addAnimation:WQMLoop(@"transform", @[@0, @0.08, @0.20, @0.24, @0.36, @0.45, @0.56, @1],
        @[WQMCard(-1.5, 0, 0.68), WQMCard(-1.5, 0, 0.68), WQMCard(-0.76, 0, 0.68), WQMCard(-0.76, 0, 0.68),
          WQMCard(0, 0, 0.68), WQMCard(0, 0, 0.68), WQMCard(0, -1.35, 0.68), WQMCard(0, -1.35, 0.68)]) forKey:@"guide"];
    [_target.layer addAnimation:WQMLoop(@"opacity", @[@0, @0.45, @0.56, @1], @[@1, @1, @0, @0]) forKey:@"fade"];
    [_other.layer addAnimation:WQMLoop(@"transform", @[@0, @0.08, @0.20, @0.24, @0.36, @0.70, @0.80, @1],
        @[WQMCard(-2.3, 0, 0.68), WQMCard(-2.3, 0, 0.68), WQMCard(-1.52, 0, 0.68), WQMCard(-1.52, 0, 0.68),
          WQMCard(-0.76, 0, 0.68), WQMCard(-0.76, 0, 0.68), WQMCard(-1.6, 0, 0.68), WQMCard(-1.6, 0, 0.68)]) forKey:@"guide"];

    // The finger: swipe up and pause (or double press), swipe across, swipe the app up, tap back.
    NSArray *times, *positions, *opacities, *scales;
    if (_homeButton) {
        times = @[@0, @0.03, @0.06, @0.09, @0.12, @0.15, @0.18, @0.23, @0.26, @0.36, @0.39, @0.42, @0.45, @0.56, @0.59, @0.64, @0.67, @0.69, @0.71, @0.74, @1];
        positions = @[WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 96),
                      WQMPoint(32, 52), WQMPoint(32, 52), WQMPoint(76, 52), WQMPoint(76, 52), WQMPoint(50, 58), WQMPoint(50, 58),
                      WQMPoint(50, 10), WQMPoint(50, 10), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50)];
        opacities = @[@0, @1, @1, @1, @1, @1, @0, @0, @1, @1, @0, @0, @1, @1, @0, @0, @1, @1, @1, @0, @0];
        scales = @[@1, @1, @0.72, @1, @0.72, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @0.78, @1, @1, @1];
    } else {
        times = @[@0, @0.05, @0.20, @0.24, @0.26, @0.36, @0.39, @0.42, @0.45, @0.56, @0.59, @0.64, @0.67, @0.69, @0.71, @0.74, @1];
        positions = @[WQMPoint(50, 96), WQMPoint(50, 96), WQMPoint(50, 52), WQMPoint(50, 52), WQMPoint(32, 52), WQMPoint(76, 52),
                      WQMPoint(76, 52), WQMPoint(50, 58), WQMPoint(50, 58), WQMPoint(50, 10), WQMPoint(50, 10), WQMPoint(50, 50),
                      WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50), WQMPoint(50, 50)];
        opacities = @[@0, @1, @1, @1, @1, @1, @0, @0, @1, @1, @0, @0, @1, @1, @1, @0, @0];
        scales = @[@1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @1, @0.78, @1, @1, @1];
    }
    [_finger.layer addAnimation:WQMLoop(@"position", times, positions) forKey:@"position"];
    [_finger.layer addAnimation:WQMLoop(@"opacity", times, opacities) forKey:@"opacity"];
    [_finger.layer addAnimation:WQMLoop(@"transform.scale", times, scales) forKey:@"scale"];
    [_closed.layer addAnimation:WQMLoop(@"opacity", @[@0, @0.81, @0.85, @0.95, @0.99, @1], @[@0, @0, @1, @1, @0, @0]) forKey:@"closed"];

    // Steps light up with the finger: 1 → 2 (find and swipe away) → 3.
    NSArray<NSArray<NSNumber *> *> *spans = @[@[@0.03, @0.05, @0.23, @0.25], @[@0.23, @0.25, @0.61, @0.63], @[@0.61, @0.63, @0.95, @0.97]];
    for (NSUInteger index = 0; index < _steps.count; index++) {
        NSArray<NSNumber *> *span = spans[index];
        [_steps[index].layer addAnimation:WQMLoop(@"opacity", @[@0, span[0], span[1], span[2], span[3], @1],
                                                  @[@0.42, @0.42, @1, @1, @0.42, @0.42]) forKey:@"step"];
        CAKeyframeAnimation *fill = WQMLoop(@"backgroundColor", @[@0, span[0], span[1], span[2], span[3], @1],
            @[(id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor, (id)UIColor.systemBackgroundColor.CGColor,
              (id)UIColor.systemBackgroundColor.CGColor, (id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor]);
        [_steps[index].layer addAnimation:fill forKey:@"fill"];
    }
}

@end
