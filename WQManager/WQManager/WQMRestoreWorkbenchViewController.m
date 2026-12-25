#import "WQMRestoreWorkbenchViewController.h"
#import "WQMAppIconView.h"
#import "WQMAppModel.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupStore.h"
#import "WQMBackupTimelineView.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreService.h"
#import "WQMTheme.h"

/// Each backup of an app on a timeline (pick a time to restore to), and for one backup
/// the check before restoring: is it intact, what changes (mu/WQManager-恢复流程-demo.html).
@implementation WQMRestoreWorkbenchViewController {
    NSArray<WQMBackupRecord *> *_backups;
    WQMBackupRecord *_backup;
    WQMAppModel *_app;
    void (^_restore)(WQMBackupRecord *);
    NSDictionary<NSString *, NSNumber *> *_impacts;
    NSString *_message;
    NSProgress *_inspection;
    NSTimer *_progressTimer;
    BOOL _finished;
    BOOL _verified;
    UIScrollView *_scroll;
    UIStackView *_content;
    UIView *_dock;
    UIButton *_continue;
    UIView *_checkCard;
    WQMFlowBar *_checkBar;
    UIView *_impactBlock;
}

- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups
                      targetApp:(WQMAppModel *)app
                        restore:(void (^)(WQMBackupRecord *))restore
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _backups = [backups copy];
        _app = app;
        _restore = [restore copy];
        self.hidesBottomBarWhenPushed = YES;
    }
    return self;
}

- (instancetype)initWithBackup:(WQMBackupRecord *)backup
                      targetApp:(WQMAppModel *)app
                        restore:(void (^)(WQMBackupRecord *))restore
{
    self = [self initWithBackups:@[backup] targetApp:app restore:restore];
    if (self) _backup = backup;
    return self;
}

- (void)dealloc
{
    [_inspection cancel];
    [_progressTimer invalidate];
}

#pragma mark Building blocks

static UILabel *WQMWorkbenchLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    return WQMFlowLabel(text ?: @"", size, weight, color);
}

/// A white rounded card holding `views` one under the other.
static UIStackView *WQMWorkbenchCard(NSArray<UIView *> *views, CGFloat spacing)
{
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:views];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = spacing;
    card.layoutMargins = UIEdgeInsetsMake(14, 16, 14, 16);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 22;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    return card;
}

static UIView *WQMWorkbenchTag(NSString *text, UIColor *textColor, UIColor *background)
{
    UILabel *label = WQMWorkbenchLabel(text, 11, UIFontWeightSemibold, textColor);
    label.numberOfLines = 1;
    // As wide as its text: the row gives the spare width to the texts beside it.
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIView *tag = [UIView new];
    tag.backgroundColor = background;
    tag.layer.cornerRadius = 7;
    tag.layer.cornerCurve = kCACornerCurveContinuous;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [tag addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:tag.leadingAnchor constant:7],
        [label.trailingAnchor constraintEqualToAnchor:tag.trailingAnchor constant:-7],
        [label.topAnchor constraintEqualToAnchor:tag.topAnchor constant:2],
        [label.bottomAnchor constraintEqualToAnchor:tag.bottomAnchor constant:-2],
    ]];
    [tag setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [tag setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return tag;
}

static UILabel *WQMWorkbenchSection(NSString *text)
{
    UILabel *label = WQMWorkbenchLabel(text, 13, UIFontWeightSemibold, WQMTheme.textSecondaryColor);
    return label;
}

- (NSString *)timeText:(NSDate *)date
{
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    formatter.doesRelativeDateFormatting = YES;
    return date ? [formatter stringFromDate:date] : @"";
}

#pragma mark Page

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _backup ? WQML(@"WORKBENCH_CHECK_TITLE", @"恢复前检查") : nil;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.view.accessibilityIdentifier = _backup ? @"restore.inspection" : @"restore.workbench";

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _content = [UIStackView new];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.spacing = 14;
    _content.layoutMargins = UIEdgeInsetsMake(8, 18, 30, 18);
    _content.layoutMarginsRelativeArrangement = YES;
    for (UIView *view in @[_scroll, _content]) view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [_scroll addSubview:_content];
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_content.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor],
        [_content.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor],
        [_content.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
        [_content.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_content.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor],
    ]];
    if (_backup) {
        [self buildInspection];
        [self inspect];
    } else {
        [self buildTimeline];
    }
}

#pragma mark Timeline

- (void)buildTimeline
{
    WQMBackupRecord *first = _backups.firstObject;
    NSString *bundleID = _app.bundleIdentifier ?: first.bundleIdentifier;
    NSString *name = _app.displayName ?: first.displayName ?: bundleID;
    WQMAppIconView *icon = [[WQMAppIconView alloc] initWithSide:58];
    icon.cornerRatio = 14.0 / 58;
    [icon showBundleIdentifier:bundleID displayName:name];
    NSString *count = [NSString localizedStringWithFormat:WQML(@"BACKUP_RECOVERY_VERSION_COUNT", @"%lu 份备份"), (unsigned long)_backups.count];
    NSString *line = _restore ? [NSString stringWithFormat:@"%@ · %@", count, WQML(@"WORKBENCH_PICK_TIME", @"选一个时间点恢复")]
                              : [NSString stringWithFormat:@"%@ · %@", count, WQML(@"WORKBENCH_VIEW_ONLY", @"从「应用」打开这个 App 才能恢复")];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel(name, 22, UIFontWeightBold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(line, 13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    head.spacing = 14;
    head.alignment = UIStackViewAlignmentCenter;
    [_content addArrangedSubview:head];

    if (!_backups.count) {
        [_content addArrangedSubview:WQMWorkbenchLabel(WQML(@"RESTORE_NO_BACKUPS_TITLE", @"没有可用备份"), 15, UIFontWeightRegular, WQMTheme.textSecondaryColor)];
        return;
    }
    // The same timeline as one app's backup page (mu/WQManager-恢复时间线-demo-v3.html, S1).
    WQMBackupTimelineView *timeline = [[WQMBackupTimelineView alloc] initWithBackups:_backups];
    // The same check-result capsule as the app's backup page, display only:
    // tapping a card still picks that version. States load off the main thread.
    timeline.verificationStates = @{};
    NSArray<WQMBackupRecord *> *backups = _backups;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary<NSString *, NSArray *> *states = WQMBackupVerificationStates(backups);
        dispatch_async(dispatch_get_main_queue(), ^{ timeline.verificationStates = states; });
    });
    __weak typeof(self) weakSelf = self;
    timeline.selectHandler = ^(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        WQMRestoreWorkbenchViewController *inspection = [[WQMRestoreWorkbenchViewController alloc]
            initWithBackup:backup targetApp:self->_app restore:self->_restore];
        [self.navigationController pushViewController:inspection animated:YES];
    };
    [_content addArrangedSubview:timeline];
    if (_restore) {
        UILabel *foot = WQMWorkbenchLabel(WQML(@"WORKBENCH_SAFE_FOOT", @"恢复前会先自动保存当前数据，随时可以退回。"),
                                          12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[foot]];
        wrap.layoutMargins = UIEdgeInsetsMake(0, 6, 0, 6);
        wrap.layoutMarginsRelativeArrangement = YES;
        [_content addArrangedSubview:wrap];
    }
}

#pragma mark Check before restoring

- (void)buildInspection
{
    // Which backup.
    UIImageView *clock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"clock"]];
    clock.tintColor = WQMTheme.textSecondaryColor;
    clock.contentMode = UIViewContentModeCenter;
    clock.backgroundColor = UIColor.tertiarySystemFillColor;
    clock.layer.cornerRadius = 12;
    [clock.widthAnchor constraintEqualToConstant:40].active = YES;
    [clock.heightAnchor constraintEqualToConstant:40].active = YES;
    NSString *detail = [NSString stringWithFormat:@"%@ · %@", _backup.scopeName ?: @"", WQMFormatBytes(_backup.totalBytes)];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel([self timeText:_backup.createdAt], 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(detail, 13, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *which = [[UIStackView alloc] initWithArrangedSubviews:@[clock, texts]];
    which.spacing = 12;
    which.alignment = UIStackViewAlignmentCenter;
    [_content addArrangedSubview:WQMWorkbenchCard(@[which], 0)];

    _checkCard = WQMWorkbenchCard(@[], 0);
    [_content addArrangedSubview:_checkCard];

    _impactBlock = [UIStackView new];
    [_content addArrangedSubview:_impactBlock];

    if (_restore) {
        _dock = [UIView new];
        _dock.backgroundColor = WQMTheme.canvasColor;
        _dock.translatesAutoresizingMaskIntoConstraints = NO;
        __weak typeof(self) weakSelf = self;
        _continue = WQMFlowButton(WQML(@"WORKBENCH_RESTORE_TO", @"恢复到这个时间点"), YES, ^{
            typeof(self) self = weakSelf;
            if (self && [self canContinue]) self->_restore(self->_backup);
        });
        _continue.accessibilityIdentifier = @"restore.inspection.continue";
        _continue.enabled = NO;
        _continue.translatesAutoresizingMaskIntoConstraints = NO;
        [_dock addSubview:_continue];
        [self.view addSubview:_dock];
        [NSLayoutConstraint activateConstraints:@[
            [_dock.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [_dock.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [_dock.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
            [_continue.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:18],
            [_continue.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-18],
            [_continue.topAnchor constraintEqualToAnchor:_dock.topAnchor constant:12],
            [_continue.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],
        ]];
        _scroll.contentInset = UIEdgeInsetsMake(0, 0, 90, 0);
    }
}

- (void)inspect
{
    _finished = NO;
    _verified = NO;
    [self updateInspection];
    __weak typeof(self) weakSelf = self;
    _inspection = [WQMRestoreService inspectBackup:_backup targetApp:_app
        completion:^(BOOL verified, NSDictionary<NSString *, NSNumber *> *impacts, NSString *message) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_progressTimer invalidate];
        self->_progressTimer = nil;
        self->_inspection = nil;
        self->_verified = verified;
        self->_impacts = impacts;
        self->_message = message;
        self->_finished = YES;
        [self updateInspection];
        if (self.viewIfLoaded.window) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
    }];
    [_progressTimer invalidate];
    _progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_inspection) { [timer invalidate]; return; }
        self->_checkBar.fraction = self->_inspection.fractionCompleted;
    }];
}

- (BOOL)canContinue
{
    return _restore && _verified && _impacts.count == _backup.requestedParts.count &&
        _impacts.count > 0 && ![_impacts.allValues containsObject:@(WQMRestorePartImpactUnknown)];
}

/// The check card and what will change, for where the check is.
- (void)updateInspection
{
    for (UIView *view in ((UIStackView *)_checkCard).arrangedSubviews) [view removeFromSuperview];
    UIView *status;
    if (!_finished) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        [spinner.widthAnchor constraintEqualToConstant:26].active = YES;
        _checkBar = [WQMFlowBar new];
        [_checkBar.heightAnchor constraintEqualToConstant:4].active = YES;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
            WQMWorkbenchLabel(WQML(@"WORKBENCH_CHECKING_PLAIN", @"正在校验…"),
                              15, UIFontWeightSemibold, WQMTheme.textPrimaryColor), _checkBar]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 8;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, texts]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        status = row;
    } else {
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:_verified ? @"checkmark.circle.fill" : @"exclamationmark.circle.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]]];
        mark.tintColor = _verified ? UIColor.systemGreenColor : UIColor.systemRedColor;
        mark.contentMode = UIViewContentModeScaleAspectFit;
        [mark.widthAnchor constraintEqualToConstant:26].active = YES;   // not stretched by the row
        [mark.heightAnchor constraintEqualToConstant:26].active = YES;
        NSString *title = _verified ? WQML(@"WORKBENCH_OK", @"完整，可以恢复") : WQML(@"WORKBENCH_NOT_OK", @"校验没有通过");
        NSString *detail = _verified ? WQML(@"WORKBENCH_OK_PLAIN", @"内容与备份时一致")
                                     : (_message ?: WQML(@"RESTORE_ERROR_BACKUP_VALIDATION", @"备份校验失败。"));
        if (_verified && _message.length) detail = _message;   // intact, but the app cannot be compared
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
            WQMWorkbenchLabel(title, 15, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
            WQMWorkbenchLabel(detail, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[mark, texts]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        if (!_verified) {
            __weak typeof(self) weakSelf = self;
            UIButton *again = WQMFlowButton(WQML(@"WORKBENCH_RECHECK", @"重新检查"), NO, ^{ [weakSelf inspect]; });
            [row addArrangedSubview:again];
        }
        status = row;
    }
    status.accessibilityIdentifier = @"restore.inspection.status";
    [(UIStackView *)_checkCard addArrangedSubview:status];

    // What will change, faint until the check is done.
    UIStackView *block = (UIStackView *)_impactBlock;
    for (UIView *view in block.arrangedSubviews) [view removeFromSuperview];
    block.axis = UILayoutConstraintAxisVertical;
    block.spacing = 14;
    if (!_app) {
        if (_finished && _verified) {
            [block addArrangedSubview:WQMWorkbenchLabel(WQML(@"WORKBENCH_OPEN_APPS", @"这台设备上找不到这个 App 的可写容器（可能已卸载，或没有访问权限）。备份仍可查看、导出或迁移。"),
                                                        12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)];
        }
        return;
    }
    UIStackView *section = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchSection(WQML(@"WORKBENCH_AFTER", @"恢复后"))]];
    section.layoutMargins = UIEdgeInsetsMake(4, 4, -6, 4);
    section.layoutMarginsRelativeArrangement = YES;
    [block addArrangedSubview:section];
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    for (NSString *part in _backup.requestedParts) [rows addObject:[self impactRow:part]];
    UIStackView *card = WQMWorkbenchCard(rows, 14);
    card.alpha = _finished && _verified ? 1 : 0.35;
    [block addArrangedSubview:card];
    NSString *foot = WQML(@"WORKBENCH_ONLY_THESE", @"只改这几个文件夹，其余数据不动。");
    if (_backup.excludedPaths.count) {
        foot = [foot stringByAppendingString:WQML(@"WORKBENCH_CACHES", @"缓存不在快速备份里，恢复后由 App 自己重建。")];
    }
    UIStackView *footWrap = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchLabel(foot, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    footWrap.layoutMargins = UIEdgeInsetsMake(-4, 6, 0, 6);
    footWrap.layoutMarginsRelativeArrangement = YES;
    [block addArrangedSubview:footWrap];
    if (_restore) {
        UIImageView *shield = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.shield.fill"]];
        shield.tintColor = UIColor.systemGreenColor;
        [shield setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *safe = [[UIStackView alloc] initWithArrangedSubviews:@[shield,
            WQMWorkbenchLabel(WQML(@"WORKBENCH_SAFE", @"恢复前先自动保存当前数据，出问题会退回原样。"), 13.5, UIFontWeightRegular, WQMTheme.textPrimaryColor)]];
        safe.spacing = 10;
        safe.alignment = UIStackViewAlignmentCenter;
        safe.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
        safe.layoutMarginsRelativeArrangement = YES;
        safe.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.12];
        safe.layer.cornerRadius = 16;
        safe.layer.cornerCurve = kCACornerCurveContinuous;
        [block addArrangedSubview:safe];
    }
    _continue.enabled = [self canContinue];
}

- (UIView *)impactRow:(NSString *)part
{
    NSString *detail = WQML(@"WORKBENCH_COMPARING", @"正在比较…");
    NSString *badgeText = nil;
    UIColor *tint = WQMTheme.textSecondaryColor;
    if (_finished && _verified) {
        switch ((WQMRestorePartImpact)_impacts[part].integerValue) {
            case WQMRestorePartImpactUnchanged:
                detail = WQML(@"WORKBENCH_SAME_DETAIL", @"和备份一样"); badgeText = WQML(@"WORKBENCH_SAME_BADGE", @"不变"); break;
            case WQMRestorePartImpactReplace:
                detail = WQML(@"RESTORE_FLOW_REPLACE_DETAIL", @"换成备份里的内容"); badgeText = WQML(@"RESTORE_FLOW_REPLACE", @"替换");
                tint = UIColor.systemOrangeColor; break;
            case WQMRestorePartImpactAdd:
                detail = WQML(@"WORKBENCH_ADD_DETAIL", @"从备份加回来"); badgeText = WQML(@"WORKBENCH_ADD_BADGE", @"新增");
                tint = UIColor.systemBlueColor; break;
            case WQMRestorePartImpactClear:
                detail = WQML(@"RESTORE_FLOW_CLEAR_DETAIL", @"备份里没有，会清空"); badgeText = WQML(@"RESTORE_FLOW_CLEAR", @"清空");
                tint = UIColor.systemRedColor; break;
            case WQMRestorePartImpactEmpty:
                detail = WQML(@"WORKBENCH_EMPTY_DETAIL", @"现在是空的，备份里也没有"); badgeText = WQML(@"WORKBENCH_SAME_BADGE", @"不变"); break;
            default:
                detail = WQML(@"WORKBENCH_UNKNOWN", @"当前内容无法完整比较"); badgeText = WQML(@"WORKBENCH_UNKNOWN_BADGE", @"未知"); break;
        }
    }
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"folder"]];
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:26].active = YES;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel(part, 15, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(detail, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 12;
    row.alignment = UIStackViewAlignmentCenter;
    if (badgeText) {
        BOOL neutral = [tint isEqual:WQMTheme.textSecondaryColor];
        [row addArrangedSubview:WQMWorkbenchTag(badgeText, tint, neutral ? UIColor.tertiarySystemFillColor : [tint colorWithAlphaComponent:0.16])];
    }
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", part, detail];
    return row;
}

@end
