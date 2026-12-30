#import "WQMBackupListCells.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Helpers

// Rows are configured over and over; formatters are cached per language.
static NSDateFormatter *WQMBackupFormatter(NSString *key, void (^setup)(NSDateFormatter *formatter))
{
    static NSMutableDictionary<NSString *, NSDateFormatter *> *cache;
    static NSString *cachedLocaleIdentifier;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSLocale *locale = [WQMLanguageManager sharedManager].locale;
    NSString *localeIdentifier = locale.localeIdentifier ?: @"";
    if (![cachedLocaleIdentifier isEqualToString:localeIdentifier]) {
        [cache removeAllObjects];
        cachedLocaleIdentifier = localeIdentifier;
    }
    NSDateFormatter *formatter = cache[key];
    if (!formatter) {
        formatter = [NSDateFormatter new];
        formatter.locale = locale;
        setup(formatter);
        cache[key] = formatter;
    }
    return formatter;
}

NSString *WQMBackupClockText(NSDate *date)
{
    if (!date) return @"";
    return [WQMBackupFormatter(@"time", ^(NSDateFormatter *formatter) {
        formatter.dateStyle = NSDateFormatterNoStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    }) stringFromDate:date];
}

NSString *WQMBackupTimestampText(NSDate *date)
{
    if (!date) return @"";
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSString *time = WQMBackupClockText(date);
    if ([calendar isDateInToday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_TODAY_FORMAT", @"今天 %@"), time];
    }
    if ([calendar isDateInYesterday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_YESTERDAY_FORMAT", @"昨天 %@"), time];
    }
    BOOL sameYear = [calendar component:NSCalendarUnitYear fromDate:date] ==
                    [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
    NSString *template = sameYear ? @"MMMd" : @"yMMMd";
    NSString *day = [WQMBackupFormatter(template, ^(NSDateFormatter *formatter) {
        [formatter setLocalizedDateFormatFromTemplate:template];
    }) stringFromDate:date];
    return [NSString stringWithFormat:@"%@ %@", day, time];
}

NSString *WQMBackupDetailTimestampText(NSDate *date)
{
    if (!date) return @"";
    return [WQMBackupFormatter(@"medium-relative-date-time", ^(NSDateFormatter *formatter) {
        formatter.dateStyle = NSDateFormatterMediumStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
        formatter.doesRelativeDateFormatting = YES;
    }) stringFromDate:date];
}

static UILabel *WQMBackupLabel(UIFont *font, UIColor *color)
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

static BOOL WQMBackupLargeText(UITraitCollection *traits)
{
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

#pragma mark - Icon disc

/// The skeleton's two tones, a step apart in light and in dark.
/// An app icon on a round disc: the icon itself is a WQMAppIconView, which asks for it and
/// keeps it up to date.
@implementation WQMBackupIconDisc

- (instancetype)initWithDiameter:(CGFloat)diameter iconSide:(CGFloat)side
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        self.layer.cornerRadius = diameter / 2;
        self.userInteractionEnabled = NO;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = [[WQMAppIconView alloc] initWithSide:side];
        _iconView.cornerRatio = 0.24;
        [self addSubview:_iconView];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
            [_iconView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)setBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    _iconView.showsLoadingPlaceholder = NO;
    [_iconView showBundleIdentifier:bundleIdentifier displayName:displayName];
}

- (void)showIconForBundleIdentifier:(NSString *)bundleIdentifier
                        displayName:(NSString *)displayName
                           animated:(BOOL)animated
{
    _iconView.showsLoadingPlaceholder = YES;
    [_iconView showBundleIdentifier:bundleIdentifier displayName:displayName];
}

@end

#pragma mark - Card rows

@implementation WQMBackupCardRowCell {
    NSLayoutConstraint *_cardTop, *_cardBottom;
    NSLayoutConstraint *_bodyTop, *_bodyLeading, *_bodyTrailing, *_bodyBottom;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;

        _cardView = [UIView new];
        _cardView.backgroundColor = WQMSoftFillColor();
        _cardView.layer.cornerRadius = [self cornerRadius];
        _cardView.layer.cornerCurve = kCACornerCurveContinuous;
        _cardView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_cardView];
        _body = [UIView new];
        _body.translatesAutoresizingMaskIntoConstraints = NO;
        [_cardView addSubview:_body];
        _pressView = _cardView;

        NSLayoutConstraint *fill = [_cardView.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        _cardTop = [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor];
        _cardBottom = [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor];
        _bodyTop = [_body.topAnchor constraintEqualToAnchor:_cardView.topAnchor];
        _bodyLeading = [_body.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor];
        _bodyTrailing = [_cardView.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor];
        _bodyBottom = [_cardView.bottomAnchor constraintEqualToAnchor:_body.bottomAnchor];
        [NSLayoutConstraint activateConstraints:@[
            [_cardView.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_cardView.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill, _cardTop, _cardBottom, _bodyTop, _bodyLeading, _bodyTrailing, _bodyBottom,
        ]];
        self.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
    }
    return self;
}

- (CGFloat)cornerRadius { return 30; }
- (CGFloat)bottomGap { return 12; }

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(edges & WQMBackupCardEdgeTop ? 10 : 0, 10,
                                       edges & WQMBackupCardEdgeBottom ? 10 : 0, 10);
}

- (void)setEdges:(WQMBackupCardEdges)edges
{
    _edges = edges;
    CACornerMask mask = 0;
    if (edges & WQMBackupCardEdgeTop) mask |= kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (edges & WQMBackupCardEdgeBottom) mask |= kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    _cardView.layer.maskedCorners = mask;
    _cardView.layer.cornerRadius = mask ? [self cornerRadius] : 0;
    // A standalone card splits its gap above and below, so the card sits in
    // the middle of its row and the round swipe button, centred on the row
    // by the system, is centred on the card too.
    BOOL standalone = (edges & (WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom))
        == (WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom);
    _cardTop.constant = standalone ? [self bottomGap] / 2 : 0;
    _cardBottom.constant = edges & WQMBackupCardEdgeBottom
        ? -(standalone ? [self bottomGap] / 2 : [self bottomGap]) : 0;
    NSDirectionalEdgeInsets insets = [self bodyInsetsForEdges:edges];
    _bodyTop.constant = insets.top;
    _bodyLeading.constant = insets.leading;
    _bodyTrailing.constant = insets.trailing;
    _bodyBottom.constant = insets.bottom;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    if (self.pressView) WQMMotionPress(self.pressView, highlighted);
}

- (void)playArrival
{
    UIView *view = self.pressView ?: self.cardView;
    if (!view || WQMTheme.shouldReduceMotion || !self.window) return;
    [self layoutIfNeeded];
    [UIView performWithoutAnimation:^{
        view.alpha = 0;
        view.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, -22), 0.94, 0.94);
    }];
    [UIView animateWithDuration:0.52 delay:0.06 usingSpringWithDamping:0.62 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    } completion:nil];
    // A purple outline and tint that fade: this is the one that is new.
    UIColor *purple = [UIColor colorWithRed:163.0 / 255 green:112.0 / 255 blue:240.0 / 255 alpha:1];
    CALayer *flash = [CALayer layer];
    flash.frame = view.bounds;
    flash.cornerRadius = view.layer.cornerRadius;
    flash.cornerCurve = view.layer.cornerCurve;
    flash.maskedCorners = view.layer.maskedCorners;
    flash.borderWidth = 2;
    flash.borderColor = [purple colorWithAlphaComponent:0.75].CGColor;
    flash.backgroundColor = [purple colorWithAlphaComponent:0.16].CGColor;
    flash.opacity = 0;
    [view.layer addSublayer:flash];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [flash removeFromSuperlayer]; }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.duration = 1.4;
    fade.beginTime = CACurrentMediaTime() + 0.2;
    fade.fillMode = kCAFillModeBackwards;
    fade.timingFunction = WQMMotionEaseOutFunction();
    [flash addAnimation:fade forKey:@"wqm.flash"];
    [CATransaction commit];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _cardView, _body]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - App card head

@implementation WQMBackupGroupHeaderCell {
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIStackView *_row;
    NSString *_bundleIdentifier;
    NSString *_displayName;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _nameLabel = WQMBackupLabel(WQMScaledFont(17, UIFontWeightSemibold, UIFontTextStyleHeadline, 30), UIColor.labelColor);
        _nameLabel.numberOfLines = 0;
        _detailLabel = WQMBackupLabel(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor);
        _detailLabel.numberOfLines = 0;
        _sizeLabel = WQMBackupLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor);
        _sizeLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold] maximumPointSize:26];
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        _row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts, _sizeLabel]];
        _row.spacing = 12;
        _row.alignment = UIStackViewAlignmentCenter;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_row];
        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [_row.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_row.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_row.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(10, 10, edges & WQMBackupCardEdgeBottom ? 10 : 6, 16);
}

- (void)configureWithGroup:(WQMBackupGroup *)group
{
    _bundleIdentifier = group.bundleIdentifier;
    _displayName = group.displayName;
    [_disc setBundleIdentifier:_bundleIdentifier displayName:_displayName];
    _nameLabel.text = group.displayName.length ? group.displayName : group.bundleIdentifier;
    NSString *count = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份备份"), (unsigned long)group.backups.count];
    _detailLabel.text = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_LATEST", @"%@ · 最近 %@"),
                         count, WQMBackupTimestampText(group.latestAt)];
    _sizeLabel.text = group.totalBytes ? WQMFormatBytes(group.totalBytes) : WQML(@"BACKUP_SIZE_PENDING", @"大小待统计");
    BOOL large = WQMBackupLargeText(self.traitCollection);
    _row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _nameLabel.text, _detailLabel.text, _sizeLabel.text];
    self.accessibilityHint = WQML(@"BACKUP_GROUP_OPEN_HINT", @"查看这个 App 的全部备份");
    self.accessibilityIdentifier = @"backups.group";
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - Anomaly

@implementation WQMBackupAnomalyCell {
    UILabel *_nameLabel;
    UILabel *_reasonLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        UIView *disc = [UIView new];
        disc.backgroundColor = [UIColor.systemOrangeColor colorWithAlphaComponent:0.16];
        disc.layer.cornerRadius = 17;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold]]];
        mark.tintColor = UIColor.systemOrangeColor;
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:mark];

        _nameLabel = WQMBackupLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28), UIColor.labelColor);
        _nameLabel.numberOfLines = 0;
        _nameLabel.lineBreakMode = NSLineBreakByCharWrapping;
        _reasonLabel = WQMBackupLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.systemOrangeColor);
        _reasonLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _reasonLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];

        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, chevron]];
        stack.spacing = 11;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:34],
            [disc.heightAnchor constraintEqualToConstant:34],
            [mark.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [mark.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.body.topAnchor constant:12],
            [stack.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor constant:14],
            [stack.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor constant:-14],
            [stack.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"backups.anomaly";
    }
    return self;
}

- (void)configureWithName:(NSString *)name reason:(NSString *)reason
{
    _nameLabel.text = name.length ? name : WQML(@"BACKUP_ANOMALY_UNNAMED", @"未命名的备份目录");
    _reasonLabel.text = reason;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", _nameLabel.text, reason ?: @""];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - Heading and empty state

@implementation WQMBackupHeadingCell {
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _label = WQMBackupLabel(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 26), UIColor.secondaryLabelColor);
        _label.numberOfLines = 0;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [_label.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [_label.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
        ]];
        self.accessibilityTraits = UIAccessibilityTraitHeader;
    }
    return self;
}

- (void)configureWithText:(NSString *)text
{
    _label.text = text;
    self.accessibilityLabel = text;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

@implementation WQMBackupEmptyCell {
    UIImageView *_image;
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _image = [UIImageView new];
        _image.tintColor = UIColor.tertiaryLabelColor;
        _image.contentMode = UIViewContentModeCenter;
        _title = WQMBackupLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30), UIColor.labelColor);
        _detail = WQMBackupLabel(WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26), UIColor.secondaryLabelColor);
        for (UILabel *label in @[_title, _detail]) {
            label.numberOfLines = 0;
            label.textAlignment = NSTextAlignmentCenter;
        }
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_image, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 6;
        [stack setCustomSpacing:12 afterView:_image];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:28],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-28],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-36],
        ]];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol
{
    _image.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular]];
    _title.text = title;
    _detail.text = detail;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, detail];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end
