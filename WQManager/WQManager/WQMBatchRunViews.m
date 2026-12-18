#import "WQMBatchRunViews.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

NSString *WQMBatchDurationText(NSTimeInterval seconds)
{
    NSUInteger whole = (NSUInteger)MAX(1, llround(seconds));
    if (whole < 60) return [NSString stringWithFormat:WQML(@"BATCH_SECONDS", @"%lu 秒"), (unsigned long)whole];
    return [NSString stringWithFormat:WQML(@"BATCH_MINUTES_SECONDS", @"%lu 分 %lu 秒"), (unsigned long)(whole / 60), (unsigned long)(whole % 60)];
}

/// The cards sit on the grouped background, as Settings' groups do.
static UIColor *WQMBatchCardColor(void) { return UIColor.secondarySystemGroupedBackgroundColor; }

#pragma mark - Icon

@implementation WQMBatchAppIconView

- (void)showApp:(WQMAppModel *)app
{
    [self showBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
}

@end

#pragma mark - Stack

@implementation WQMBatchStackView {
    NSArray<UIView *> *_frames;
    NSArray<WQMBatchAppIconView *> *_icons;
    UILabel *_more;
    UIView *_moreFrame;
    UIView *_badge;
    UIImageView *_badgeSymbol;
    UIStackView *_row;
}

static const CGFloat kWQMStackIcon = 58;
static const CGFloat kWQMStackRing = 4;

/// An icon with a ring of the page's colour around it, so overlapping icons stay apart.
- (UIView *)framed:(UIView *)content radius:(CGFloat)radius
{
    UIView *frame = [UIView new];
    frame.translatesAutoresizingMaskIntoConstraints = NO;
    frame.backgroundColor = UIColor.systemGroupedBackgroundColor;
    frame.layer.cornerRadius = radius;
    frame.layer.cornerCurve = kCACornerCurveContinuous;
    [frame addSubview:content];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    CGFloat side = kWQMStackIcon + 2 * kWQMStackRing;
    [NSLayoutConstraint activateConstraints:@[
        [frame.widthAnchor constraintEqualToConstant:side], [frame.heightAnchor constraintEqualToConstant:side],
        [content.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor], [content.centerYAnchor constraintEqualToAnchor:frame.centerYAnchor],
    ]];
    return frame;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    NSMutableArray *frames = [NSMutableArray new], *icons = [NSMutableArray new];
    for (NSUInteger index = 0; index < 4; index++) {
        WQMBatchAppIconView *icon = [[WQMBatchAppIconView alloc] initWithSide:kWQMStackIcon];
        [icons addObject:icon];
        [frames addObject:[self framed:icon radius:round(kWQMStackIcon * 0.235) + kWQMStackRing]];
    }
    _icons = icons;
    _frames = frames;
    _more = WQMMakeLabel(WQMScaledFont(17, UIFontWeightBold, UIFontTextStyleHeadline, 22), UIColor.labelColor, 1);
    _more.textAlignment = NSTextAlignmentCenter;
    _more.backgroundColor = WQMBatchCardColor();
    _more.layer.cornerRadius = kWQMStackIcon / 2;
    _more.clipsToBounds = YES;
    [NSLayoutConstraint activateConstraints:@[[_more.widthAnchor constraintEqualToConstant:kWQMStackIcon],
                                              [_more.heightAnchor constraintEqualToConstant:kWQMStackIcon]]];
    _moreFrame = [self framed:_more radius:kWQMStackIcon / 2 + kWQMStackRing];
    _row = [[UIStackView alloc] initWithArrangedSubviews:[frames arrayByAddingObject:_moreFrame]];
    _row.spacing = -20;   // overlapping
    _row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_row];

    _badge = [UIView new];
    _badge.translatesAutoresizingMaskIntoConstraints = NO;
    _badge.layer.cornerRadius = 17;
    _badge.layer.borderWidth = 3;
    _badgeSymbol = [UIImageView new];
    _badgeSymbol.translatesAutoresizingMaskIntoConstraints = NO;
    _badgeSymbol.tintColor = UIColor.whiteColor;
    _badgeSymbol.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightHeavy];
    [_badge addSubview:_badgeSymbol];
    [self addSubview:_badge];
    [NSLayoutConstraint activateConstraints:@[
        [_row.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_row.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [_row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_badge.widthAnchor constraintEqualToConstant:34], [_badge.heightAnchor constraintEqualToConstant:34],
        [_badge.centerXAnchor constraintEqualToAnchor:_row.trailingAnchor constant:-8],
        [_badge.centerYAnchor constraintEqualToAnchor:_row.topAnchor constant:8],
        [_badgeSymbol.centerXAnchor constraintEqualToAnchor:_badge.centerXAnchor],
        [_badgeSymbol.centerYAnchor constraintEqualToAnchor:_badge.centerYAnchor],
    ]];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateColors)];
    [self updateColors];
    self.isAccessibilityElement = NO;
    return self;
}

- (void)updateColors
{
    _badge.layer.borderColor = [UIColor.systemGroupedBackgroundColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)showApps:(NSArray<WQMAppModel *> *)apps total:(NSUInteger)total symbol:(NSString *)symbol tint:(UIColor *)tint
{
    for (NSUInteger index = 0; index < 4; index++) {
        BOOL shown = index < apps.count;
        _frames[index].hidden = !shown;
        if (shown) [_icons[index] showApp:apps[index]];
    }
    NSUInteger shownCount = MIN(apps.count, (NSUInteger)4);
    _moreFrame.hidden = total <= shownCount;
    _more.text = [NSString stringWithFormat:@"+%lu", (unsigned long)(total - MIN(total, shownCount))];
    _badge.backgroundColor = tint;
    _badgeSymbol.image = [UIImage systemImageNamed:symbol];
}

@end

#pragma mark - Numbers

@implementation WQMBatchStatCard {
    NSArray<UILabel *> *_values;
    NSArray<UILabel *> *_captions;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = WQMBatchCardColor();
    self.layer.cornerRadius = WQMTheme.mediumRadius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    NSMutableArray *values = [NSMutableArray new], *captions = [NSMutableArray new], *columns = [NSMutableArray new];
    for (NSUInteger index = 0; index < 3; index++) {
        UILabel *value = WQMMakeLabel(WQMScaledFont(19, UIFontWeightBold, UIFontTextStyleTitle3, 26), UIColor.labelColor, 1);
        value.font = [UIFont monospacedDigitSystemFontOfSize:value.font.pointSize weight:UIFontWeightBold];
        UILabel *caption = WQMMakeLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleCaption1, 18), UIColor.secondaryLabelColor, 1);
        for (UILabel *label in @[value, caption]) label.textAlignment = NSTextAlignmentCenter;
        UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[value, caption]];
        column.axis = UILayoutConstraintAxisVertical;
        column.spacing = 1;
        [values addObject:value];
        [captions addObject:caption];
        [columns addObject:column];
    }
    _values = values;
    _captions = captions;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:columns];
    row.distribution = UIStackViewDistributionFillEqually;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:4],
        [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-4],
    ]];
    // Hairlines between the three.
    for (NSUInteger index = 1; index < 3; index++) {
        UIView *line = [UIView new];
        line.translatesAutoresizingMaskIntoConstraints = NO;
        line.backgroundColor = UIColor.separatorColor;
        [self addSubview:line];
        [NSLayoutConstraint activateConstraints:@[
            [line.widthAnchor constraintEqualToConstant:0.5],
            [line.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
            [line.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-14],
            [line.centerXAnchor constraintEqualToAnchor:((UIView *)columns[index]).leadingAnchor],
        ]];
    }
    self.isAccessibilityElement = YES;
    return self;
}

- (void)setValues:(NSArray<NSString *> *)values captions:(NSArray<NSString *> *)captions
{
    NSMutableArray<NSString *> *spoken = [NSMutableArray new];
    for (NSUInteger index = 0; index < 3; index++) {
        _values[index].text = index < values.count ? values[index] : @"";
        _captions[index].text = index < captions.count ? captions[index] : @"";
        [spoken addObject:[NSString stringWithFormat:@"%@ %@", _captions[index].text, _values[index].text]];
    }
    self.accessibilityLabel = [spoken componentsJoinedByString:@"，"];
}

@end

#pragma mark - Card cells

@implementation WQMBatchCardCell {
    NSLayoutConstraint *_cardBottom;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _card = [UIView new];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    _card.backgroundColor = WQMBatchCardColor();
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    [self.contentView addSubview:_card];
    _cardBottom = [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
        [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        _cardBottom,
    ]];
    return self;
}

- (void)setTop:(BOOL)top bottom:(BOOL)bottom
{
    CACornerMask corners = 0;
    if (top) corners |= kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (bottom) corners |= kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    _card.layer.cornerRadius = corners ? 20 : 0;
    _card.layer.maskedCorners = corners;
    _cardBottom.constant = bottom ? -14 : 0;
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
}

@end

@implementation WQMBatchGroupHeaderCell {
    UILabel *_title;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    WQMBatchCardCell *cell = self;
    _title = WQMMakeLabel(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 20), UIColor.secondaryLabelColor, 1);
    _title.translatesAutoresizingMaskIntoConstraints = NO;
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    [cell.card addSubview:_title];
    [NSLayoutConstraint activateConstraints:@[
        [_title.topAnchor constraintEqualToAnchor:cell.card.topAnchor constant:13],
        [_title.bottomAnchor constraintEqualToAnchor:cell.card.bottomAnchor constant:-3],
        [_title.leadingAnchor constraintEqualToAnchor:cell.card.leadingAnchor constant:16],
        [_title.trailingAnchor constraintEqualToAnchor:cell.card.trailingAnchor constant:-16],
    ]];
    [cell setTop:YES bottom:NO];
    return self;
}

- (void)configureWithTitle:(NSString *)title alert:(BOOL)alert
{
    _title.text = title;
    _title.textColor = alert ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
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

@implementation WQMBatchResultCell {
    WQMBatchAppIconView *_icon;
    UILabel *_name;
    UILabel *_detail;
    UILabel *_size;
    UIActivityIndicatorView *_spinner;
    UIView *_waiting;
    UIButton *_retry;
    UIView *_bar;
    UIView *_barFill;
    NSLayoutConstraint *_barWidth;
    UIView *_why;
    UILabel *_whyLabel;
    UIView *_rule;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    UIView *card = self.card;
    _icon = [[WQMBatchAppIconView alloc] initWithSide:40];
    _name = WQMMakeLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 24), UIColor.labelColor, 1);
    _detail = WQMMakeLabel(WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 20), UIColor.secondaryLabelColor, 1);
    _bar = [UIView new];
    _bar.backgroundColor = UIColor.tertiarySystemFillColor;
    _bar.layer.cornerRadius = 2;
    _barFill = [UIView new];
    _barFill.translatesAutoresizingMaskIntoConstraints = NO;
    _barFill.backgroundColor = UIColor.systemBlueColor;
    _barFill.layer.cornerRadius = 2;
    [_bar addSubview:_barFill];
    _barWidth = [_barFill.widthAnchor constraintEqualToAnchor:_bar.widthAnchor multiplier:0.01];
    [NSLayoutConstraint activateConstraints:@[
        [_bar.heightAnchor constraintEqualToConstant:4],
        [_barFill.leadingAnchor constraintEqualToAnchor:_bar.leadingAnchor],
        [_barFill.topAnchor constraintEqualToAnchor:_bar.topAnchor],
        [_barFill.bottomAnchor constraintEqualToAnchor:_bar.bottomAnchor],
        _barWidth,
    ]];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _detail, _bar]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    [texts setCustomSpacing:7 afterView:_detail];

    _size = WQMMakeLabel(WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 20), UIColor.secondaryLabelColor, 1);
    _size.font = [UIFont monospacedDigitSystemFontOfSize:_size.font.pointSize weight:UIFontWeightRegular];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _waiting = [UIView new];
    _waiting.layer.cornerRadius = 12;
    _waiting.layer.borderWidth = 2;
    [NSLayoutConstraint activateConstraints:@[[_waiting.widthAnchor constraintEqualToConstant:24], [_waiting.heightAnchor constraintEqualToConstant:24]]];
    UIButtonConfiguration *retry = [UIButtonConfiguration grayButtonConfiguration];
    retry.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retry.title = WQML(@"BATCH_RETRY_SHORT", @"重试");
    retry.baseForegroundColor = UIColor.labelColor;
    retry.contentInsets = NSDirectionalEdgeInsetsMake(6, 12, 6, 12);
    retry.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 18);
        return attributes;
    };
    _retry = [UIButton buttonWithConfiguration:retry primaryAction:nil];
    _retry.accessibilityIdentifier = @"backup.queue.retry-one";
    [_retry addTarget:self action:@selector(retryTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    for (UIView *view in @[_size, _retry]) {
        [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_icon, texts, _size, _spinner, _waiting, _retry]];
    row.spacing = 12;
    row.alignment = UIStackViewAlignmentCenter;

    _whyLabel = WQMMakeLabel(WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 20), UIColor.labelColor, 0);
    _whyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _why = [UIView new];
    _why.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.09];
    _why.layer.cornerRadius = WQMTheme.smallRadius;
    _why.layer.cornerCurve = kCACornerCurveContinuous;
    [_why addSubview:_whyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_whyLabel.topAnchor constraintEqualToAnchor:_why.topAnchor constant:10],
        [_whyLabel.bottomAnchor constraintEqualToAnchor:_why.bottomAnchor constant:-10],
        [_whyLabel.leadingAnchor constraintEqualToAnchor:_why.leadingAnchor constant:12],
        [_whyLabel.trailingAnchor constraintEqualToAnchor:_why.trailingAnchor constant:-12],
    ]];
    UIStackView *whyRow = [[UIStackView alloc] initWithArrangedSubviews:@[_why]];
    whyRow.layoutMarginsRelativeArrangement = YES;
    whyRow.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 52, 0, 0);

    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[row, whyRow]];
    column.axis = UILayoutConstraintAxisVertical;
    column.spacing = 10;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:column];
    _rule = [UIView new];
    _rule.translatesAutoresizingMaskIntoConstraints = NO;
    _rule.backgroundColor = UIColor.separatorColor;
    [card addSubview:_rule];
    [NSLayoutConstraint activateConstraints:@[
        [column.topAnchor constraintEqualToAnchor:card.topAnchor constant:11],
        [column.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-11],
        [column.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [column.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [_rule.topAnchor constraintEqualToAnchor:card.topAnchor],
        [_rule.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:66],
        [_rule.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [_rule.heightAnchor constraintEqualToConstant:0.5],
    ]];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateColors)];
    [self updateColors];
    self.isAccessibilityElement = NO;
    return self;
}

- (void)updateColors
{
    _waiting.layer.borderColor = [UIColor.tertiaryLabelColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)retryTapped
{
    if (self.retryHandler) self.retryHandler();
}

/// "42%" in a message → 0.42.
static double WQMBatchFraction(NSString *message)
{
    NSRange percent = [message rangeOfString:@"%"];
    if (percent.location == NSNotFound) return -1;
    NSInteger start = (NSInteger)percent.location - 1;
    while (start >= 0 && isdigit([message characterAtIndex:(NSUInteger)start])) start--;
    NSString *digits = [message substringWithRange:NSMakeRange((NSUInteger)(start + 1), percent.location - (NSUInteger)(start + 1))];
    return digits.length ? MIN(MAX(digits.doubleValue / 100.0, 0), 1) : -1;
}

- (void)configureWithJob:(WQMBackupJob *)job first:(BOOL)first last:(BOOL)last
{
    [self setTop:NO bottom:last];
    _rule.hidden = first;
    [_icon showApp:job.app];
    _name.text = job.app.displayName;
    _detail.textColor = UIColor.secondaryLabelColor;
    _size.hidden = YES;
    _retry.hidden = YES;
    _waiting.hidden = YES;
    _bar.hidden = YES;
    _why.superview.hidden = YES;
    [_spinner stopAnimating];
    _spinner.hidden = YES;
    switch (job.status) {
        case WQMBackupJobSucceeded:
            _detail.text = job.seconds > 0 ? WQMBatchDurationText(job.seconds)
                                           : WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成");
            _size.hidden = job.bytes == 0;
            _size.text = WQMFormatBytes(job.bytes);
            break;
        case WQMBackupJobRunning: {
            _detail.text = job.message.length ? job.message : WQML(@"PREPARING", @"准备中…");
            _spinner.hidden = NO;
            [_spinner startAnimating];
            double fraction = WQMBatchFraction(job.message);
            _bar.hidden = fraction < 0;
            if (fraction >= 0) {
                _barWidth.active = NO;
                _barWidth = [_barFill.widthAnchor constraintEqualToAnchor:_bar.widthAnchor multiplier:MAX(0.01, fraction)];
                _barWidth.active = YES;
            }
            break;
        }
        case WQMBackupJobFailed:
            _detail.text = WQML(@"BATCH_ROW_NOT_BACKED_UP", @"没有备份");
            _retry.hidden = self.retryHandler == nil;
            _why.superview.hidden = job.message.length == 0;
            _whyLabel.text = job.message;
            break;
        case WQMBackupJobCancelled:
            _detail.text = WQML(@"BATCH_ROW_STOPPED", @"已停止 · 没有备份");
            break;
        case WQMBackupJobInterrupted:
            _detail.text = WQML(@"BATCH_ROW_INTERRUPTED", @"被打断 · 可以继续");
            _waiting.hidden = NO;
            break;
        case WQMBackupJobPending:
            _detail.text = WQML(@"BATCH_PENDING", @"等待");
            _waiting.hidden = NO;
            break;
    }
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = job.app.displayName;
    NSMutableArray<NSString *> *value = [NSMutableArray arrayWithObject:_detail.text ?: @""];
    if (!_size.hidden) [value addObject:_size.text];
    if (!_why.superview.hidden) [value addObject:job.message];
    self.accessibilityValue = [value componentsJoinedByString:@"，"];
    if (!_retry.hidden) {
        __weak typeof(self) weakSelf = self;
        self.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:WQML(@"BATCH_RETRY_SHORT", @"重试")
                                                                                actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            [weakSelf retryTapped];
            return YES;
        }]];
    } else {
        self.accessibilityCustomActions = nil;
    }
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
    self.accessibilityCustomActions = nil;
}

@end
