#import "WQMBackupTimelineView.h"
#import "WQMBackupStore.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import <objc/runtime.h>

static const CGFloat kWQMAxisGutter = 46, kWQMAxisX = 16;

WQMBackupTimelineKind WQMBackupTimelineKindFor(WQMBackupRecord *backup, BOOL newest)
{
    if (backup.origin == WQMBackupOriginSafety) return WQMBackupTimelineKindSafety;
    if (backup.origin == WQMBackupOriginImported || backup.origin == WQMBackupOriginUnverified) return WQMBackupTimelineKindDoubtful;
    return newest ? WQMBackupTimelineKindLatest : WQMBackupTimelineKindPlain;
}

UIView *WQMBackupTimelineNode(WQMBackupTimelineKind kind, CGFloat diameter, UIColor *ringColor)
{
    NSString *symbol = kind == WQMBackupTimelineKindLatest ? @"clock" : kind == WQMBackupTimelineKindSafety ? @"checkmark.shield"
                     : kind == WQMBackupTimelineKindDoubtful ? @"exclamationmark" : @"archivebox";
    UIColor *tint = kind == WQMBackupTimelineKindLatest ? UIColor.systemBlueColor : kind == WQMBackupTimelineKindSafety ? UIColor.systemGreenColor
                  : kind == WQMBackupTimelineKindDoubtful ? UIColor.systemOrangeColor : UIColor.systemGrayColor;
    // The ring is a view in the page colour, so it follows light and dark.
    CGFloat outer = ringColor ? diameter + 6 : diameter;
    UIView *node = [UIView new];
    node.backgroundColor = ringColor;
    node.layer.cornerRadius = outer / 2;
    node.userInteractionEnabled = NO;
    node.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *disc = [UIView new];
    disc.backgroundColor = tint;
    disc.layer.cornerRadius = diameter / 2;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    [node addSubview:disc];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:round(diameter * 0.43) weight:UIImageSymbolWeightBold]]];
    glyph.tintColor = UIColor.whiteColor;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [node addSubview:glyph];
    [NSLayoutConstraint activateConstraints:@[
        [node.widthAnchor constraintEqualToConstant:outer], [node.heightAnchor constraintEqualToConstant:outer],
        [disc.widthAnchor constraintEqualToConstant:diameter], [disc.heightAnchor constraintEqualToConstant:diameter],
        [disc.centerXAnchor constraintEqualToAnchor:node.centerXAnchor], [disc.centerYAnchor constraintEqualToAnchor:node.centerYAnchor],
        [glyph.centerXAnchor constraintEqualToAnchor:node.centerXAnchor], [glyph.centerYAnchor constraintEqualToAnchor:node.centerYAnchor],
    ]];
    return node;
}

NSString *WQMBackupRelativeText(NSDate *date)
{
    if (!date) return @"";
    NSRelativeDateTimeFormatter *relative = [NSRelativeDateTimeFormatter new];
    relative.locale = WQMLanguageManager.sharedManager.locale;
    relative.unitsStyle = NSRelativeDateTimeFormatterUnitsStyleFull;
    return [relative localizedStringForDate:date relativeToDate:NSDate.date];
}

NSString *WQMBackupTimelineDayText(NSDate *day)
{
    NSCalendar *calendar = NSCalendar.currentCalendar;
    if ([calendar isDateInToday:day]) return WQML(@"WORKBENCH_TODAY", @"今天");
    if ([calendar isDateInYesterday:day]) return WQML(@"WORKBENCH_YESTERDAY", @"昨天");
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    BOOL thisYear = [calendar component:NSCalendarUnitYear fromDate:day] == [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
    [formatter setLocalizedDateFormatFromTemplate:thisYear ? @"MMMdEEE" : @"yMMMdEEE"];
    return [formatter stringFromDate:day];
}

static NSString *WQMBackupClock(NSDate *date)
{
    NSDateFormatter *clock = [NSDateFormatter new];
    clock.locale = WQMLanguageManager.sharedManager.locale;
    [clock setLocalizedDateFormatFromTemplate:@"jm"];
    return [clock stringFromDate:date ?: NSDate.distantPast];
}

NSString *WQMBackupTimelineDayAndTime(NSDate *date)
{
    if (!date) return @"";
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSString *day;
    if ([calendar isDateInToday:date] || [calendar isDateInYesterday:date]) {
        day = WQMBackupTimelineDayText(date);
    } else {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = WQMLanguageManager.sharedManager.locale;
        BOOL thisYear = [calendar component:NSCalendarUnitYear fromDate:date] == [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
        [formatter setLocalizedDateFormatFromTemplate:thisYear ? @"MMMd" : @"yMMMd"];
        day = [formatter stringFromDate:date];
    }
    return [NSString stringWithFormat:@"%@ %@", day, WQMBackupClock(date)];
}

@interface WQMBackupTimelineView () <UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate>
@end

static const void *kWQMTimelineBackupKey = &kWQMTimelineBackupKey;
static const void *kWQMTimelineIndexKey = &kWQMTimelineIndexKey;
static const void *kWQMTimelineOffsetKey = &kWQMTimelineOffsetKey;
static const void *kWQMTimelineDeleteButtonKey = &kWQMTimelineDeleteButtonKey;
/// How far a card slides to show its delete button.
static const CGFloat kWQMTimelineDeleteWidth = 84;

@implementation WQMBackupTimelineView {
    UIStackView *_stack;
    __weak UIView *_openCard;
}

- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _backups = [backups copy];
        _cardIdentifierPrefix = @"restore.version";
        _stack = [UIStackView new];
        _stack.axis = UILayoutConstraintAxisVertical;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_stack.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
        // Larger text lays the cards out differently: build them again.
        [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(rebuild)];
        [self rebuild];
    }
    return self;
}

- (void)setBackups:(NSArray<WQMBackupRecord *> *)backups
{
    _backups = [backups copy];
    [self rebuild];
}

- (void)setCardIdentifierPrefix:(NSString *)cardIdentifierPrefix
{
    _cardIdentifierPrefix = [cardIdentifierPrefix copy];
    [self rebuild];
}

- (void)setDeleteHandler:(void (^)(WQMBackupRecord *, NSUInteger))deleteHandler
{
    _deleteHandler = [deleteHandler copy];
    [self rebuild];
}

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)rebuild
{
    for (UIView *view in _stack.arrangedSubviews) [view removeFromSuperview];
    NSMutableArray<NSArray *> *days = [NSMutableArray new];   // @[day, label, NSMutableArray<index>]
    NSCalendar *calendar = NSCalendar.currentCalendar;
    [_backups enumerateObjectsUsingBlock:^(WQMBackupRecord *backup, NSUInteger index, __unused BOOL *stop) {
        NSDate *day = [calendar startOfDayForDate:backup.createdAt ?: NSDate.distantPast];
        if (![days.lastObject[0] isEqual:day]) [days addObject:@[day, WQMBackupTimelineDayText(day), [NSMutableArray new]]];
        [days.lastObject[2] addObject:@(index)];
    }];
    NSUInteger total = 0;
    for (NSArray *day in days) total += 1 + [day[2] count];
    NSUInteger position = 0;
    for (NSArray *day in days) {
        BOOL firstRow = position == 0;
        position += 1;
        [_stack addArrangedSubview:[self axisRow:[self dayRow:day[1] count:[day[2] count]] node:nil
                                           first:firstRow last:position == total]];
        for (NSNumber *number in day[2]) {
            NSUInteger index = number.unsignedIntegerValue;
            WQMBackupRecord *backup = _backups[index];
            position += 1;
            UIView *node = WQMBackupTimelineNode(WQMBackupTimelineKindFor(backup, index == 0), 28, WQMTheme.canvasColor);
            UIView *card = [self card:backup index:index];
            if (_deleteHandler) card = [self swipeWrap:card backup:backup index:index];
            [_stack addArrangedSubview:[self axisRow:card node:node first:NO last:position == total]];
        }
    }
}

/// A row on the axis: the axis line (left out above the first row and below the last),
/// an optional node centred on the content, and the content beside the axis.
- (UIView *)axisRow:(UIView *)content node:(nullable UIView *)node first:(BOOL)first last:(BOOL)last
{
    UIView *row = [UIView new];
    UIView *up = [UIView new], *down = [UIView new];
    for (UIView *line in @[up, down]) {
        line.backgroundColor = UIColor.systemGray4Color;
        line.translatesAutoresizingMaskIntoConstraints = NO;
        line.userInteractionEnabled = NO;
        [row addSubview:line];
    }
    up.hidden = first;
    down.hidden = last;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:content];
    BOOL isDay = node == nil;
    // A day label sits on the axis itself; a card sits to its right.
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:isDay ? 0 : kWQMAxisGutter],
        [content.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:row.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:isDay ? -8 : -10],
        [up.widthAnchor constraintEqualToConstant:2], [down.widthAnchor constraintEqualToConstant:2],
        [up.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
        [down.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
        [up.topAnchor constraintEqualToAnchor:row.topAnchor],
        [up.bottomAnchor constraintEqualToAnchor:content.centerYAnchor],
        [down.topAnchor constraintEqualToAnchor:content.centerYAnchor],
        [down.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    if (node) {
        [row addSubview:node];
        [NSLayoutConstraint activateConstraints:@[
            [node.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
            [node.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        ]];
    }
    [row bringSubviewToFront:content];
    if (node) [row bringSubviewToFront:node];
    return row;
}

/// "今天" on a solid pill over the axis, the count at the right.
- (UIView *)dayRow:(NSString *)title count:(NSUInteger)count
{
    UILabel *label = WQMFlowLabel(title, 12, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    label.numberOfLines = 1;
    UIView *pill = [UIView new];
    pill.backgroundColor = UIColor.systemGray5Color;   // solid: the axis passes behind it
    pill.layer.cornerRadius = 10;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:10],
        [label.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10],
        [label.topAnchor constraintEqualToAnchor:pill.topAnchor constant:3],
        [label.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-3],
    ]];
    UILabel *number = WQMFlowLabel([NSString localizedStringWithFormat:WQML(@"WORKBENCH_COUNT", @"%lu 份"), (unsigned long)count],
                                   12, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    number.textAlignment = NSTextAlignmentRight;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[pill, number]];
    row.alignment = UIStackViewAlignmentCenter;
    [pill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, number.text];
    row.accessibilityTraits = UIAccessibilityTraitHeader;
    return row;
}

static NSAttributedString *WQMTimelineSymbol(NSString *name, UIColor *color)
{
    NSTextAttachment *image = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:name
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]]
            imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal]];
    return [NSAttributedString attributedStringWithAttachment:image];
}

/// One backup: its time, "★ where from · scope · size", the note, how long ago.
- (UIView *)card:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    BOOL large = [self largeText];
    UIControl *card = [UIControl new];
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%lu", _cardIdentifierPrefix, (unsigned long)index];
    card.isAccessibilityElement = YES;
    card.accessibilityTraits = UIAccessibilityTraitButton;

    UILabel *time = WQMFlowLabel(WQMBackupClock(backup.createdAt), 16, UIFontWeightBold, WQMTheme.textPrimaryColor);
    time.font = WQMMotionTabularFont(time.font);
    time.adjustsFontForContentSizeCategory = NO;   // a text size change builds the cards again

    WQMBackupTimelineKind kind = WQMBackupTimelineKindFor(backup, index == 0);
    UIFont *small = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 21);
    NSDictionary *plain = @{NSFontAttributeName: small, NSForegroundColorAttributeName: WQMTheme.textSecondaryColor};
    NSDictionary *warn = @{NSFontAttributeName: small, NSForegroundColorAttributeName: UIColor.systemOrangeColor};
    NSMutableAttributedString *detail = [NSMutableAttributedString new];
    NSMutableArray<NSString *> *spoken = [NSMutableArray new];
    void (^separate)(void) = ^{
        if (detail.length) [detail appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:plain]];
    };
    if (backup.protectedBackup) {
        [detail appendAttributedString:WQMTimelineSymbol(@"star.fill", UIColor.systemYellowColor)];
        [detail appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:plain]];
        [spoken addObject:WQML(@"BACKUP_DETAIL_PROTECT", @"重要备份")];
    }
    if (backup.unsupportedFormat) {
        // Old format: shown so it can be deleted, red because it cannot be restored.
        NSString *unsupported = WQML(@"BACKUP_UNSUPPORTED_FORMAT", @"不支持的旧格式");
        [detail appendAttributedString:WQMTimelineSymbol(@"exclamationmark.triangle.fill", UIColor.systemRedColor)];
        [detail appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:unsupported]
            attributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: UIColor.systemRedColor}]];
        [spoken addObject:unsupported];
    }
    NSMutableArray<NSArray *> *parts = [NSMutableArray new];   // @[text, attributes]
    if (kind == WQMBackupTimelineKindSafety) [parts addObject:@[WQML(@"WORKBENCH_TAG_SAFETY", @"恢复前自动保存"), plain]];
    if (kind == WQMBackupTimelineKindDoubtful) {
        [parts addObject:@[backup.origin == WQMBackupOriginImported ? WQML(@"WORKBENCH_TAG_IMPORTED", @"来自其他设备")
                                                                    : WQML(@"WORKBENCH_TAG_UNVERIFIED", @"来源未验证"), warn]];
    }
    if (backup.scopeName.length) [parts addObject:@[backup.scopeName, plain]];
    [parts addObject:@[WQMFormatBytes(backup.totalBytes), plain]];
    for (NSArray *part in parts) {
        if (detail.length && ![detail.string hasSuffix:@" "]) separate();
        [detail appendAttributedString:[[NSAttributedString alloc] initWithString:part[0] attributes:part[1]]];
        [spoken addObject:part[0]];
    }
    UILabel *sub = WQMFlowLabel(@"", 13, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    sub.attributedText = detail;
    sub.numberOfLines = large ? 0 : 1;
    sub.lineBreakMode = large ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    NSMutableArray<UIView *> *lines = [NSMutableArray arrayWithObjects:time, sub, nil];
    if (backup.note.length) {
        UILabel *note = WQMFlowLabel(backup.note, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        note.numberOfLines = 2;
        [lines addObject:note];
        [spoken addObject:backup.note];
    }
    NSString *agoText = WQMBackupRelativeText(backup.createdAt);
    UILabel *ago = WQMFlowLabel(agoText, 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    ago.numberOfLines = 1;
    // Larger text: how long ago goes under the rest, so the lines keep their width.
    if (large) [lines addObject:ago];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:lines];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;

    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = UIColor.tertiaryLabelColor;
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:texts, chevron, nil];
    if (!large) [views addObject:ago];
    for (UIView *view in views) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        view.userInteractionEnabled = NO;
        [card addSubview:view];
    }
    UIView *trailingOfTexts = large ? chevron : ago;
    [NSLayoutConstraint activateConstraints:@[
        [texts.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [texts.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [texts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [trailingOfTexts.leadingAnchor constraintGreaterThanOrEqualToAnchor:texts.trailingAnchor constant:8],
        [chevron.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [chevron.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
    ]];
    if (!large) {
        [ago setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [ago setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [ago.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [chevron.leadingAnchor constraintEqualToAnchor:ago.trailingAnchor constant:8],
        ]];
    }
    card.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", time.text, [spoken componentsJoinedByString:@"，"], agoText];
    __weak typeof(self) weakSelf = self;
    [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        // A tap on a card slid open closes it instead of opening the backup.
        if ([objc_getAssociatedObject(card, kWQMTimelineOffsetKey) doubleValue] != 0) {
            [self slideCard:card to:0 animated:YES];
            return;
        }
        if (self.selectHandler) self.selectHandler(backup, index);
    }] forControlEvents:UIControlEventTouchUpInside];
    if (!_deleteHandler) {
        // The press dip owns the transform; a swipeable card slides instead.
        [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            [UIView animateWithDuration:0.12 animations:^{ card.transform = CGAffineTransformMakeScale(0.97, 0.97); }];
        }] forControlEvents:UIControlEventTouchDown];
        [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            [UIView animateWithDuration:0.2 animations:^{ card.transform = CGAffineTransformIdentity; }];
        }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    }
    return card;
}

#pragma mark Swipe and long press to delete

/// The card over a red delete button: swipe left to show it, long-press for
/// the same delete as a menu.
- (UIView *)swipeWrap:(UIView *)card backup:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    objc_setAssociatedObject(card, kWQMTimelineBackupKey, backup, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, kWQMTimelineIndexKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, kWQMTimelineOffsetKey, @0, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *wrap = [UIView new];
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = [UIImage systemImageNamed:@"trash"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]];
    config.baseForegroundColor = UIColor.whiteColor;
    config.background.backgroundColor = UIColor.systemRedColor;
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 18;
    UIButton *remove = [UIButton buttonWithConfiguration:config primaryAction:nil];
    remove.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%lu.delete", _cardIdentifierPrefix, (unsigned long)index];
    remove.accessibilityLabel = WQML(@"LENS_DELETE", @"删除");
    __weak typeof(self) weakSelf = self;
    [remove addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        [self slideCard:card to:0 animated:NO];
        if (self.deleteHandler) self.deleteHandler(backup, index);
    }] forControlEvents:UIControlEventTouchUpInside];
    // Hidden while the card is closed: the red button sits behind the card's
    // rounded corners and otherwise peeks out at the right edge, including
    // under the long-press preview.
    remove.hidden = YES;
    objc_setAssociatedObject(card, kWQMTimelineDeleteButtonKey, remove, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    card.translatesAutoresizingMaskIntoConstraints = NO;
    remove.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:remove];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [remove.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [remove.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [remove.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
        [remove.widthAnchor constraintEqualToConstant:kWQMTimelineDeleteWidth - 8],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
    ]];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cardPanned:)];
    pan.delegate = self;
    [card addGestureRecognizer:pan];
    [card addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
    card.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
        initWithName:WQML(@"LENS_DELETE", @"删除") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.deleteHandler) self.deleteHandler(backup, index);
            return YES;
        }]];
    return wrap;
}

- (void)slideCard:(UIView *)card to:(CGFloat)offset animated:(BOOL)animated
{
    objc_setAssociatedObject(card, kWQMTimelineOffsetKey, @(offset), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (offset != 0) {
        if (_openCard && _openCard != card) [self slideCard:_openCard to:0 animated:YES];
        _openCard = card;
    } else if (_openCard == card) {
        _openCard = nil;
    }
    UIButton *remove = objc_getAssociatedObject(card, kWQMTimelineDeleteButtonKey);
    if (offset != 0) remove.hidden = NO;
    void (^move)(void) = ^{ card.transform = CGAffineTransformMakeTranslation(offset, 0); };
    void (^done)(BOOL) = ^(__unused BOOL finished) {
        if ([objc_getAssociatedObject(card, kWQMTimelineOffsetKey) doubleValue] == 0) remove.hidden = YES;
    };
    if (animated) [UIView animateWithDuration:0.25 delay:0
                                       options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                                    animations:move completion:done];
    else { move(); done(YES); }
}

/// Only a mostly-horizontal drag is a swipe; the page keeps vertical scrolls.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer
{
    if (![gestureRecognizer isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    CGPoint velocity = [(UIPanGestureRecognizer *)gestureRecognizer velocityInView:self];
    return fabs(velocity.x) > fabs(velocity.y);
}

- (void)cardPanned:(UIPanGestureRecognizer *)pan
{
    UIView *card = pan.view;
    CGFloat start = [objc_getAssociatedObject(card, kWQMTimelineOffsetKey) doubleValue];
    if (pan.state == UIGestureRecognizerStateChanged) {
        UIButton *remove = objc_getAssociatedObject(card, kWQMTimelineDeleteButtonKey);
        remove.hidden = NO;
        CGFloat offset = MAX(-kWQMTimelineDeleteWidth, MIN(0, start + [pan translationInView:self].x));
        card.transform = CGAffineTransformMakeTranslation(offset, 0);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat offset = MAX(-kWQMTimelineDeleteWidth, MIN(0, start + [pan translationInView:self].x));
        CGFloat velocity = [pan velocityInView:self].x;
        BOOL open = pan.state == UIGestureRecognizerStateEnded &&
            (offset < -kWQMTimelineDeleteWidth / 2 || velocity < -500);
        [self slideCard:card to:open ? -kWQMTimelineDeleteWidth : 0 animated:YES];
    }
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
    UIView *card = interaction.view;
    WQMBackupRecord *backup = objc_getAssociatedObject(card, kWQMTimelineBackupKey);
    NSUInteger index = [objc_getAssociatedObject(card, kWQMTimelineIndexKey) unsignedIntegerValue];
    if (!backup || !_deleteHandler) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        UIAction *trash = [UIAction actionWithTitle:WQML(@"LENS_DELETE", @"删除")
                                              image:[UIImage systemImageNamed:@"trash"]
                                         identifier:nil
                                            handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.deleteHandler) self.deleteHandler(backup, index);
        }];
        trash.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithChildren:@[trash]];
    }];
}

/// Clip the preview to the card's rounded shape with no backing of its own,
/// so nothing behind the card shows around its corners.
- (nullable UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                previewForHighlightingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForInteraction:interaction];
}

- (nullable UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                previewForDismissingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForInteraction:interaction];
}

- (nullable UITargetedPreview *)cardPreviewForInteraction:(UIContextMenuInteraction *)interaction
{
    UIView *card = interaction.view;
    if (!card) return nil;
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:card.bounds
                                                        cornerRadius:card.layer.cornerRadius];
    return [[UITargetedPreview alloc] initWithView:card parameters:parameters];
}

@end
