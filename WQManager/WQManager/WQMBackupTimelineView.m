#import "WQMBackupTimelineView.h"
#import "WQMBackupStore.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import <objc/runtime.h>

WQMBackupTimelineKind WQMBackupTimelineKindFor(WQMBackupRecord *backup)
{
    if (backup.origin == WQMBackupOriginSafety) return WQMBackupTimelineKindSafety;
    if (backup.origin == WQMBackupOriginImported || backup.origin == WQMBackupOriginUnverified) return WQMBackupTimelineKindDoubtful;
    return WQMBackupTimelineKindPlain;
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
static const void *kWQMTimelineButtonsKey = &kWQMTimelineButtonsKey;
/// How far a card slides to show one round button: the 56 button plus 12.
static const CGFloat kWQMTimelineButtonWidth = 68;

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
        _stack.spacing = 10;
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

- (void)setMenuProvider:(UIMenu * (^)(WQMBackupRecord *, NSUInteger))menuProvider
{
    _menuProvider = [menuProvider copy];
    [self rebuild];
}

- (void)setProtectHandler:(void (^)(WQMBackupRecord *, NSUInteger))protectHandler
{
    _protectHandler = [protectHandler copy];
    [self rebuild];
}

- (void)setVerifyHandler:(void (^)(WQMBackupRecord *, NSUInteger))verifyHandler
{
    _verifyHandler = [verifyHandler copy];
    [self rebuild];
}

- (void)setVerificationStates:(NSDictionary<NSString *, NSArray *> *)verificationStates
{
    _verificationStates = [verificationStates copy];
    [self rebuild];
}

- (void)setVerifyingPaths:(NSSet<NSString *> *)verifyingPaths
{
    _verifyingPaths = [verifyingPaths copy];
    [self rebuild];
}

/// How far this card slides: one round button, or two with the star.
- (CGFloat)swipeWidth
{
    return _protectHandler ? kWQMTimelineButtonWidth * 2 : kWQMTimelineButtonWidth;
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
    for (NSArray *day in days) {
        [_stack addArrangedSubview:[self dayRow:day[1] count:[day[2] count]]];
        for (NSNumber *number in day[2]) {
            NSUInteger index = number.unsignedIntegerValue;
            WQMBackupRecord *backup = _backups[index];
            UIView *card = [self card:backup index:index];
            if (_deleteHandler || _menuProvider || _protectHandler) card = [self swipeWrap:card backup:backup index:index];
            [_stack addArrangedSubview:card];
        }
    }
}

/// "今天" on a pill, the count at the right.
- (UIView *)dayRow:(NSString *)title count:(NSUInteger)count
{
    UILabel *label = WQMFlowLabel(title, 12, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    label.numberOfLines = 1;
    UIView *pill = [UIView new];
    pill.backgroundColor = UIColor.systemGray5Color;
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
    row.layoutMargins = UIEdgeInsetsMake(2, 0, 0, 0);
    row.layoutMarginsRelativeArrangement = YES;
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

/// One backup: its time, "★ where from · scope · size", the note, and the
/// check-result capsule (or how long ago, where no states are set).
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

    WQMBackupTimelineKind kind = WQMBackupTimelineKindFor(backup);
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
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:lines];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    texts.userInteractionEnabled = NO;
    [card addSubview:texts];
    [NSLayoutConstraint activateConstraints:@[
        [texts.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [texts.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [texts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];
    NSString *verifyText = nil;
    if (_verificationStates) {
        // The check result as a capsule where "how long ago" and the chevron
        // were. Tapping it checks again when a handler is set.
        NSArray *state = backup.path.length ? _verificationStates[backup.path] : nil;
        BOOL failed = [state.lastObject isKindOfClass:NSDate.class];
        BOOL verified = [state.firstObject isKindOfClass:NSDate.class];
        BOOL checking = backup.path.length && [_verifyingPaths containsObject:backup.path];
        UIColor *tint = checking ? WQMTheme.textSecondaryColor
                      : failed ? UIColor.systemRedColor
                      : verified ? UIColor.systemGreenColor : WQMTheme.textSecondaryColor;
        verifyText = checking ? WQML(@"BACKUP_VERIFYING", @"校验中…")
                   : failed ? WQML(@"BACKUP_VERIFY_FAILED_SHORT", @"校验失败")
                   : verified ? WQML(@"BACKUP_VERIFY_PASSED_SHORT", @"校验通过")
                              : WQML(@"BACKUP_NOT_VERIFIED", @"未校验");
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.title = verifyText;
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.background.backgroundColor = [tint colorWithAlphaComponent:0.14];
        config.baseForegroundColor = tint;
        config.contentInsets = NSDirectionalEdgeInsetsMake(5, 11, 5, 11);
        config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
            NSMutableDictionary *result = [attributes mutableCopy];
            result[NSFontAttributeName] = WQMScaledFont(12, UIFontWeightSemibold, UIFontTextStyleCaption1, 18);
            return result;
        };
        UIButton *capsule = [UIButton buttonWithConfiguration:config primaryAction:nil];
        capsule.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%lu.verify", _cardIdentifierPrefix, (unsigned long)index];
        capsule.enabled = !checking;
        capsule.userInteractionEnabled = _verifyHandler != nil;
        [capsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [capsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        __weak typeof(self) weakSelf = self;
        [capsule addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.verifyHandler) self.verifyHandler(backup, index);
        }] forControlEvents:UIControlEventTouchUpInside];
        capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:capsule];
        [NSLayoutConstraint activateConstraints:@[
            [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:texts.trailingAnchor constant:8],
            [capsule.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
            [capsule.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        ]];
        [spoken addObject:verifyText];
    } else {
        UILabel *ago = WQMFlowLabel(agoText, 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
        ago.numberOfLines = 1;
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [ago setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [ago setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        for (UIView *view in @[ago, chevron]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            view.userInteractionEnabled = NO;
            [card addSubview:view];
        }
        [NSLayoutConstraint activateConstraints:@[
            [ago.leadingAnchor constraintGreaterThanOrEqualToAnchor:texts.trailingAnchor constant:8],
            [ago.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [chevron.leadingAnchor constraintEqualToAnchor:ago.trailingAnchor constant:8],
            [chevron.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
            [chevron.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        ]];
    }
    card.accessibilityLabel = verifyText
        ? [NSString stringWithFormat:@"%@，%@", time.text, [spoken componentsJoinedByString:@"，"]]
        : [NSString stringWithFormat:@"%@，%@，%@", time.text, [spoken componentsJoinedByString:@"，"], agoText];
    __weak typeof(self) weakSelf = self;
    [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        // A tap on a card slid open closes it instead of opening the backup.
        if ([objc_getAssociatedObject(card, kWQMTimelineOffsetKey) doubleValue] != 0) {
            [self slideCard:card to:0 animated:YES];
            return;
        }
        // With a menu, a tap does nothing: the menu is long-press only.
        if (self.menuProvider) return;
        if (self.selectHandler) self.selectHandler(backup, index);
    }] forControlEvents:UIControlEventTouchUpInside];
    if (!_deleteHandler && !_menuProvider) {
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

/// The card over round buttons centred on the row, as the system swipe
/// actions draw them: swipe left to show them (star, then delete); a tap does
/// nothing (or closes the card), long-press opens the menu with the card
/// preview, or deletes when no menu is set.
- (UIView *)swipeWrap:(UIView *)card backup:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    objc_setAssociatedObject(card, kWQMTimelineBackupKey, backup, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, kWQMTimelineIndexKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, kWQMTimelineOffsetKey, @0, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *wrap = [UIView new];
    __weak typeof(self) weakSelf = self;
    UIButton * (^roundButton)(NSString *, UIColor *, NSString *, void (^)(void)) =
        ^UIButton *(NSString *symbol, UIColor *background, NSString *label, void (^handler)(void)) {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]];
        config.baseForegroundColor = UIColor.whiteColor;
        config.background.backgroundColor = background;
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
        button.accessibilityLabel = label;
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) { handler(); }]
            forControlEvents:UIControlEventTouchUpInside];
        // Hidden while the card is closed: the buttons sit behind the card's
        // rounded corners and otherwise peek out at the right edge, including
        // under the long-press preview.
        button.hidden = YES;
        button.translatesAutoresizingMaskIntoConstraints = NO;
        [wrap addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
            [button.widthAnchor constraintEqualToConstant:56],
            [button.heightAnchor constraintEqualToConstant:56],
        ]];
        return button;
    };
    NSMutableArray<UIButton *> *buttons = [NSMutableArray new];
    UIButton *remove = roundButton(@"trash", UIColor.systemRedColor, WQML(@"LENS_DELETE", @"删除"), ^{
        __strong typeof(weakSelf) self = weakSelf;
        [self slideCard:card to:0 animated:NO];
        if (self.deleteHandler) self.deleteHandler(backup, index);
    });
    remove.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%lu.delete", _cardIdentifierPrefix, (unsigned long)index];
    [remove.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor].active = YES;
    [buttons addObject:remove];
    if (_protectHandler) {
        UIButton *star = roundButton(backup.protectedBackup ? @"star.fill" : @"star",
            UIColor.systemYellowColor, WQML(@"BACKUP_DETAIL_PROTECT", @"重要备份"), ^{
            __strong typeof(weakSelf) self = weakSelf;
            [self slideCard:card to:0 animated:YES];
            if (self.protectHandler) self.protectHandler(backup, index);
        });
        star.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%lu.protect", _cardIdentifierPrefix, (unsigned long)index];
        [star.trailingAnchor constraintEqualToAnchor:remove.leadingAnchor constant:-12].active = YES;
        [buttons addObject:star];
    }
    objc_setAssociatedObject(card, kWQMTimelineButtonsKey, buttons, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
    ]];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cardPanned:)];
    pan.delegate = self;
    if (_deleteHandler || _protectHandler) [card addGestureRecognizer:pan];
    [card addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
    NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray new];
    if (_protectHandler) [actions addObject:[[UIAccessibilityCustomAction alloc]
        initWithName:WQML(@"BACKUP_DETAIL_PROTECT", @"重要备份") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.protectHandler) self.protectHandler(backup, index);
            return YES;
        }]];
    if (_deleteHandler) [actions addObject:[[UIAccessibilityCustomAction alloc]
        initWithName:WQML(@"LENS_DELETE", @"删除") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.deleteHandler) self.deleteHandler(backup, index);
            return YES;
        }]];
    if (_verifyHandler) [actions addObject:[[UIAccessibilityCustomAction alloc]
        initWithName:WQML(@"BACKUP_VERIFY_CONTENT", @"校验备份内容") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self.verifyHandler) self.verifyHandler(backup, index);
            return YES;
        }]];
    if (actions.count) card.accessibilityCustomActions = actions;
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
    NSArray<UIButton *> *buttons = objc_getAssociatedObject(card, kWQMTimelineButtonsKey);
    if (offset != 0) for (UIButton *button in buttons) button.hidden = NO;
    void (^move)(void) = ^{ card.transform = CGAffineTransformMakeTranslation(offset, 0); };
    void (^done)(BOOL) = ^(__unused BOOL finished) {
        if ([objc_getAssociatedObject(card, kWQMTimelineOffsetKey) doubleValue] == 0)
            for (UIButton *button in buttons) button.hidden = YES;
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
        for (UIButton *button in objc_getAssociatedObject(card, kWQMTimelineButtonsKey)) button.hidden = NO;
        CGFloat offset = MAX(-self.swipeWidth, MIN(0, start + [pan translationInView:self].x));
        card.transform = CGAffineTransformMakeTranslation(offset, 0);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat offset = MAX(-self.swipeWidth, MIN(0, start + [pan translationInView:self].x));
        CGFloat velocity = [pan velocityInView:self].x;
        BOOL open = pan.state == UIGestureRecognizerStateEnded &&
            (offset < -self.swipeWidth / 2 || velocity < -500);
        [self slideCard:card to:open ? -self.swipeWidth : 0 animated:YES];
    }
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
    UIView *card = interaction.view;
    WQMBackupRecord *backup = objc_getAssociatedObject(card, kWQMTimelineBackupKey);
    NSUInteger index = [objc_getAssociatedObject(card, kWQMTimelineIndexKey) unsignedIntegerValue];
    if (!backup || (!_deleteHandler && !_menuProvider)) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self.menuProvider) return self.menuProvider(backup, index);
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
