#import "WQMCleanerRowCell.h"
#import "WQMAppIconView.h"
#import "WQMBackupListCells.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQMFileAccessMark.h"

#pragma mark - App row

@implementation WQMCleanerOptionControl {
    UILabel *_name;
    UILabel *_path;
    UILabel *_size;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _check = [[WQMCleanCheckView alloc] initWithDiameter:20];
        _name = [UILabel new];
        _name.font = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
        _name.adjustsFontForContentSizeCategory = YES;
        _name.numberOfLines = 0;
        _name.lineBreakMode = NSLineBreakByCharWrapping;
        _path = [UILabel new];
        _path.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption2]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular] maximumPointSize:20];
        _path.adjustsFontForContentSizeCategory = YES;
        _path.textColor = UIColor.secondaryLabelColor;
        _path.numberOfLines = 0;
        _path.lineBreakMode = NSLineBreakByCharWrapping;
        _size = [UILabel new];
        _size.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _size.adjustsFontForContentSizeCategory = YES;
        _size.textColor = UIColor.secondaryLabelColor;
        [_size setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_size setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _path]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[_check, texts, _size]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.userInteractionEnabled = NO;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:9],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"cleaner.item.option";
    }
    return self;
}

- (void)setTarget:(WQMCleanTarget *)target
{
    _target = target;
    _name.text = WQMCleanTargetName(target);
    // A place the scan could not read fully is marked like any other
    // no-access row: greyed, with the wording in the subtitle.
    _name.textColor = target.limited ? UIColor.secondaryLabelColor : UIColor.labelColor;
    _path.text = WQMSubtitleWithNoAccess(target.relativePath, target.limited);
    _size.text = target.bytesKnown ? WQMFormatBytes(target.bytes) : WQML(@"UNKNOWN", @"未知");
    _check.state = target.selected ? WQMCleanCheckOn : WQMCleanCheckOff;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _name.text, _size.text,
                               target.selected ? WQML(@"SELECTED", @"已选择") : WQML(@"NOT_SELECTED", @"未选择")];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

@implementation WQMCleanerRowControl
@end

@implementation WQMCleanerRowCell {
    UIView *_card;
    WQMCleanerRowControl *_rowControl;
    WQMCleanCheckView *_check;
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIView *_sizeCapsule;
    UIButton *_expandButton;
    UIStackView *_options;
    UIStackView *_topRow;
    WQMCleanItem *_item;
    BOOL _expanded;
    WQMCleanRowPhase _phase;
    CALayer *_sweepHost;
    CAGradientLayer *_sweep;
    WQMMotionCounter *_sizeCounter;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _card = [UIView new];
        _card.backgroundColor = WQMSoftFillColor();
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        _rowControl = [WQMCleanerRowControl new];
        _rowControl.isAccessibilityElement = YES;
        _rowControl.accessibilityTraits = UIAccessibilityTraitButton;
        _rowControl.accessibilityIdentifier = @"cleaner.item";
        [_rowControl addTarget:self action:@selector(rowTapped) forControlEvents:UIControlEventTouchUpInside];
        [_rowControl addTarget:self action:@selector(rowPressed) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [_rowControl addTarget:self action:@selector(rowReleased) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];

        _check = [[WQMCleanCheckView alloc] initWithDiameter:24];
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.numberOfLines = 0;
        _nameLabel.lineBreakMode = NSLineBreakByCharWrapping;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 3;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _sizeLabel = [UILabel new];
        _sizeLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold] maximumPointSize:26];
        _sizeLabel.adjustsFontForContentSizeCategory = YES;
        _sizeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sizeCapsule = [UIView new];
        _sizeCapsule.backgroundColor = UIColor.systemBackgroundColor;
        _sizeCapsule.layer.cornerRadius = 20;
        _sizeCapsule.layer.cornerCurve = kCACornerCurveContinuous;
        [_sizeCapsule addSubview:_sizeLabel];
        [_sizeCapsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeCapsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_check, _disc, texts, _sizeCapsule]];
        _topRow.spacing = 12;
        _topRow.alignment = UIStackViewAlignmentCenter;
        _topRow.userInteractionEnabled = NO;
        _topRow.translatesAutoresizingMaskIntoConstraints = NO;
        [_rowControl addSubview:_topRow];

        UIButtonConfiguration *expand = [UIButtonConfiguration plainButtonConfiguration];
        expand.image = [UIImage systemImageNamed:@"chevron.down"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]];
        expand.baseForegroundColor = UIColor.secondaryLabelColor;
        expand.contentInsets = NSDirectionalEdgeInsetsZero;
        _expandButton = [UIButton buttonWithConfiguration:expand primaryAction:nil];
        _expandButton.accessibilityIdentifier = @"cleaner.item.expand";
        [_expandButton addTarget:self action:@selector(expandTapped) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[_rowControl, _expandButton]];
        head.spacing = 0;
        head.alignment = UIStackViewAlignmentFill;
        _options = [UIStackView new];
        _options.axis = UILayoutConstraintAxisVertical;
        _options.spacing = 6;
        UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[head, _options]];
        body.axis = UILayoutConstraintAxisVertical;
        body.spacing = 6;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:body];

        NSLayoutConstraint *fill = [_card.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_card.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [body.topAnchor constraintEqualToAnchor:_card.topAnchor constant:9],
            [body.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:12],
            [body.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-6],
            [body.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-9],
            [_topRow.topAnchor constraintEqualToAnchor:_rowControl.topAnchor],
            [_topRow.leadingAnchor constraintEqualToAnchor:_rowControl.leadingAnchor],
            [_topRow.trailingAnchor constraintEqualToAnchor:_rowControl.trailingAnchor],
            [_topRow.bottomAnchor constraintEqualToAnchor:_rowControl.bottomAnchor],
            [_sizeLabel.topAnchor constraintEqualToAnchor:_sizeCapsule.topAnchor constant:11],
            [_sizeLabel.bottomAnchor constraintEqualToAnchor:_sizeCapsule.bottomAnchor constant:-11],
            [_sizeLabel.leadingAnchor constraintEqualToAnchor:_sizeCapsule.leadingAnchor constant:12],
            [_sizeLabel.trailingAnchor constraintEqualToAnchor:_sizeCapsule.trailingAnchor constant:-12],
            [_expandButton.widthAnchor constraintEqualToConstant:36],
            [_rowControl.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        ]];
    }
    return self;
}

- (void)configureWithItem:(WQMCleanItem *)item expanded:(BOOL)expanded interactive:(BOOL)interactive
{
    [_sizeCounter stop];
    _item = item;
    _expanded = expanded;
    _rowControl.accessibilityIdentifier = @"cleaner.item";
    [_disc setBundleIdentifier:item.bundleIdentifier displayName:item.name];
    _nameLabel.text = item.name ?: item.bundleIdentifier;
    NSArray<WQMCleanTarget *> *targets = WQMCleanVisibleTargets(item);
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    for (WQMCleanTarget *target in targets) {
        [parts addObject:[NSString stringWithFormat:@"%@ %@", WQMCleanTargetName(target),
                          target.bytesKnown ? WQMFormatBytes(target.bytes) : WQML(@"UNKNOWN", @"未知")]];
    }
    _detailLabel.text = parts.count ? [parts componentsJoinedByString:@" · "] : WQML(@"CLEAN_NO_CACHES_SHORT", @"暂无缓存");
    WQMCleanCheckState state = WQMCleanItemCheckState(item);
    _check.state = state;
    _sizeLabel.text = WQMFormatBytes(item.bytes);
    _sizeLabel.textColor = state == WQMCleanCheckOff ? UIColor.secondaryLabelColor : UIColor.labelColor;
    _rowControl.enabled = interactive;
    _expandButton.enabled = interactive;
    // The arrow only when there is more than one place to choose between.
    // Keep the 36pt slot even with nothing to expand, so every row's
    // size capsule lines up on the right.
    _expandButton.alpha = targets.count < 2 ? 0 : 1;
    _expandButton.userInteractionEnabled = targets.count >= 2;
    _expandButton.transform = expanded ? CGAffineTransformMakeRotation(M_PI) : CGAffineTransformIdentity;
    _expandButton.accessibilityLabel = expanded ? WQML(@"CLEAN_COLLAPSE", @"收起缓存与临时目录")
                                                : WQML(@"CLEAN_EXPAND", @"展开缓存与临时目录");

    for (UIView *view in _options.arrangedSubviews) [view removeFromSuperview];
    if (expanded && targets.count >= 2) {
        for (WQMCleanTarget *target in targets) {
            WQMCleanerOptionControl *option = [WQMCleanerOptionControl new];
            option.target = target;
            option.enabled = interactive;
            [option addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_options addArrangedSubview:option];
        }
    }
    _options.hidden = _options.arrangedSubviews.count == 0;

    BOOL large = WQMCleanLargeText(self.traitCollection);
    _topRow.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _topRow.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _detailLabel.numberOfLines = 0;
    _detailLabel.lineBreakMode = NSLineBreakByCharWrapping;

    NSString *stateText = state == WQMCleanCheckOn ? WQML(@"SELECTED", @"已选择")
        : state == WQMCleanCheckPartial ? WQML(@"CLEAN_PARTLY_SELECTED", @"部分选择") : WQML(@"NOT_SELECTED", @"未选择");
    _rowControl.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@，%@",
                                      _nameLabel.text, _sizeLabel.text, _detailLabel.text, stateText];
    _rowControl.accessibilityTraits = UIAccessibilityTraitButton | (state != WQMCleanCheckOff ? UIAccessibilityTraitSelected : 0);
    [self applyPhase];
}

- (WQMCleanCheckState)checkState
{
    return _check.state;
}

#pragma mark Motion

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (_sweepHost) [self layoutSweep];
}

- (void)setPhase:(WQMCleanRowPhase)phase animated:(BOOL)animated
{
    BOOL changed = _phase != phase;
    _phase = phase;
    [self applyPhase];
    if (!animated || !changed || phase != WQMCleanRowPhaseDone || WQMTheme.shouldReduceMotion || !self.window) return;
    [_check pop];
    UILabel *size = _sizeLabel;
    [UIView performWithoutAnimation:^{
        size.alpha = 0;
        size.transform = CGAffineTransformMakeTranslation(0, 5);
    }];
    WQMMotionAnimate(0.26, 0, ^{
        size.alpha = 1;
        size.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)applyPhase
{
    BOOL working = _phase == WQMCleanRowPhaseWorking, done = _phase == WQMCleanRowPhaseDone;
    _card.layer.borderWidth = working ? 1.5 : 0;
    _card.layer.borderColor = [WQMCleanSweepColor() colorWithAlphaComponent:0.55].CGColor;
    _check.done = done;
    // The capsule says "已清理" only while the row is done; a reused row gets its size back.
    if (done) {
        _sizeLabel.text = WQML(@"CLEAN_ROW_DONE", @"已清理");
        _sizeLabel.textColor = UIColor.systemGreenColor;
    } else if (_item) {
        _sizeLabel.text = WQMFormatBytes(_item.bytes);
        _sizeLabel.textColor = _check.state == WQMCleanCheckOff ? UIColor.secondaryLabelColor : UIColor.labelColor;
    }
    [self setSweeping:working];
}

/// A band of light crossing the card, over and over, for as long as the app is being cleaned.
- (void)setSweeping:(BOOL)sweeping
{
    if (!sweeping) {
        [_sweep removeAllAnimations];
        _sweepHost.hidden = YES;
        return;
    }
    if (WQMTheme.shouldReduceMotion) return;
    if (!_sweepHost) {
        _sweepHost = [CALayer layer];
        _sweepHost.masksToBounds = YES;
        _sweepHost.cornerRadius = _card.layer.cornerRadius;
        _sweepHost.cornerCurve = kCACornerCurveContinuous;
        _sweep = [CAGradientLayer layer];
        _sweep.startPoint = CGPointMake(0, 0.5);
        _sweep.endPoint = CGPointMake(1, 0.5);
        UIColor *light = [WQMCleanSweepColor() colorWithAlphaComponent:0.26];
        _sweep.colors = @[(id)[light colorWithAlphaComponent:0].CGColor, (id)light.CGColor,
                          (id)[light colorWithAlphaComponent:0].CGColor];
        [_sweepHost addSublayer:_sweep];
        // Under the row's text and icons, over the card's own grey.
        [_card.layer insertSublayer:_sweepHost atIndex:0];
    }
    _sweepHost.hidden = NO;
    [self layoutIfNeeded];
    [self layoutSweep];
}

- (void)layoutSweep
{
    CGRect bounds = _card.bounds;
    if (bounds.size.width <= 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _sweepHost.frame = bounds;
    CGFloat width = bounds.size.width * 0.46;
    _sweep.bounds = CGRectMake(0, 0, width, bounds.size.height);
    _sweep.position = CGPointMake(-width / 2, bounds.size.height / 2);
    [CATransaction commit];
    if (_sweepHost.hidden || [_sweep animationForKey:@"wqm.sweep"]) return;
    CABasicAnimation *cross = [CABasicAnimation animationWithKeyPath:@"position.x"];
    cross.fromValue = @(-width / 2);
    cross.toValue = @(bounds.size.width + width / 2);
    cross.duration = 0.76;
    cross.repeatCount = HUGE_VALF;
    cross.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sweep addAnimation:cross forKey:@"wqm.sweep"];
}

- (void)countSizeDownOver:(NSTimeInterval)duration
{
    if (WQMTheme.shouldReduceMotion || !self.window || !_item) return;
    unsigned long long from = _item.bytes, cleaned = MIN(from, _item.selectedBytes);
    __weak UILabel *label = _sizeLabel;
    if (!_sizeCounter) _sizeCounter = [WQMMotionCounter new];
    [_sizeCounter countFrom:(double)from to:(double)(from - cleaned) duration:duration update:^(double value, __unused BOOL finished) {
        label.text = WQMFormatBytes((unsigned long long)value);
    }];
}

- (void)playCheckChange
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    [_check pop];
    UIView *capsule = _sizeCapsule;
    [UIView performWithoutAnimation:^{ capsule.transform = CGAffineTransformMakeScale(0.92, 0.92); }];
    [UIView animateWithDuration:0.36 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ capsule.transform = CGAffineTransformIdentity; } completion:nil];
}

- (void)playEntranceWithDelay:(NSTimeInterval)delay
{
    WQMMotionRiseIn(_card, 0.52, delay);
}

- (UITargetedPreview *)targetedCardPreview
{
    [self layoutIfNeeded];
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:_card.frame
                                                        cornerRadius:_card.layer.cornerRadius];
    return [[UITargetedPreview alloc] initWithView:self parameters:parameters];
}

/// Listed explicitly so the places appear to VoiceOver as soon as the row opens.
- (NSArray *)accessibilityElements
{
    NSMutableArray *elements = [NSMutableArray arrayWithObject:_rowControl];
    if (_expandButton.alpha > 0) [elements addObject:_expandButton];
    if (!_options.hidden) [elements addObjectsFromArray:_options.arrangedSubviews];
    return elements;
}

- (void)rowPressed
{
    WQMMotionPress(_card, YES);
}

- (void)rowReleased
{
    WQMMotionPress(_card, NO);
}

- (void)rowTapped
{
    if (!_item.eligible) return;
    // Partly picked counts as picked: a tap drops the whole app.
    _item.selected = WQMCleanItemCheckState(_item) == WQMCleanCheckOff;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    if (self.changeHandler) self.changeHandler();
}

- (void)optionTapped:(WQMCleanerOptionControl *)option
{
    option.target.selected = !option.target.selected;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    if (self.changeHandler) self.changeHandler();
}

- (void)expandTapped
{
    if (self.expandHandler) self.expandHandler();
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _card]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
    _phase = WQMCleanRowPhaseIdle;
    [_sizeCounter stop];
    [_sweep removeAllAnimations];
    _sweepHost.hidden = YES;
    _card.layer.borderWidth = 0;
    _sizeLabel.alpha = 1;
    _sizeLabel.transform = CGAffineTransformIdentity;
    _sizeCapsule.transform = CGAffineTransformIdentity;
    _expandButton.transform = CGAffineTransformIdentity;
}

@end

#pragma mark - Apps that cannot be cleaned

@implementation WQMCleanerLimitedCell {
    UIView *_box;
    UIStackView *_icons;
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _box = [UIView new];
        _box.layer.cornerRadius = 22;
        _box.layer.cornerCurve = kCACornerCurveContinuous;
        _box.layer.borderWidth = 1;
        _box.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_box];
        _icons = [UIStackView new];
        _icons.spacing = -4;
        [_icons setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _label = [UILabel new];
        _label.numberOfLines = 0;
        _label.lineBreakMode = NSLineBreakByCharWrapping;
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[_icons, _label, chevron]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_box addSubview:row];
        NSLayoutConstraint *fill = [_box.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_box.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
            [_box.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_box.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_box.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [row.topAnchor constraintEqualToAnchor:_box.topAnchor constant:12],
            [row.leadingAnchor constraintEqualToAnchor:_box.leadingAnchor constant:14],
            [row.trailingAnchor constraintEqualToAnchor:_box.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:_box.bottomAnchor constant:-12],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanerLimitedCell *cell, __unused UITraitCollection *previous) {
            cell->_box.layer.borderColor = [WQMHairlineColor() resolvedColorWithTraitCollection:cell.traitCollection].CGColor;
        }];
        _box.layer.borderColor = [WQMHairlineColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"cleaner.limited";
    }
    return self;
}

- (void)configureWithItems:(NSArray<WQMCleanItem *> *)items
{
    for (UIView *view in _icons.arrangedSubviews) [view removeFromSuperview];
    for (WQMCleanItem *item in [items subarrayWithRange:NSMakeRange(0, MIN(items.count, 3))]) {
        WQMAppIconView *icon = [[WQMAppIconView alloc] initWithSide:22];
        icon.cornerRatio = 5.0 / 22;
        [icon showBundleIdentifier:item.bundleIdentifier displayName:item.name];
        icon.alpha = 0.7;
        [_icons addArrangedSubview:icon];
    }
    NSString *title = [NSString stringWithFormat:WQML(@"CLEAN_LIMITED_COUNT", @"%lu 个 App 不可清理"), (unsigned long)items.count];
    NSMutableOrderedSet<NSString *> *reasons = [NSMutableOrderedSet new];
    for (WQMCleanItem *item in items) [reasons addObject:item.limitedReason ?: WQML(@"CLEAN_NOT_ELIGIBLE", @"不可清理")];
    NSString *detail = [reasons.array componentsJoinedByString:@"、"];
    UIFont *bold = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
    UIFont *regular = WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    // These apps' caches could not be read: greyed, with the lock and the
    // no-access wording ahead of the detailed reason.
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    NSString *subtitle = [NSString stringWithFormat:@"%@ · %@", WQMNoAccessText(), detail];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:subtitle] attributes:@{
        NSFontAttributeName: regular, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _label.attributedText = text;
    self.accessibilityLabel = text.string;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    [WQMTheme animatePress:_box pressed:highlighted];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _box]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end
