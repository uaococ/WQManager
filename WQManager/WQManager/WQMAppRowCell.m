#import "WQMAppRowCell.h"
#import "WQMAppModel.h"
#import "WQMAppIconView.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// What a row is known by, across reloads.
NSString *WQMAppsRowKey(WQMAppModel *app)
{
    return app.bundleIdentifier.length ? app.bundleIdentifier : (app.containerPath ?: @"");
}

@implementation WQMAppRowCell {
    UIView *_card;
    UIView *_disc;
    WQMAppIconView *_icon;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_markLabel;
    UIView *_capsule;
    UILabel *_sizeLabel;
    UILabel *_growthLabel;
    UIStackView *_row;
    UIStackView *_trail;
    UIStackView *_texts;
    WQMMotionCounter *_sizeCounter;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _card = [UIView new];
        _card.backgroundColor = WQMSoftFillColor();
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        _disc = [UIView new];
        _disc.backgroundColor = UIColor.systemBackgroundColor;
        _disc.layer.cornerRadius = 24;
        _disc.translatesAutoresizingMaskIntoConstraints = NO;
        // The icon looks after itself: a shimmer while it loads, then it pops in.
        _icon = [[WQMAppIconView alloc] initWithSide:30];
        _icon.cornerRatio = 8.0 / 30;
        _icon.showsLoadingPlaceholder = YES;
        [_disc addSubview:_icon];

        _nameLabel = [UILabel new];
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.numberOfLines = 2;
        _detailLabel = [UILabel new];
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        // The bundle ID gives way first (middle-truncated in -configureWithApp:):
        // it must never squeeze the size capsule on the trailing side.
        [_detailLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                      forAxis:UILayoutConstraintAxisHorizontal];
        // The bundle ID takes whatever room the fixed-width size capsule
        // leaves: it neither hugs its full text (which stretched the
        // capsule row by row) nor gives up early.
        [_detailLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                        forAxis:UILayoutConstraintAxisHorizontal];
        [_nameLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [_nameLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        _texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        _texts.axis = UILayoutConstraintAxisVertical;
        _texts.spacing = 4;

        UIStackView *textColumn = [[UIStackView alloc] initWithArrangedSubviews:@[_texts]];
        textColumn.axis = UILayoutConstraintAxisVertical;
        // Fill, not Leading: with Leading the column was only as wide as the
        // app name, so a short name squeezed the bundle ID into
        // middle-truncation despite the empty space beside the capsule.
        textColumn.alignment = UIStackViewAlignmentFill;
        textColumn.spacing = 10;

        _markLabel = [UILabel new];
        _markLabel.textAlignment = NSTextAlignmentCenter;
        _markLabel.isAccessibilityElement = NO;
        [_markLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _capsule = [UIView new];
        _capsule.backgroundColor = UIColor.systemBackgroundColor;
        _capsule.layer.cornerRadius = 24;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _sizeLabel = [UILabel new];
        _sizeLabel.textAlignment = NSTextAlignmentCenter;
        _growthLabel = [UILabel new];
        _growthLabel.textAlignment = NSTextAlignmentCenter;
        // The size figures are never compressed: the bundle ID truncates instead.
        for (UILabel *label in @[_sizeLabel, _growthLabel]) {
            [label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
            [label setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        }
        _growthLabel.textColor = UIColor.systemRedColor;
        UIStackView *values = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeLabel, _growthLabel]];
        values.axis = UILayoutConstraintAxisVertical;
        values.alignment = UIStackViewAlignmentCenter;
        values.spacing = 1;
        values.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:values];
        [_capsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_capsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [values setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        // One fixed width for every row, as it was: the capsule never
        // stretches or shrinks with the bundle ID beside it. 999, not
        // required, so accessibility text sizes can still widen it
        // instead of clipping the figures.
        NSLayoutConstraint *capsuleWidth = [_capsule.widthAnchor constraintEqualToConstant:104];
        capsuleWidth.priority = 999;
        capsuleWidth.active = YES;

        _trail = [[UIStackView alloc] initWithArrangedSubviews:@[_markLabel, _capsule]];
        _trail.spacing = 10;
        _trail.alignment = UIStackViewAlignmentCenter;
        [_trail setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_trail setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *lead = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, textColumn]];
        lead.spacing = 12;
        lead.alignment = UIStackViewAlignmentCenter;
        // The name and bundle ID take the spare width up to the size
        // capsule; the capsule stays as narrow as its text.
        [lead setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [textColumn setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [textColumn setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _row = [[UIStackView alloc] initWithArrangedSubviews:@[lead, _trail]];
        _row.spacing = 12;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:_row];

        NSLayoutConstraint *cardFill = [_card.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        cardFill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_card.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            cardFill,
            [_row.topAnchor constraintEqualToAnchor:_card.topAnchor constant:9],
            [_row.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:9],
            [_row.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-9],
            [_row.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-9],
            [_disc.widthAnchor constraintEqualToConstant:48],
            [_disc.heightAnchor constraintEqualToConstant:48],
            [_icon.centerXAnchor constraintEqualToAnchor:_disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:_disc.centerYAnchor],
            [_capsule.heightAnchor constraintGreaterThanOrEqualToConstant:48],
            [_capsule.widthAnchor constraintGreaterThanOrEqualToConstant:104],
            [values.topAnchor constraintGreaterThanOrEqualToAnchor:_capsule.topAnchor constant:6],
            [values.centerYAnchor constraintEqualToAnchor:_capsule.centerYAnchor],
            [values.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:12],
            [values.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-12],
        ]];
    }
    return self;
}

- (void)applyLayoutForTextSize
{
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    // No room beside the name at accessibility sizes: the mark and size go underneath.
    _row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
}

- (void)configureWithApp:(WQMAppModel *)app growth:(long long)growth
{
    [self applyLayoutForTextSize];
    [_sizeCounter stop];
    _appKey = [WQMAppsRowKey(app) copy];
    _shownBytes = app.dataSize;
    _showsSize = app.sizeKnown;
    _showsGrowth = growth > 0;
    self.accessibilityCustomActions = nil;
    _disc.hidden = NO;
    _trail.hidden = NO;
    [_icon showBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    _nameLabel.text = app.displayName ?: app.bundleIdentifier ?: WQML(@"UNKNOWN_APP", @"未知 App");
    _detailLabel.text = app.bundleIdentifier.length ? app.bundleIdentifier : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID");
    _detailLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular] maximumPointSize:22];
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _detailLabel.numberOfLines = large ? 0 : 1;
    _detailLabel.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;

    BOOL limited = !app.accessAvailable;
    NSString *growthText = growth > 0 ? [@"+" stringByAppendingString:WQMFormatBytes((unsigned long long)growth)] : nil;
    _markLabel.font = WQMScaledFont(14, UIFontWeightHeavy, UIFontTextStyleSubheadline, 26);
    _markLabel.text = limited ? @"!" : growthText ? @"↑" : @"";
    _markLabel.textColor = limited ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    _markLabel.hidden = _markLabel.text.length == 0;

    _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26));
    _sizeLabel.text = app.formattedSize;
    _sizeLabel.textColor = app.sizeKnown ? UIColor.labelColor : UIColor.secondaryLabelColor;
    _growthLabel.font = WQMScaledFont(10.5, UIFontWeightSemibold, UIFontTextStyleCaption2, 20);
    _growthLabel.text = growthText;
    _growthLabel.hidden = growthText == nil;

    self.accessibilityIdentifier = [@"app." stringByAppendingString:app.bundleIdentifier ?: @"unknown"];
    NSString *label = growthText
        ? [NSString stringWithFormat:WQML(@"APP_ROW_GROWTH_A11Y", @"%@，%@，较上次扫描 %@"),
           app.displayName, app.statusText, growthText]
        : [NSString stringWithFormat:@"%@，%@", app.displayName, app.statusText];
    self.accessibilityLabel = limited
        ? [NSString stringWithFormat:WQML(@"APP_ROW_LIMITED_A11Y", @"%@，访问受限"), label]
        : label;
}

/// The empty states: a symbol on the disc, a title and a hint, nothing on the trailing side.
- (void)configureMessage:(NSString *)title detail:(NSString *)detail symbol:(UIImage *)symbol
{
    [_sizeCounter stop];
    _appKey = nil;
    _showsSize = NO;
    _showsGrowth = NO;
    [self applyLayoutForTextSize];
    _trail.hidden = YES;
    _disc.hidden = NO;
    [_icon showImage:[symbol imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal]
         contentMode:UIViewContentModeCenter];
    _nameLabel.text = title;
    _detailLabel.text = detail;
    _detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _detailLabel.numberOfLines = 0;
    _detailLabel.lineBreakMode = NSLineBreakByWordWrapping;
}

- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status
{
    self.accessibilityCustomActions = nil;
    [self configureMessage:scanning ? WQML(@"SCANNING_APPS", @"正在扫描") : WQML(@"NO_APPS_FOUND", @"未找到 App")
                    detail:status.length ? status : WQML(@"APPS_EMPTY_HINT", @"下拉刷新或检查 App Group")
                    symbol:scanning ? [UIImage imageNamed:@"Scan"] : [UIImage systemImageNamed:@"rectangle.dashed"]];
    self.accessibilityIdentifier = scanning ? @"apps.loading" : @"apps.empty";
    self.accessibilityLabel = scanning
        ? WQML(@"SCANNING_APPS_A11Y", @"正在扫描应用")
        : WQML(@"NO_APPS_FOUND_A11Y", @"未找到应用");
}

- (void)configureEmptySearch
{
    self.accessibilityCustomActions = nil;
    [self configureMessage:WQML(@"APP_NO_MATCH", @"没有符合搜索的 App")
                    detail:WQML(@"APP_ADJUST_SEARCH", @"调整搜索条件")
                    symbol:[UIImage systemImageNamed:@"magnifyingglass"]];
    self.accessibilityIdentifier = @"apps.empty.search";
    self.accessibilityLabel = WQML(@"APP_NO_MATCH", @"没有符合搜索的 App");
}

- (void)playEntranceWithDelay:(NSTimeInterval)delay
{
    WQMMotionRiseIn(_card, 0.52, delay);
}

- (void)slideFromOffset:(CGFloat)offset delay:(NSTimeInterval)delay
{
    if (WQMTheme.shouldReduceMotion) return;
    // Added on top of whatever the card is doing, so a press or another slide is not cut short.
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    slide.fromValue = @(offset);
    slide.toValue = @0;
    slide.additive = YES;
    slide.duration = 0.48;
    slide.beginTime = CACurrentMediaTime() + delay;
    slide.fillMode = kCAFillModeBackwards;
    slide.timingFunction = WQMMotionEaseOutFunction();
    [_card.layer addAnimation:slide forKey:nil];
}

- (void)playAppearWithDelay:(NSTimeInterval)delay
{
    if (WQMTheme.shouldReduceMotion) return;
    UIView *card = _card;
    [UIView performWithoutAnimation:^{
        card.alpha = 0;
        card.transform = CGAffineTransformMakeScale(0.94, 0.94);
    }];
    WQMMotionAnimate(0.32, delay, ^{
        card.alpha = 1;
        card.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)countSizeFromBytes:(unsigned long long)bytes growthWasShown:(BOOL)growthWasShown
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    if (_showsGrowth && !growthWasShown) {
        UILabel *growth = _growthLabel;
        [UIView performWithoutAnimation:^{
            growth.alpha = 0;
            growth.transform = CGAffineTransformMakeTranslation(0, -4);
        }];
        WQMMotionAnimate(0.32, 0.2, ^{
            growth.alpha = 1;
            growth.transform = CGAffineTransformIdentity;
        }, nil);
    }
    if (!_showsSize || bytes == _shownBytes) return;
    NSString *final = _sizeLabel.text;
    __weak UILabel *label = _sizeLabel;
    if (!_sizeCounter) _sizeCounter = [WQMMotionCounter new];
    [_sizeCounter countFrom:(double)bytes to:(double)_shownBytes duration:0.6 update:^(double value, BOOL finished) {
        label.text = finished ? final : WQMFormatBytes((unsigned long long)value);
    }];
    // A ring leaves the capsule and fades: this is the size that changed.
    CALayer *ring = [CALayer layer];
    ring.frame = _capsule.bounds;
    ring.cornerRadius = _capsule.layer.cornerRadius;
    ring.cornerCurve = kCACornerCurveContinuous;
    ring.borderWidth = 2;
    ring.borderColor = [UIColor colorWithRed:0.64 green:0.44 blue:0.94 alpha:0.6].CGColor;
    ring.opacity = 0;
    [_capsule.layer addSublayer:ring];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [ring removeFromSuperlayer]; }];
    CABasicAnimation *spread = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    spread.fromValue = @1;
    spread.toValue = @1.22;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    CAAnimationGroup *flash = [CAAnimationGroup animation];
    flash.animations = @[spread, fade];
    flash.duration = 0.7;
    flash.timingFunction = WQMMotionEaseOutFunction();
    [ring addAnimation:flash forKey:@"flash"];
    [CATransaction commit];
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    if (WQMTheme.shouldReduceMotion) {
        [WQMTheme animatePress:_card pressed:highlighted];
        return;
    }
    WQMMotionPress(_card, highlighted);
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _card, _capsule]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
    self.accessibilityCustomActions = nil;
}

@end
