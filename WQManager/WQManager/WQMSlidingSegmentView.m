#import "WQMSlidingSegmentView.h"
#import "WQMTheme.h"

@implementation WQMSlidingSegmentView {
    NSMutableArray<UIButton *> *_buttons;
    UIView *_pill;
    UIStackView *_stack;
    BOOL _placed;
}

- (instancetype)initWithTitles:(NSArray<NSString *> *)titles
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = WQMSoftFillColor();
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _pill = [UIView new];
        _pill.userInteractionEnabled = NO;
        _pill.layer.cornerCurve = kCACornerCurveContinuous;
        _pill.layer.shadowColor = UIColor.blackColor.CGColor;
        _pill.layer.shadowOffset = CGSizeMake(0, 1);
        _pill.layer.shadowRadius = 3;
        [self addSubview:_pill];

        _buttons = [NSMutableArray new];
        for (NSUInteger index = 0; index < titles.count; index++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
            button.titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
                scaledFontForFont:[UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold] maximumPointSize:22];
            button.titleLabel.adjustsFontForContentSizeCategory = YES;
            button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
            [button setTitle:titles[index] forState:UIControlStateNormal];
            button.tag = (NSInteger)index;
            [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [_buttons addObject:button];
        }
        _stack = [[UIStackView alloc] initWithArrangedSubviews:_buttons];
        _stack.distribution = UIStackViewDistributionFillEqually;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [_stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:3],
            [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:3],
            [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-3],
            [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:38],
        ]];
        self.isAccessibilityElement = NO;
        self.accessibilityContainerType = UIAccessibilityContainerTypeSemanticGroup;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMSlidingSegmentView *view, __unused UITraitCollection *previous) { [view updateColors]; }];
        [self updateColors];
    }
    return self;
}

- (void)setOnCard:(BOOL)onCard
{
    _onCard = onCard;
    [self updateColors];
}

- (void)updateColors
{
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    _pill.backgroundColor = dark ? [UIColor colorWithWhite:0.23 alpha:1]
                                 : (_onCard ? UIColor.systemBackgroundColor : UIColor.whiteColor);
    _pill.layer.shadowOpacity = dark ? 0 : 0.12;
    for (UIButton *button in _buttons) {
        BOOL on = (NSUInteger)button.tag == _selectedIndex;
        [button setTitleColor:on ? UIColor.labelColor : UIColor.secondaryLabelColor forState:UIControlStateNormal];
        button.accessibilityTraits = on ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
    }
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height / 2;
    if (!_placed || !_pill.layer.animationKeys.count) [self placePill];
    _placed = YES;
}

- (void)placePill
{
    [_stack layoutIfNeeded];
    if (_selectedIndex >= _buttons.count) return;
    CGRect frame = [self convertRect:_buttons[_selectedIndex].frame fromView:_stack];
    _pill.frame = frame;
    _pill.layer.cornerRadius = frame.size.height / 2;
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex animated:(BOOL)animated
{
    if (selectedIndex >= _buttons.count) return;
    _selectedIndex = selectedIndex;
    [self updateColors];
    if (!animated || WQMTheme.shouldReduceMotion || !self.window) {
        [self placePill];
        return;
    }
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ [self placePill]; } completion:nil];
}

- (void)setTitle:(NSString *)title atIndex:(NSUInteger)index
{
    if (index >= _buttons.count) return;
    [_buttons[index] setTitle:title forState:UIControlStateNormal];
}

/// Each choice is findable as "<identifier>.<index>".
- (void)setAccessibilityIdentifier:(NSString *)accessibilityIdentifier
{
    [super setAccessibilityIdentifier:accessibilityIdentifier];
    for (UIButton *button in _buttons) {
        button.accessibilityIdentifier = accessibilityIdentifier.length
            ? [NSString stringWithFormat:@"%@.%ld", accessibilityIdentifier, (long)button.tag] : nil;
    }
}

- (void)tapped:(UIButton *)button
{
    NSUInteger index = (NSUInteger)button.tag;
    if (index == _selectedIndex) return;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    [self setSelectedIndex:index animated:YES];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

@end
