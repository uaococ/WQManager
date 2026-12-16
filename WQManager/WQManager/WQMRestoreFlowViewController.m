#import "WQMRestoreFlowViewController.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMRestoreService.h"
#import "WQMAppLauncher.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMTheme.h"
#import "WQAccess.h"

typedef NS_ENUM(NSInteger, WQMRestoreRunCheck) {
    WQMRestoreRunCheckClosed = 0,
    WQMRestoreRunCheckRunning,
    /// The system would not say: the person vouches (WQMRestoreService needs their word).
    WQMRestoreRunCheckUnknown,
};

static UIView *WQMRestoreBadge(NSString *text, UIColor *tint)
{
    UILabel *label = WQMFlowLabel(text, 12, UIFontWeightSemibold, tint);
    label.numberOfLines = 1;
    // As wide as its text: the row gives the spare width to the texts beside it.
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    label.textAlignment = NSTextAlignmentCenter;
    UIView *badge = [UIView new];
    badge.backgroundColor = [tint colorWithAlphaComponent:0.16];
    badge.layer.cornerRadius = 9;
    badge.layer.cornerCurve = kCACornerCurveContinuous;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [badge addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:badge.leadingAnchor constant:9],
        [label.trailingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:-9],
        [label.topAnchor constraintEqualToAnchor:badge.topAnchor constant:4],
        [label.bottomAnchor constraintEqualToAnchor:badge.bottomAnchor constant:-4],
    ]];
    [badge setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [badge setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return badge;
}

/// An icon, a line, a smaller line, and optionally a badge at the end.
static UIView *WQMRestoreRow(NSString *symbol, UIColor *tint, NSString *title, NSString *detail, UIView *badge)
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]];
    icon.tintColor = tint;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:26].active = YES;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[WQMFlowLabel(title, 15, UIFontWeightSemibold, UIColor.labelColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    if (detail.length) [texts addArrangedSubview:WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor)];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 11;
    row.alignment = UIStackViewAlignmentCenter;
    if (badge) [row addArrangedSubview:badge];
    return row;
}

/// Rows on a grey rounded card.
static UIStackView *WQMRestoreCard(NSArray<UIView *> *rows)
{
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:rows];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = 12;
    card.layoutMargins = UIEdgeInsetsMake(13, 14, 13, 14);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = UIColor.tertiarySystemFillColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    return card;
}

@interface WQMRestoreFlowViewController () <UIAdaptivePresentationControllerDelegate>
@end

@implementation WQMRestoreFlowViewController {
    WQMBackupRecord *_backup;
    WQMAppModel *_app;
    NSDictionary<NSString *, id> *_repair;
    // What the pages show, worked out once.
    NSString *_appName;
    NSString *_bundleID;
    NSString *_timeText;
    NSArray<NSString *> *_parts;
    NSSet<NSString *> *_presentParts;
    // Confirm
    WQMRestoreRunCheck _runCheck;
    BOOL _vouched;
    BOOL _checking;
    // Running
    WQMRestoreService *_service;
    BOOL _running;
    BOOL _claimed;
    NSDate *_started;
    CAShapeLayer *_ring;
    UILabel *_percent, *_nowLine;
    NSArray<NSNumber *> *_stages;
    NSMutableDictionary<NSNumber *, NSNumber *> *_fractions;
    NSArray<UIImageView *> *_stageIcons;
    NSArray<UILabel *> *_stageNames;
    BOOL _succeeded;
    BOOL _ran;
}

#pragma mark Making

- (instancetype)initWithBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _backup = backup;
    _app = app;
    _appName = app.displayName ?: backup.displayName ?: app.bundleIdentifier;
    _bundleID = app.bundleIdentifier;
    _timeText = [self timeText:backup.createdAt];
    _parts = backup.requestedParts ?: @[];
    _presentParts = [NSSet setWithArray:backup.parts];
    [self prepareSheet];
    return self;
}

- (instancetype)initForRepairWithDetails:(NSDictionary<NSString *, id> *)details
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _repair = [details copy];
    _bundleID = details[@"BundleID"];
    _appName = [details[@"DisplayName"] length] ? details[@"DisplayName"] : _bundleID;
    _parts = details[@"Parts"] ?: @[];
    [self prepareSheet];
    return self;
}

#if DEBUG
- (instancetype)initForDebugWithAppName:(NSString *)name
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _appName = name;
    _bundleID = @"com.example.app";
    _timeText = [self timeText:[NSDate dateWithTimeIntervalSinceNow:-600]];
    _parts = @[@"Library", @"Documents"];
    _presentParts = [NSSet setWithArray:_parts];
    [self prepareSheet];
    return self;
}
#endif

- (void)prepareSheet
{
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.presentationController.delegate = self;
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

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive)
                                               name:UIApplicationDidBecomeActiveNotification object:nil];
#if DEBUG
    if (self.debugStartPage.length) { [self debugStart]; return; }
#endif
    [self checkRunStateThenShow];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark Confirm

/// Looks whether the app runs, then shows (or refreshes) the confirm page.
- (void)checkRunStateThenShow
{
    if (_checking || _running) return;
    _checking = YES;
    __weak typeof(self) weakSelf = self;
    NSString *bundleID = _bundleID;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQAppRunState state = bundleID.length ? wq_app_run_state(bundleID) : WQAppRunStateUnknown;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_checking = NO;
            if (self->_running) return;
            WQMRestoreRunCheck previous = self->_runCheck;
            self->_runCheck = state == WQAppRunStateRunning ? WQMRestoreRunCheckRunning
                            : state == WQAppRunStateUnknown ? WQMRestoreRunCheckUnknown : WQMRestoreRunCheckClosed;
            if (previous == WQMRestoreRunCheckRunning && self->_runCheck != WQMRestoreRunCheckRunning) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            }
            [self showConfirm];
        });
    });
}

- (void)appBecameActive
{
    if (!_running && [self.currentPage.accessibilityIdentifier hasPrefix:@"restoreFlow.confirm"]) [self checkRunStateThenShow];
}

/// Red when the app runs (with "check again"), orange when nobody can tell (with
/// "it is closed"), nothing when it is closed.
- (nullable UIView *)runNotice
{
    __weak typeof(self) weakSelf = self;
    if (_runCheck == WQMRestoreRunCheckRunning) {
        UIView *chip = WQMFlowChip(UIColor.systemRedColor, @"!",
                                   [NSString stringWithFormat:WQML(@"BACKUP_FLOW_RUNNING", @"%@ 正在运行"), _appName],
                                   WQML(@"BACKUP_FLOW_RUNNING_DETAIL", @"关闭后回到这里会自动继续"));
        UIButton *again = WQMFlowButton(WQML(@"BACKUP_FLOW_RECHECK", @"重新检查"), NO, ^{ [weakSelf checkRunStateThenShow]; });
        UIStackView *notice = [[UIStackView alloc] initWithArrangedSubviews:@[chip, again]];
        notice.axis = UILayoutConstraintAxisVertical;
        notice.spacing = 2;
        notice.accessibilityIdentifier = @"restoreFlow.running";
        return notice;
    }
    if (_runCheck == WQMRestoreRunCheckUnknown && !_vouched) {
        UIView *chip = WQMFlowChip(UIColor.systemOrangeColor, @"?",
                                   [NSString stringWithFormat:WQML(@"RESTORE_FLOW_UNKNOWN", @"无法确认%@是否已关闭"), _appName],
                                   WQML(@"RESTORE_FLOW_UNKNOWN_DETAIL", @"从多任务里划掉它，再点「已关闭」"));
        UIButton *closed = WQMFlowButton(WQML(@"RESTORE_FLOW_VOUCH", @"已关闭"), NO, ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_vouched = YES;
            [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
            [self showConfirm];
        });
        UIStackView *notice = [[UIStackView alloc] initWithArrangedSubviews:@[chip, closed]];
        notice.axis = UILayoutConstraintAxisVertical;
        notice.spacing = 2;
        notice.accessibilityIdentifier = @"restoreFlow.unknown";
        return notice;
    }
    return nil;
}

- (BOOL)mayStart
{
    return _runCheck == WQMRestoreRunCheckClosed || (_runCheck == WQMRestoreRunCheckUnknown && _vouched);
}

- (UIView *)changeCard
{
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    for (NSString *part in _parts) {
        BOOL present = [_presentParts containsObject:part];
        UIView *badge = WQMRestoreBadge(present ? WQML(@"RESTORE_FLOW_REPLACE", @"替换") : WQML(@"RESTORE_FLOW_CLEAR", @"清空"),
                                        present ? UIColor.systemOrangeColor : UIColor.systemRedColor);
        [rows addObject:WQMRestoreRow(@"folder", UIColor.secondaryLabelColor, part,
                                      present ? WQML(@"RESTORE_FLOW_REPLACE_DETAIL", @"换成备份里的内容")
                                              : WQML(@"RESTORE_FLOW_CLEAR_DETAIL", @"备份里没有，会清空"), badge)];
    }
    return WQMRestoreCard(rows);
}

- (UIView *)safeNote:(NSString *)text
{
    UIView *row = WQMRestoreRow(@"checkmark.shield.fill", UIColor.systemGreenColor, text, @"", nil);
    UIStackView *card = WQMRestoreCard(@[row]);
    card.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.12];
    return card;
}

- (void)showConfirm
{
    if (_repair) { [self showRepairConfirm]; return; }
    __weak typeof(self) weakSelf = self;
    UIView *header = [self headerWithTitle:[NSString stringWithFormat:WQML(@"RESTORE_FLOW_TITLE", @"把%@恢复到\n%@？"), _appName, _timeText]
                                  subtitle:nil closable:YES];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    UIView *notice = [self runNotice];
    if (notice) [views addObject:notice];
    [views addObject:[self changeCard]];
    [views addObject:[self safeNote:WQML(@"RESTORE_FLOW_SAFE", @"先保存当前数据，失败自动退回。")]];
    [views addObject:self.spacer];
    WQMFlowHoldButton *hold = [[WQMFlowHoldButton alloc] initWithTitle:WQML(@"RESTORE_FLOW_HOLD", @"按住开始恢复")
                                                                   tint:WQMTheme.inverseSurfaceColor duration:1.5];
    hold.activeTextColor = WQMTheme.inverseTextColor;
    hold.releaseTitle = WQML(@"RESTORE_FLOW_HOLD_DONE", @"开始恢复");
    hold.enabled = [self mayStart];
    hold.accessibilityIdentifier = @"restoreFlow.hold";
    hold.completed = ^{ [weakSelf run]; };
    [views addObject:hold];
    [views addObject:WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf closeTapped]; })];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = @"restoreFlow.confirm";
    [self showPage:page];
}

- (void)showRepairConfirm
{
    __weak typeof(self) weakSelf = self;
    UIView *header = [self headerWithTitle:[NSString stringWithFormat:WQML(@"RESTORE_REPAIR_TITLE", @"上次恢复%@时中断了"), _appName]
                                  subtitle:WQML(@"RESTORE_REPAIR_SUBTITLE", @"数据可能只写了一半，建议退回恢复前的样子") closable:YES];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    UIView *notice = [self runNotice];
    if (notice) [views addObject:notice];
    NSDate *created = _repair[@"SafetyCreated"];
    NSNumber *bytes = _repair[@"SafetyBytes"];
    NSString *saved = created ? [NSString stringWithFormat:WQML(@"RESTORE_REPAIR_SAVED", @"%@自动保存的数据"), [self timeText:created]]
                              : WQML(@"RESTORE_REPAIR_SAVED_UNKNOWN", @"恢复前自动保存的数据");
    NSString *savedDetail = bytes ? [NSString stringWithFormat:WQML(@"RESTORE_REPAIR_SAVED_DETAIL", @"恢复前的样子 · %@"), WQMFormatBytes(bytes.unsignedLongLongValue)]
                                  : WQML(@"RESTORE_REPAIR_SAVED_DETAIL_PLAIN", @"恢复前的样子");
    [views addObject:WQMRestoreCard(@[
        WQMRestoreRow(@"app", UIColor.secondaryLabelColor, _appName, WQML(@"RESTORE_REPAIR_APP", @"要修复的 App"), nil),
        WQMRestoreRow(@"checkmark.shield.fill", UIColor.systemGreenColor, saved, savedDetail, nil),
        WQMRestoreRow(@"folder", UIColor.secondaryLabelColor, [_parts componentsJoinedByString:WQML(@"LIST_SEPARATOR", @"、")],
                      WQML(@"RESTORE_REPAIR_PARTS", @"会换回这份数据"), nil),
    ])];
    UILabel *why = WQMFlowLabel(WQML(@"RESTORE_REPAIR_WHY", @"只会用这台手机为这次恢复保存的数据，别处拿来的备份不会被用来回滚。"),
                                12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    [views addObject:why];
    [views addObject:self.spacer];
    UIButton *back = WQMFlowButton(WQML(@"RESTORE_REPAIR_ACTION", @"退回恢复前的样子"), YES, ^{ [weakSelf runRepair]; });
    back.enabled = [self mayStart];
    back.accessibilityIdentifier = @"restoreFlow.repair";
    [views addObject:back];
    [views addObject:WQMFlowButton(WQML(@"RECOVERY_LATER", @"稍后处理"), NO, ^{ [weakSelf closeTapped]; })];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = @"restoreFlow.confirm.repair";
    [self showPage:page];
}

#pragma mark Running

- (BOOL)beginRunning
{
    if (_running) return NO;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return NO;
    }
    _claimed = YES;
    _running = YES;
    _ran = YES;
    _started = NSDate.date;
    self.modalInPresentation = YES;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    return YES;
}

- (void)endRunning
{
    _running = NO;
    self.modalInPresentation = NO;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    if (_claimed) [WQMLongOperationBanner.shared releaseQuietOperation];
    _claimed = NO;
}

- (NSString *)stageName:(WQMRestoreStage)stage
{
    switch (stage) {
        case WQMRestoreStageSafety: return WQML(@"RESTORE_STAGE_SAFETY", @"保存当前数据");
        case WQMRestoreStageWrite: return WQML(@"RESTORE_STAGE_WRITE", @"写入");
        case WQMRestoreStageCheck: return WQML(@"RESTORE_STAGE_CHECK", @"核对");
    }
    return @"";
}

- (NSString *)stageLine:(WQMRestoreStage)stage
{
    switch (stage) {
        case WQMRestoreStageSafety: return WQML(@"RESTORE_STAGE_SAFETY_NOW", @"保存当前数据…");
        case WQMRestoreStageWrite: return [NSString stringWithFormat:WQML(@"RESTORE_STAGE_WRITE_NOW", @"写入%@…"), _appName];
        case WQMRestoreStageCheck: return WQML(@"RESTORE_STAGE_CHECK_NOW", @"核对…");
    }
    return @"";
}

/// Ring with the percentage, the current step, the steps as a list.
- (void)showRunningPageWithTitle:(NSString *)title stages:(NSArray<NSNumber *> *)stages names:(NSArray<NSString *> *)names
{
    UIView *ring = [UIView new];
    [ring.widthAnchor constraintEqualToConstant:84].active = YES;
    [ring.heightAnchor constraintEqualToConstant:84].active = YES;
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(42, 42) radius:38 startAngle:-M_PI_2
                                                        endAngle:3 * M_PI_2 clockwise:YES];
    CAShapeLayer *track = [CAShapeLayer layer];
    track.path = circle.CGPath;
    track.fillColor = UIColor.clearColor.CGColor;
    track.strokeColor = UIColor.tertiarySystemFillColor.CGColor;
    track.lineWidth = 8;
    _ring = [CAShapeLayer layer];
    _ring.path = circle.CGPath;
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.strokeColor = UIColor.labelColor.CGColor;
    _ring.lineWidth = 8;
    _ring.lineCap = kCALineCapRound;
    _ring.strokeEnd = 0;
    [ring.layer addSublayer:track];
    [ring.layer addSublayer:_ring];
    _percent = WQMFlowLabel(@"0%", 19, UIFontWeightBold, UIColor.labelColor);
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightBold];
    _percent.textAlignment = NSTextAlignmentCenter;
    _percent.translatesAutoresizingMaskIntoConstraints = NO;
    [ring addSubview:_percent];
    [NSLayoutConstraint activateConstraints:@[[_percent.centerXAnchor constraintEqualToAnchor:ring.centerXAnchor],
                                              [_percent.centerYAnchor constraintEqualToAnchor:ring.centerYAnchor]]];
    UILabel *heading = WQMFlowLabel(title, 22, UIFontWeightBold, UIColor.labelColor);
    _nowLine = WQMFlowLabel(WQML(@"PREPARING", @"准备中…"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[heading, _nowLine]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[ring, texts]];
    top.spacing = 16;
    top.alignment = UIStackViewAlignmentCenter;

    NSMutableArray *rows = [NSMutableArray new], *icons = [NSMutableArray new], *labels = [NSMutableArray new];
    for (NSString *name in names) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"circle"]];
        icon.tintColor = UIColor.tertiaryLabelColor;
        icon.contentMode = UIViewContentModeCenter;
        [icon.widthAnchor constraintEqualToConstant:24].active = YES;
        [icon.heightAnchor constraintEqualToConstant:24].active = YES;
        UILabel *label = WQMFlowLabel(name, 15, UIFontWeightRegular, UIColor.tertiaryLabelColor);
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
        row.spacing = 11;
        row.alignment = UIStackViewAlignmentCenter;
        [rows addObject:row];
        [icons addObject:icon];
        [labels addObject:label];
    }
    _stages = stages;
    _stageIcons = icons;
    _stageNames = labels;
    _fractions = [NSMutableDictionary new];
    UIStackView *list = WQMRestoreCard(rows);
    list.spacing = 10;
    UIStackView *page = [self column:@[top, list, self.spacer, [self note:WQML(@"BACKUP_FLOW_KEEP_OPEN", @"保持在前台 · 锁屏会暂停")]]];
    [page setCustomSpacing:22 afterView:top];
    page.accessibilityIdentifier = @"restoreFlow.progress";
    [self showPage:page];
}

- (void)stage:(WQMRestoreStage)stage fraction:(double)fraction
{
    NSNumber *key = @(stage);
    if (![_stages containsObject:key] || fraction < _fractions[key].doubleValue) return;
    _fractions[key] = @(fraction);
    NSUInteger index = [_stages indexOfObject:key];
    // A later stage starting finishes the earlier ones.
    for (NSUInteger earlier = 0; earlier < index; earlier++) _fractions[_stages[earlier]] = @1;
    double total = 0;
    NSInteger current = -1;
    for (NSUInteger i = 0; i < _stages.count; i++) {
        double value = _fractions[_stages[i]].doubleValue;
        total += value / _stages.count;
        BOOL done = value >= 1;
        if (!done && current < 0 && (value > 0 || i == index)) current = (NSInteger)i;
        _stageIcons[i].image = [UIImage systemImageNamed:done ? @"checkmark.circle.fill" : (current == (NSInteger)i ? @"circle.dotted" : @"circle")];
        _stageIcons[i].tintColor = done ? UIColor.systemGreenColor : (current == (NSInteger)i ? UIColor.labelColor : UIColor.tertiaryLabelColor);
        _stageNames[i].textColor = done || current == (NSInteger)i ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        _stageNames[i].font = WQMScaledFont(15, current == (NSInteger)i ? UIFontWeightSemibold : UIFontWeightRegular, UIFontTextStyleBody, 23);
    }
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.25];
    _ring.strokeEnd = total;
    [CATransaction commit];
    _percent.text = [NSString stringWithFormat:@"%.0f%%", MIN(total * 100, 99)];
    if (current >= 0) _nowLine.text = [self stageLine:(WQMRestoreStage)_stages[(NSUInteger)current].integerValue];
}

- (void)run
{
    if (!_backup || !_app || ![self beginRunning]) return;
    NSArray<NSNumber *> *stages = @[@(WQMRestoreStageSafety), @(WQMRestoreStageWrite), @(WQMRestoreStageCheck)];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSNumber *stage in stages) [names addObject:[self stageName:(WQMRestoreStage)stage.integerValue]];
    [self showRunningPageWithTitle:WQML(@"RESTORE_PROGRESS_TITLE", @"正在恢复") stages:stages names:names];
    [self stage:(WQMRestoreStage)stages.firstObject.integerValue fraction:0];

    _service = [WQMRestoreService new];
    __weak typeof(self) weakSelf = self;
    _service.stageHandler = ^(WQMRestoreStage stage, double fraction) { [weakSelf stage:stage fraction:fraction]; };
    [_service restoreBackup:_backup toApp:_app targetConfirmedClosed:_vouched progress:nil
                 completion:^(BOOL success, NSString *message, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [self endRunning];
        self->_succeeded = success;
        [self showResultFor:self->_service.outcome reason:self->_service.reason ?: message];
    }];
}

- (void)runRepair
{
    if (![self beginRunning]) return;
    [self showRunningPageWithTitle:WQML(@"RECOVERY_PROGRESS_TITLE", @"正在修复")
                            stages:@[@(WQMRestoreStageWrite)] names:@[WQML(@"RESTORE_REPAIR_ACTION", @"退回恢复前的样子")]];
    // One step whose length is not known: the ring turns while it runs.
    _ring.strokeEnd = 0.25;
    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation"];
    spin.toValue = @(2 * M_PI);
    spin.duration = 1.2;
    spin.repeatCount = HUGE_VALF;
    _ring.frame = CGRectMake(0, 0, 84, 84);
    if (!WQMTheme.shouldReduceMotion) [_ring addAnimation:spin forKey:@"spin"];
    _percent.text = @"";
    [self stage:WQMRestoreStageWrite fraction:0.01];
    __weak typeof(self) weakSelf = self;
    [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:_vouched progress:nil
                                                           completion:^(BOOL success, NSString *message, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [self endRunning];
        self->_succeeded = success;
        [self showRepairResult:success message:message ?: error.localizedDescription];
    }];
}

#pragma mark Result

- (UIView *)markWithSymbol:(NSString *)symbol tint:(UIColor *)tint
{
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:64 weight:UIImageSymbolWeightRegular]]];
    mark.tintColor = tint;
    mark.contentMode = UIViewContentModeCenter;
    [mark.heightAnchor constraintEqualToConstant:80].active = YES;
    if (!WQMTheme.shouldReduceMotion) {
        mark.transform = CGAffineTransformMakeScale(0.3, 0.3);
        [UIView animateWithDuration:0.45 delay:0.05 usingSpringWithDamping:0.55 initialSpringVelocity:0.6 options:0
                         animations:^{ mark.transform = CGAffineTransformIdentity; } completion:nil];
    }
    return mark;
}

- (UILabel *)centered:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color
{
    UILabel *label = WQMFlowLabel(text, size, weight, color);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

/// "原因：…" on a grey card, plus what to do next.
- (UIView *)whyCard:(NSString *)reason
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:WQML(@"RESTORE_RESULT_REASON", @"原因：")
            attributes:@{NSFontAttributeName: WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 21),
                         NSForegroundColorAttributeName: UIColor.labelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:reason ?: WQML(@"UNKNOWN_ERROR", @"未知错误")
        attributes:@{NSFontAttributeName: WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 21),
                     NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    UILabel *label = WQMFlowLabel(@"", 13, UIFontWeightRegular, UIColor.secondaryLabelColor);
    label.attributedText = text;
    return WQMRestoreCard(@[label]);
}

- (void)showResultFor:(WQMRestoreOutcome)outcome reason:(NSString *)reason
{
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIView *> *views = [NSMutableArray new];
    if (outcome == WQMRestoreOutcomeRestored) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        NSInteger seconds = MAX(1, (NSInteger)lround(-_started.timeIntervalSinceNow));
        NSString *took = seconds < 60 ? [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_SECONDS", @"用时 %ld 秒"), (long)seconds]
                                      : [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_MINUTES", @"用时 %ld 分 %ld 秒"),
                                         (long)seconds / 60, (long)seconds % 60];
        [views addObjectsFromArray:@[[self markWithSymbol:@"checkmark.circle.fill" tint:UIColor.systemGreenColor],
            [self centered:WQML(@"RESTORE_COMPLETE_TITLE", @"恢复完成") size:23 weight:UIFontWeightBold color:UIColor.labelColor],
            [self centered:[NSString stringWithFormat:WQML(@"RESTORE_RESULT_OK", @"%@已回到%@ · %@"), _appName, _timeText, took]
                      size:14 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor]]];
        NSString *keptDetail = _service.safetyNote ?: WQML(@"RESTORE_RESULT_SAFETY", @"在备份列表里，随时可以退回");
        NSMutableArray<UIView *> *facts = [NSMutableArray arrayWithObjects:
            WQMRestoreRow(@"checkmark.shield.fill", UIColor.systemGreenColor, WQML(@"RESTORE_RESULT_SAFETY_TITLE", @"恢复前的数据已保存"), keptDetail, nil),
            WQMRestoreRow(@"checkmark.circle.fill", UIColor.systemGreenColor, WQML(@"BACKUP_FLOW_DONE_CHECKED", @"已核对"),
                          WQML(@"RESTORE_RESULT_CHECKED", @"和备份完全一致"), nil), nil];
        [views addObject:WQMRestoreCard(facts)];
        [views addObject:self.spacer];
        UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeWithSuccess:YES]; });
        done.accessibilityIdentifier = @"restoreFlow.done";
        [views addObject:done];
        UIButton *open = WQMFlowButton([NSString stringWithFormat:WQML(@"RESTORE_RESULT_OPEN", @"打开%@"), _appName], NO, ^{ [weakSelf openApp]; });
        open.accessibilityIdentifier = @"restoreFlow.open";
        [views addObject:open];
    } else {
        BOOL rolledBack = outcome == WQMRestoreOutcomeRolledBack;
        BOOL stuck = outcome == WQMRestoreOutcomeRollbackFailed;
        [WQMTheme notifyHaptic:stuck ? UINotificationFeedbackTypeError : UINotificationFeedbackTypeWarning];
        NSString *symbol = stuck ? @"exclamationmark.circle.fill" : rolledBack ? @"arrow.uturn.backward.circle.fill" : @"minus.circle.fill";
        UIColor *tint = stuck ? UIColor.systemRedColor : rolledBack ? UIColor.systemOrangeColor : UIColor.systemGrayColor;
        NSString *title = stuck ? WQML(@"RESTORE_RESULT_STUCK_TITLE", @"恢复没有完成，也没能退回")
                        : rolledBack ? WQML(@"RESTORE_RESULT_BACK_TITLE", @"恢复没有完成")
                                     : WQML(@"RESTORE_RESULT_NO_TITLE", @"没有开始恢复");
        NSString *line = stuck ? WQML(@"RESTORE_RESULT_STUCK", @"回到备份页会提示修复，可以退回恢复前的样子")
                       : rolledBack ? [NSString stringWithFormat:WQML(@"RESTORE_RESULT_BACK", @"已退回原样，%@的数据和恢复前一样"), _appName]
                                    : [NSString stringWithFormat:WQML(@"RESTORE_RESULT_NO", @"没有改动%@的数据"), _appName];
        [views addObjectsFromArray:@[[self markWithSymbol:symbol tint:tint],
            [self centered:title size:23 weight:UIFontWeightBold color:UIColor.labelColor],
            [self centered:line size:14 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor],
            [self whyCard:reason], self.spacer]];
        if (!stuck) {
            UIButton *again = WQMFlowButton(WQML(@"RESTORE_RESULT_AGAIN", @"再试一次"), YES, ^{
                typeof(self) self = weakSelf;
                if (!self) return;
                self->_vouched = NO;
                [self checkRunStateThenShow];
            });
            again.accessibilityIdentifier = @"restoreFlow.again";
            [views addObject:again];
        }
        [views addObject:WQMFlowButton(WQML(@"DONE", @"完成"), stuck, ^{ [weakSelf closeWithSuccess:NO]; })];
    }
    UIStackView *page = [self column:views];
    if (views.count > 2) {
        [page setCustomSpacing:4 afterView:views[1]];
        [page setCustomSpacing:18 afterView:views[2]];
    }
    page.accessibilityIdentifier = outcome == WQMRestoreOutcomeRestored ? @"restoreFlow.result.ok" : @"restoreFlow.result.failed";
    [self showPage:page];
}

- (void)showRepairResult:(BOOL)success message:(NSString *)message
{
    __weak typeof(self) weakSelf = self;
    [WQMTheme notifyHaptic:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:
        [self markWithSymbol:success ? @"checkmark.circle.fill" : @"exclamationmark.circle.fill"
                        tint:success ? UIColor.systemGreenColor : UIColor.systemRedColor],
        [self centered:success ? WQML(@"RESTORE_REPAIR_DONE", @"已退回恢复前的样子") : WQML(@"RECOVERY_INCOMPLETE_TITLE", @"修复未完成")
                  size:23 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:success ? [NSString stringWithFormat:WQML(@"RESTORE_RESULT_BACK", @"已退回原样，%@的数据和恢复前一样"), _appName]
                               : WQML(@"RESTORE_REPAIR_FAILED", @"可以稍后在备份页再试")
                  size:14 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor], nil];
    if (!success) [views addObject:[self whyCard:message]];
    [views addObject:self.spacer];
    [views addObject:WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeWithSuccess:success]; })];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:4 afterView:views[1]];
    [page setCustomSpacing:18 afterView:views[2]];
    page.accessibilityIdentifier = success ? @"restoreFlow.result.ok" : @"restoreFlow.result.failed";
    [self showPage:page];
}

- (void)openApp
{
    NSString *bundleID = _bundleID;
    NSString *name = _appName;
    [self closeWithSuccess:YES];
    if (WQMOpenAppWithBundleIdentifier(bundleID)) return;
    [WQMAlertPresenter presentAlertWithTitle:[NSString stringWithFormat:WQML(@"RESTORE_OPEN_FAILED_TITLE", @"没能打开%@"), name]
                                     message:WQML(@"RESTORE_OPEN_FAILED", @"请从主屏幕打开它。")];
}

#pragma mark Leaving

- (void)closeTapped
{
    if (_running) return;
    [self closeWithSuccess:_succeeded];
}

- (void)closeWithSuccess:(BOOL)success
{
    void (^finish)(BOOL) = _ran ? self.finishHandler : nil;
    self.finishHandler = nil;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (finish) finish(success);
    }];
}

/// Swiped down (only possible while nothing runs).
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    void (^finish)(BOOL) = _ran ? self.finishHandler : nil;
    self.finishHandler = nil;
    if (finish) finish(_succeeded);
}

#if DEBUG
#pragma mark UI checks

- (void)debugStart
{
    NSString *page = self.debugStartPage;
    if ([page isEqualToString:@"running"]) { _runCheck = WQMRestoreRunCheckRunning; [self showConfirm]; }
    else if ([page isEqualToString:@"unknown"]) { _runCheck = WQMRestoreRunCheckUnknown; [self showConfirm]; }
    else if ([page isEqualToString:@"repair"]) {
        _repair = @{@"BundleID": _bundleID, @"DisplayName": _appName, @"Parts": _parts,
                    @"SafetyCreated": [NSDate dateWithTimeIntervalSinceNow:-900], @"SafetyBytes": @(89000000)};
        [self showConfirm];
    }
    else if ([page isEqualToString:@"progress"]) [self debugProgress];
    else if ([page isEqualToString:@"ok"] || [page isEqualToString:@"back"] || [page isEqualToString:@"no"]) {
        _started = [NSDate dateWithTimeIntervalSinceNow:-21];
        WQMRestoreOutcome outcome = [page isEqualToString:@"ok"] ? WQMRestoreOutcomeRestored
                                  : [page isEqualToString:@"back"] ? WQMRestoreOutcomeRolledBack : WQMRestoreOutcomeNotStarted;
        [self showResultFor:outcome reason:[page isEqualToString:@"back"]
            ? @"写入 Library 时出错（空间不足）。清理出空间后可以再试。"
            : @"保存当前数据之后，App 的数据又变了，它可能还在后台运行。从多任务里划掉它，再试一次。"];
    }
    else [self showConfirm];
}

- (void)debugProgress
{
    NSArray<NSNumber *> *stages = @[@(WQMRestoreStageSafety), @(WQMRestoreStageWrite), @(WQMRestoreStageCheck)];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSNumber *stage in stages) [names addObject:[self stageName:(WQMRestoreStage)stage.integerValue]];
    [self showRunningPageWithTitle:WQML(@"RESTORE_PROGRESS_TITLE", @"正在恢复") stages:stages names:names];
    [self stage:(WQMRestoreStage)stages[0].integerValue fraction:1];
    [self stage:(WQMRestoreStage)stages[1].integerValue fraction:0.45];
}
#endif

@end
