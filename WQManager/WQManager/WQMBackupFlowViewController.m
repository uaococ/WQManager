#import "WQMBackupFlowViewController.h"
#import "WQMAppModel.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMCloseAppGuideView.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMFlowKit.h"

static NSString *const kWQMCloseGuideSeenKey = @"WQMBackupCloseGuideSeen";

typedef NS_ENUM(NSInteger, WQMGuideState) {
    WQMGuideStateFirst = 0,
    WQMGuideStateRunning,
};

#pragma mark - Flow

@interface WQMBackupFlowViewController () <UIAdaptivePresentationControllerDelegate>
@end

@implementation WQMBackupFlowViewController {
    WQMAppModel *_app;
    WQMBackupScopeDescriptor *_scope;
    WQMCloseAppGuideView *_guide;
    // running
    CAShapeLayer *_ring;
    UILabel *_percent, *_nowLine;
    NSArray<UIView *> *_segmentBars;
    NSArray<UILabel *> *_segmentNames;
    NSArray<NSNumber *> *_segmentPhases;
    NSMutableDictionary<NSNumber *, NSNumber *> *_phaseFractions;
    NSArray<UIView *> *_tips;
    NSTimer *_tipTimer;
    NSInteger _tip;
    NSDate *_started;
    BOOL _running;
    WQMBackupRecord *_result;
}

- (instancetype)initWithApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _app = app;
    _scope = scope;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.presentationController.delegate = self;
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive)
                                               name:UIApplicationDidBecomeActiveNotification object:nil];
    [self decideStart];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_tipTimer invalidate];
}

/// The close button of a page header (WQMFlowSheetViewController).
- (void)closeTapped
{
    [self cancel];
}

#pragma mark Start: close the app first when needed

- (void)decideStart
{
#if DEBUG
    if (self.debugStartPage.length) { [self debugStart]; return; }
#endif
    __weak typeof(self) weakSelf = self;
    NSString *bundleID = _app.bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQAppRunState state = wq_app_run_state(bundleID);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            if (state == WQAppRunStateRunning) [self showGuide:WQMGuideStateRunning];
            else if (![NSUserDefaults.standardUserDefaults boolForKey:kWQMCloseGuideSeenKey]) [self showGuide:WQMGuideStateFirst];
            else [self showStart];
        });
    });
}

- (void)showGuide:(WQMGuideState)state
{
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIView *header = [self headerWithTitle:[NSString stringWithFormat:WQML(@"BACKUP_FLOW_CLOSE_TITLE", @"先关闭%@"), name]
                                  subtitle:WQML(@"BACKUP_FLOW_CLOSE_SUBTITLE", @"运行中的数据可能只写了一半") closable:YES];
    _guide = [[WQMCloseAppGuideView alloc] initWithAppName:name];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    __weak typeof(self) weakSelf = self;
    if (state == WQMGuideStateRunning) {
        UIView *chip = WQMFlowChip(UIColor.systemRedColor, @"!", [NSString stringWithFormat:WQML(@"BACKUP_FLOW_RUNNING", @"%@ 正在运行"), name],
                                   WQML(@"BACKUP_FLOW_RUNNING_DETAIL", @"关闭后回到这里会自动继续"));
        chip.accessibilityIdentifier = @"backupFlow.running";
        [views addObject:chip];
    }
    [views addObject:_guide];
    [views addObject:self.spacer];
    if (state == WQMGuideStateFirst) {
        [views addObject:WQMFlowButton(WQML(@"BACKUP_FLOW_CLOSED_CONTINUE", @"已关闭，继续"), YES, ^{ [weakSelf closedTapped]; })];
    } else {
        [views addObject:WQMFlowButton(WQML(@"BACKUP_FLOW_RECHECK", @"重新检查"), YES, ^{ [weakSelf recheck]; })];
    }
    [views addObject:WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf cancel]; })];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = state == WQMGuideStateRunning ? @"backupFlow.guide.running" : @"backupFlow.guide.first";
    [self showPage:page];
    [_guide startAnimating];
}

- (void)closedTapped
{
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kWQMCloseGuideSeenKey];
    [self recheck];
}

/// Still running: the guide stays (with the red notice). Closed: on to the start page.
- (void)recheck
{
    __weak typeof(self) weakSelf = self;
    NSString *bundleID = _app.bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQAppRunState state = wq_app_run_state(bundleID);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self->_running) return;
            if (state == WQAppRunStateRunning) {
                if ([self.currentPage.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeError];
                    [UIView animateWithDuration:0.08 animations:^{ self.currentPage.transform = CGAffineTransformMakeTranslation(8, 0); }
                                     completion:^(BOOL finished) {
                        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.3 initialSpringVelocity:1 options:0
                                         animations:^{ self.currentPage.transform = CGAffineTransformIdentity; } completion:nil];
                    }];
                } else {
                    [self showGuide:WQMGuideStateRunning];
                }
                return;
            }
            [self showClosedThenStart];
        });
    });
}

- (void)showClosedThenStart
{
    if ([self.currentPage.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) {
        NSString *name = _app.displayName ?: _app.bundleIdentifier;
        UIView *chip = WQMFlowChip(UIColor.systemGreenColor, @"✓", [NSString stringWithFormat:WQML(@"BACKUP_FLOW_CLOSED", @"%@ 已关闭"), name],
                                   WQML(@"BACKUP_FLOW_CONTINUING", @"正在继续…"));
        UIStackView *stack = (UIStackView *)self.currentPage;
        for (UIView *view in stack.arrangedSubviews) {
            if (![view.accessibilityIdentifier isEqualToString:@"backupFlow.running"]) continue;
            NSUInteger index = [stack.arrangedSubviews indexOfObject:view];
            [view removeFromSuperview];
            [stack insertArrangedSubview:chip atIndex:index];
            break;
        }
        [self fitSheet];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self showStart]; });
        return;
    }
    [self showStart];
}

/// Back from the app switcher: check again without a tap.
- (void)appBecameActive
{
    if ([self.currentPage.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) [self recheck];
}

#pragma mark Start

- (void)showStart
{
    [_guide stopAnimating];
    _guide = nil;
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIView *header = [self headerWithTitle:_scope.title subtitle:name closable:YES];
    __weak typeof(self) weakSelf = self;
    UIButton *start = WQMFlowButton(WQML(@"BACKUP_START", @"开始备份"), YES, ^{ [weakSelf run]; });
    start.accessibilityIdentifier = @"backupFlow.start";
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    if (_scope.detail.length) [views addObject:[self note:_scope.detail]];
    [views addObjectsFromArray:@[self.spacer, start,
                                WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf cancel]; })]];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"backupFlow.choice";
    [self showPage:page];
}

#pragma mark Running

- (UIView *)tipWithText:(NSString *)text
{
    UIImageView *shield = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.shield.fill"]];
    shield.tintColor = UIColor.systemGreenColor;
    [shield setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[shield, WQMFlowLabel(text, 14, UIFontWeightSemibold, UIColor.labelColor)]];
    row.spacing = 9;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (void)run
{
    if (_running) return;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    _started = NSDate.date;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [self showRunningPage];

    WQMBackupService *service = [WQMBackupService new];
    __weak typeof(self) weakSelf = self;
    service.phaseHandler = ^(WQMBackupPhase phase, double fraction) { [weakSelf phase:phase fraction:fraction]; };
    [service backupApp:_app selection:_scope reason:@"" progress:nil completion:^(WQMBackupRecord *backup, NSError *error) {
        [weakSelf finishedWithBackup:backup error:error];
    }];
}

/// Ring with the percentage, the current step, one segment per phase, a rotating line.
- (void)showRunningPage
{
    UIView *ring = [UIView new];
    [ring.widthAnchor constraintEqualToConstant:84].active = YES;
    [ring.heightAnchor constraintEqualToConstant:84].active = YES;
    CAShapeLayer *track = [CAShapeLayer layer];
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(42, 42) radius:38 startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES];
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
    UILabel *title = WQMFlowLabel(WQML(@"BACKUP_PROGRESS_TITLE", @"正在备份"), 22, UIFontWeightBold, UIColor.labelColor);
    _nowLine = WQMFlowLabel(WQML(@"BACKUP_FLOW_NOW_COPY", @"复制数据…"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[title, _nowLine]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[ring, texts]];
    top.spacing = 16;
    top.alignment = UIStackViewAlignmentCenter;

    _segmentPhases = @[@(WQMBackupPhaseCopy), @(WQMBackupPhaseCheck)];
    NSArray<NSString *> *names = @[WQML(@"BACKUP_FLOW_SEG_COPY", @"复制"),
                                   WQML(@"BACKUP_FLOW_SEG_CHECK", @"核对")];
    NSMutableArray *bars = [NSMutableArray new], *labels = [NSMutableArray new];
    UIStackView *segments = [UIStackView new];
    segments.distribution = UIStackViewDistributionFillEqually;
    segments.spacing = 6;
    for (NSString *name in names) {
        WQMFlowBar *track = [WQMFlowBar new];
        [track.heightAnchor constraintEqualToConstant:5].active = YES;
        WQMFlowBar *bar = track;
        UILabel *label = WQMFlowLabel(name, 12.5, UIFontWeightSemibold, UIColor.tertiaryLabelColor);
        label.textAlignment = NSTextAlignmentCenter;
        UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[track, label]];
        column.axis = UILayoutConstraintAxisVertical;
        column.spacing = 7;
        [segments addArrangedSubview:column];
        [bars addObject:bar];
        [labels addObject:label];
    }
    _segmentBars = bars;   // WQMFlowBar
    _segmentNames = labels;
    _phaseFractions = [NSMutableDictionary new];

    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:top, segments, nil];
    {
        UIView *tipBox = [UIView new];
        tipBox.backgroundColor = UIColor.tertiarySystemFillColor;
        tipBox.layer.cornerRadius = 16;
        tipBox.layer.cornerCurve = kCACornerCurveContinuous;
        tipBox.clipsToBounds = YES;
        [tipBox.heightAnchor constraintEqualToConstant:48].active = YES;
        NSArray<NSString *> *lines = @[WQML(@"BACKUP_FLOW_TIP_2", @"改动一个字节也会被发现"),
                                       WQML(@"BACKUP_FLOW_TIP_3", @"不出现在「文件」App"), WQML(@"BACKUP_FLOW_TIP_4", @"恢复前会先自动留底")];
        NSMutableArray *tips = [NSMutableArray new];
        for (NSString *line in lines) {
            UIView *tip = [self tipWithText:line];
            tip.translatesAutoresizingMaskIntoConstraints = NO;
            [tipBox addSubview:tip];
            [NSLayoutConstraint activateConstraints:@[[tip.leadingAnchor constraintEqualToAnchor:tipBox.leadingAnchor constant:14],
                                                      [tip.trailingAnchor constraintLessThanOrEqualToAnchor:tipBox.trailingAnchor constant:-14],
                                                      [tip.centerYAnchor constraintEqualToAnchor:tipBox.centerYAnchor]]];
            tip.alpha = tips.count ? 0 : 1;
            [tips addObject:tip];
        }
        _tips = tips;
        _tip = 0;
        [views addObject:tipBox];
        __weak typeof(self) weakSelf = self;
        _tipTimer = [NSTimer scheduledTimerWithTimeInterval:2.6 repeats:YES block:^(__unused NSTimer *timer) { [weakSelf nextTip]; }];
    }
    [views addObject:self.spacer];
    [views addObject:[self note:WQML(@"BACKUP_FLOW_KEEP_OPEN", @"保持在前台 · 锁屏会暂停")]];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:22 afterView:top];
    [page setCustomSpacing:18 afterView:segments];
    page.accessibilityIdentifier = @"backupFlow.running";
    [self showPage:page];
}

- (void)nextTip
{
    if (_tips.count < 2) return;
    UIView *old = _tips[(NSUInteger)_tip];
    _tip = (_tip + 1) % (NSInteger)_tips.count;
    UIView *next = _tips[(NSUInteger)_tip];
    if (WQMTheme.shouldReduceMotion) { old.alpha = 0; next.alpha = 1; return; }
    next.transform = CGAffineTransformMakeTranslation(0, 14);
    [UIView animateWithDuration:0.45 animations:^{
        old.alpha = 0;
        old.transform = CGAffineTransformMakeTranslation(0, -14);
        next.alpha = 1;
        next.transform = CGAffineTransformIdentity;
    }];
}

- (void)phase:(WQMBackupPhase)phase fraction:(double)fraction
{
    NSNumber *key = @(phase);
    if (fraction < _phaseFractions[key].doubleValue) return;   // only ever forward
    _phaseFractions[key] = @(fraction);
    NSArray<NSNumber *> *weights = @[@0.6, @0.4];
    double total = 0;
    NSNumber *current = nil;
    for (NSUInteger index = 0; index < _segmentPhases.count; index++) {
        double value = _phaseFractions[_segmentPhases[index]].doubleValue;
        total += value * weights[index].doubleValue;
        WQMFlowBar *bar = (WQMFlowBar *)_segmentBars[index];
        bar.fillColor = value >= 1 ? UIColor.systemGreenColor : UIColor.labelColor;
        if (fabs(bar.fraction - value) > 0.001) bar.fraction = value;
        _segmentNames[index].textColor = value > 0 ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        // The step in progress: the last one started and not finished.
        if (value > 0 && value < 1) current = _segmentPhases[index];
    }
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.25];
    _ring.strokeEnd = total;
    [CATransaction commit];
    _percent.text = [NSString stringWithFormat:@"%.0f%%", MIN(total * 100, 99)];
    NSDictionary<NSNumber *, NSString *> *lines = @{
        @(WQMBackupPhaseCopy): WQML(@"BACKUP_FLOW_NOW_COPY", @"复制数据…"),
        @(WQMBackupPhaseCheck): WQML(@"BACKUP_FLOW_NOW_CHECK", @"核对有没有变化…")};
    if (current && lines[current]) _nowLine.text = lines[current];
}

- (void)finishedWithBackup:(WQMBackupRecord *)backup error:(NSError *)error
{
    _running = NO;
    [_tipTimer invalidate];
    _tipTimer = nil;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    [WQMLongOperationBanner.shared releaseQuietOperation];
    if (!backup) {
        self.modalInPresentation = NO;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:WQML(@"BACKUP_FAILED_TITLE", @"备份失败")
                             message:error.localizedDescription ?: WQML(@"BACKUP_FAILED_UNKNOWN", @"备份没有完成，请重试。")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) { [weakSelf closeWith:nil view:NO]; }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    _result = backup;
    [self showDone:backup];
}

#pragma mark Done

- (UIView *)fact:(NSString *)symbol tint:(UIColor *)tint title:(NSString *)title detail:(NSString *)detail
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.tintColor = tint;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:24].active = YES;   // texts line up whatever the symbol
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[WQMFlowLabel(title, 15, UIFontWeightSemibold, UIColor.labelColor),
                                                                         WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 11;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (void)showDone:(WQMBackupRecord *)backup
{
    [self showDoneWithBytes:backup.totalBytes backup:backup];
}

- (void)showDoneWithBytes:(unsigned long long)bytes backup:(nullable WQMBackupRecord *)backup
{
    UIView *mark = [UIView new];
    [mark.widthAnchor constraintEqualToConstant:76].active = YES;
    [mark.heightAnchor constraintEqualToConstant:76].active = YES;
    CAShapeLayer *disc = [CAShapeLayer layer];
    disc.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 76, 76)].CGPath;
    disc.fillColor = UIColor.systemGreenColor.CGColor;
    disc.frame = CGRectMake(0, 0, 76, 76);
    CAShapeLayer *tick = [CAShapeLayer layer];
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(24, 39)];
    [path addLineToPoint:CGPointMake(34, 49)];
    [path addLineToPoint:CGPointMake(53, 28)];
    tick.path = path.CGPath;
    tick.strokeColor = UIColor.whiteColor.CGColor;
    tick.fillColor = UIColor.clearColor.CGColor;
    tick.lineWidth = 5;
    tick.lineCap = kCALineCapRound;
    tick.lineJoin = kCALineJoinRound;
    [mark.layer addSublayer:disc];
    [mark.layer addSublayer:tick];
    UIView *markRow = [UIView new];
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [markRow addSubview:mark];
    [NSLayoutConstraint activateConstraints:@[[mark.centerXAnchor constraintEqualToAnchor:markRow.centerXAnchor],
                                              [mark.topAnchor constraintEqualToAnchor:markRow.topAnchor constant:10],
                                              [mark.bottomAnchor constraintEqualToAnchor:markRow.bottomAnchor]]];

    UILabel *title = WQMFlowLabel(WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成"), 23, UIFontWeightBold, UIColor.labelColor);
    title.textAlignment = NSTextAlignmentCenter;
    NSInteger seconds = MAX(1, (NSInteger)lround(-_started.timeIntervalSinceNow));
    NSString *took = seconds < 60 ? [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_SECONDS", @"用时 %ld 秒"), (long)seconds]
                                  : [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_MINUTES", @"用时 %ld 分 %ld 秒"), (long)seconds / 60, (long)seconds % 60];
    UILabel *subtitle = WQMFlowLabel([NSString stringWithFormat:@"%@ · %@", WQMFormatBytes(bytes), took],
                                     14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    subtitle.textAlignment = NSTextAlignmentCenter;
    UIStackView *facts = [UIStackView new];
    facts.axis = UILayoutConstraintAxisVertical;
    facts.spacing = 12;
    facts.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    facts.layoutMarginsRelativeArrangement = YES;
    facts.backgroundColor = UIColor.tertiarySystemFillColor;
    facts.layer.cornerRadius = 20;
    [facts addArrangedSubview:[self fact:@"checkmark.circle.fill" tint:UIColor.systemGreenColor title:WQML(@"BACKUP_FLOW_DONE_CHECKED", @"已核对")
                                  detail:WQML(@"BACKUP_FLOW_DONE_CHECKED_DETAIL", @"与 App 中的数据一致")]];
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeWith:backup view:NO]; });
    UIButton *view = WQMFlowButton(WQML(@"BACKUP_FLOW_VIEW", @"查看备份"), NO, ^{ [weakSelf closeWith:backup view:YES]; });
    UIStackView *page = [self column:@[markRow, title, subtitle, facts, self.spacer, done, view]];
    [page setCustomSpacing:4 afterView:title];
    [page setCustomSpacing:20 afterView:subtitle];
    page.accessibilityIdentifier = @"backupFlow.done";
    [self showPage:page];
    self.modalInPresentation = NO;
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    _percent.text = @"100%";

    if (WQMTheme.shouldReduceMotion) return;
    CABasicAnimation *pop = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.3;
    pop.toValue = @1;
    pop.duration = 0.45;
    pop.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :1.4 :0.4 :1];
    [disc addAnimation:pop forKey:@"pop"];
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.beginTime = CACurrentMediaTime() + 0.3;
    draw.duration = 0.35;
    draw.fillMode = kCAFillModeBackwards;
    [tick addAnimation:draw forKey:@"draw"];
}

#if DEBUG
#pragma mark UI checks

- (void)debugStart
{
    NSString *page = self.debugStartPage;
    if ([page isEqualToString:@"first"]) [self showGuide:WQMGuideStateFirst];
    else if ([page isEqualToString:@"running"]) [self showGuide:WQMGuideStateRunning];
    else if ([page isEqualToString:@"progress"] || [page isEqualToString:@"done"]) [self debugProgressEndingInDone:[page isEqualToString:@"done"]];
    else [self showStart];
}

/// The running page with the phases advancing on a timer, without any backup.
- (void)debugProgressEndingInDone:(BOOL)toDone
{
    _started = [NSDate dateWithTimeIntervalSinceNow:-10];
    [self showRunningPage];
    __block double step = 0;
    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        typeof(self) self = weakSelf;
        if (!self) { [timer invalidate]; return; }
        step += 0.01;
        [self phase:WQMBackupPhaseCopy fraction:MIN(1, step / 0.6)];
        double check = MIN(1, MAX(0, (step - 0.3) / 0.5));
        [self phase:WQMBackupPhaseCheck fraction:check];
        if (check >= 1 || (!toDone && step >= 0.7)) {
            [timer invalidate];
            if (toDone) {
                [self->_tipTimer invalidate];
                [self showDoneWithBytes:1210000000 backup:nil];
            }
        }
    }];
}
#endif

#pragma mark Leaving

- (void)cancel
{
    if (_running) return;
    [self closeWith:nil view:NO];
}

- (void)closeWith:(WQMBackupRecord *)backup view:(BOOL)view
{
    [_guide stopAnimating];
    void (^finish)(WQMBackupRecord *) = self.finishHandler;
    void (^viewBackup)(WQMBackupRecord *) = self.viewBackupHandler;
    WQMBackupRecord *made = backup ?: _result;
    UIViewController *host = self.presentingViewController;
    [host dismissViewControllerAnimated:YES completion:^{
        if (finish) finish(made);
        if (view && made && viewBackup) viewBackup(made);
    }];
}

/// Swiped down (only possible while nothing is running).
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    [_guide stopAnimating];
    if (self.finishHandler) self.finishHandler(_result);
}

@end
