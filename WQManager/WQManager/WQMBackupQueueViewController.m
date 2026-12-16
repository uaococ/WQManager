#import "WQMBatchBackupSheet.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBatchRunViews.h"
#import "WQMBackupQueue.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMBackupListCells.h"
#import "WQMAppModel.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMSlidingSegmentView.h"
#import "WQMTheme.h"

#pragma mark - Helpers

/// Only an app with a known, reachable container can be backed up.
static BOOL WQMBatchAppAvailable(WQMAppModel *app)
{
    return app.accessAvailable && app.identityKnown && app.bundleIdentifier.length > 0;
}

static BOOL WQMBatchJobFinished(WQMBackupJob *job)
{
    return job.status == WQMBackupJobSucceeded || job.status == WQMBackupJobFailed || job.status == WQMBackupJobCancelled;
}

#pragma mark - Tile

/// One app in the grid: icon on a disc, name, size and a round check.
@interface WQMBatchTile : UIControl
@property (nonatomic, copy, nullable) NSString *appKey;
@property (nonatomic, readonly) BOOL checked;
@property (nonatomic, readonly) BOOL available;
- (void)configureWithApp:(nullable WQMAppModel *)app checked:(BOOL)checked available:(BOOL)available;
- (void)setChecked:(BOOL)checked animated:(BOOL)animated;
@end

@implementation WQMBatchTile {
    WQMBackupIconDisc *_disc;
    NSString *_displayName;
    UILabel *_nameLabel;
    UILabel *_sizeLabel;
    UIView *_checkRing;
    UIImageView *_checkMark;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 22;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.isAccessibilityElement = YES;

        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:32];
        _nameLabel = WQMMakeLabel(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 20), UIColor.labelColor, 1);
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sizeLabel = WQMMakeLabel(WQMScaledFont(11, UIFontWeightRegular, UIFontTextStyleCaption2, 18), UIColor.secondaryLabelColor, 1);
        _sizeLabel.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, _nameLabel, _sizeLabel]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 7;
        [stack setCustomSpacing:2 afterView:_nameLabel];
        stack.userInteractionEnabled = NO;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];

        _checkRing = [UIView new];
        _checkRing.userInteractionEnabled = NO;
        _checkRing.layer.cornerRadius = 11;
        _checkRing.translatesAutoresizingMaskIntoConstraints = NO;
        _checkMark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]]];
        _checkMark.tintColor = UIColor.whiteColor;
        _checkMark.contentMode = UIViewContentModeCenter;
        _checkMark.translatesAutoresizingMaskIntoConstraints = NO;
        [_checkRing addSubview:_checkMark];
        [self addSubview:_checkRing];

        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:6],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_nameLabel.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-12],
            [_checkRing.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
            [_checkRing.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_checkRing.widthAnchor constraintEqualToConstant:22],
            [_checkRing.heightAnchor constraintEqualToConstant:22],
            [_checkMark.centerXAnchor constraintEqualToAnchor:_checkRing.centerXAnchor],
            [_checkMark.centerYAnchor constraintEqualToAnchor:_checkRing.centerYAnchor],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMBatchTile *tile, __unused UITraitCollection *previous) { [tile updateColors]; }];
    }
    return self;
}

- (void)configureWithApp:(WQMAppModel *)app checked:(BOOL)checked available:(BOOL)available
{
    self.transform = CGAffineTransformIdentity;
    [self.layer removeAllAnimations];
    self.appKey = app.bundleIdentifier;
    self.hidden = NO;
    if (!app) {
        // An empty slot at the end of the last row keeps the columns even.
        self.alpha = 0;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        return;
    }
    _available = available;
    self.alpha = available ? 1 : 0.4;
    self.userInteractionEnabled = available;
    self.isAccessibilityElement = YES;
    _displayName = [app.displayName copy];
    // The disc asks for the icon and follows it: a skeleton while loading, then it pops in.
    [_disc showIconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName animated:NO];
    _nameLabel.text = app.displayName;
    _sizeLabel.text = !WQMBatchAppAvailable(app) ? WQML(@"BATCH_RESTRICTED", @"受限")
        : (app.sizeKnown ? WQMFormatBytes(app.dataSize) : (app.formattedSize ?: @"—"));
    self.accessibilityIdentifier = [NSString stringWithFormat:@"backup.queue.app.%@", app.bundleIdentifier ?: @""];
    [self setChecked:checked animated:NO];
}

- (void)setChecked:(BOOL)checked animated:(BOOL)animated
{
    _checked = checked;
    [self updateColors];
    BOOL motion = animated && !WQMTheme.shouldReduceMotion && self.window;
    if (checked) {
        _checkMark.alpha = 1;
        if (motion) {
            _checkMark.transform = CGAffineTransformMakeScale(0.01, 0.01);
            [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                                options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{ self->_checkMark.transform = CGAffineTransformIdentity; } completion:nil];
        } else {
            _checkMark.transform = CGAffineTransformIdentity;
        }
    } else if (motion) {
        [UIView animateWithDuration:0.15 animations:^{ self->_checkMark.alpha = 0; }];
    } else {
        _checkMark.alpha = 0;
    }
    if (!self.isAccessibilityElement) return;
    self.accessibilityLabel = _nameLabel.text;
    if (!_available) {
        self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitNotEnabled;
        self.accessibilityValue = WQML(@"BATCH_RESTRICTED", @"受限");
    } else {
        self.accessibilityTraits = checked ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
        self.accessibilityValue = [NSString stringWithFormat:@"%@，%@",
            checked ? WQML(@"BATCH_SELECTED_A11Y", @"已选择") : WQML(@"BATCH_UNSELECTED_A11Y", @"未选择"),
            _sizeLabel.text ?: @""];
    }
}

- (void)updateColors
{
    UITraitCollection *traits = self.traitCollection;
    CGColorRef accent = [WQMTheme.accentColor resolvedColorWithTraitCollection:traits].CGColor;
    self.backgroundColor = _checked ? WQMTheme.heroCardColor : WQMSoftFillColor();
    self.layer.borderWidth = _checked ? 2 : 0;
    self.layer.borderColor = accent;
    _checkRing.backgroundColor = _checked ? WQMTheme.accentColor : UIColor.clearColor;
    _checkRing.layer.borderWidth = _checked ? 0 : 1.5;
    _checkRing.layer.borderColor = [UIColor.tertiaryLabelColor resolvedColorWithTraitCollection:traits].CGColor;
    _checkMark.tintColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    if (_available) WQMMotionPress(self, highlighted);
}

@end

#pragma mark - Grid row

/// Three tiles side by side.
@interface WQMBatchGridCell : UITableViewCell
@property (nonatomic, copy, readonly) NSArray<WQMBatchTile *> *tiles;
@property (nonatomic, copy, nullable) void (^tileTapped)(WQMBatchTile *tile);
@end

@implementation WQMBatchGridCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        NSMutableArray<WQMBatchTile *> *tiles = [NSMutableArray new];
        for (NSUInteger index = 0; index < 3; index++) {
            WQMBatchTile *tile = [WQMBatchTile new];
            [tile addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [tiles addObject:tile];
        }
        _tiles = tiles;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:tiles];
        row.distribution = UIStackViewDistributionFillEqually;
        row.alignment = UIStackViewAlignmentFill;
        row.spacing = 10;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
        self.accessibilityElements = tiles;
    }
    return self;
}

- (void)tapped:(WQMBatchTile *)tile
{
    if (self.tileTapped) self.tileTapped(tile);
}

@end

#pragma mark - Controller

@implementation WQMBackupQueueViewController {
    NSArray<WQMAppModel *> *_apps;
    /// The apps in grid order: those that can be backed up first.
    NSArray<WQMAppModel *> *_gridApps;
    NSMutableSet<NSString *> *_selected;
    WQMBackupQueue *_queue;
    BOOL _previousIdleTimerDisabled;
    UIBackgroundTaskIdentifier _backgroundTask;
    BOOL _ownsOperation;

    /// The page shows the round's progress instead of the grid.
    BOOL _showingRun;
    /// Which of the two the table was last loaded for.
    BOOL _renderedRun;
    /// The tiles are flying off: the run view waits for them.
    BOOL _launching;
    BOOL _wasRunning;

    UIStackView *_selectHeader;
    UILabel *_summaryLabel;
    UILabel *_restrictedLabel;
    UIView *_resumeNotice;
    UILabel *_resumeLabel;
    UIView *_retryNotice;
    UILabel *_retryLabel;

    // The run (mu/WQManager-批量备份进度与结果-demo-v3.html): the app being backed up and three
    // numbers while running; the batch's icons stacked with a badge and one line when it stops.
    UIStackView *_runHeader;
    WQMBatchAppIconView *_currentIcon;
    WQMBatchStackView *_stack;
    UILabel *_runTitle;
    UILabel *_runDetail;
    WQMBatchStatCard *_stats;
    /// The groups of the run's list, each a list of job indexes, with a title and whether it alerts.
    NSArray<NSDictionary *> *_groups;
    NSString *_groupsKey;
    NSInteger _currentJob;
    NSDate *_currentStartedAt;
    NSTimer *_clock;
    NSSet<NSString *> *_retrySubset;
    UIVisualEffectView *_runDock;
    NSLayoutConstraint *_runDockBottom;
    UIStackView *_runButtons;
    NSString *_runDockKey;

    UIVisualEffectView *_dock;
    NSLayoutConstraint *_dockBottom;
    WQMSlidingSegmentView *_scopeControl;
    UIButton *_startButton;
    NSString *_barTitle;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _apps = apps; _backgroundTask = UIBackgroundTaskInvalid;
        _selected = [NSMutableSet new];
        _currentJob = -1;
        [self rebuildGridApps];
        _queue = [[WQMBackupQueue alloc] initWithExecutor:^(WQMAppModel *app, NSInteger scope, void (^progress)(NSString *), void (^completion)(BOOL, NSString *, unsigned long long)) {
            WQMBackupService *service = [WQMBackupService new];
            [service backupApp:app scope:scope reason:@"" progress:progress completion:^(WQMBackupRecord *backup, NSError *error) {
                completion(backup != nil, error.localizedDescription ?: WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成"), backup.totalBytes);
            }];
        } storagePath:[[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"WQManager"] stringByAppendingPathComponent:@"BackupQueue.plist"]];
        [_queue resolveApps:apps];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
        __weak typeof(self) weakSelf = self;
        _queue.didChange = ^{ [weakSelf updateQueue]; };
        _queue.didFinish = ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (self->_ownsOperation) {
                UIApplication.sharedApplication.idleTimerDisabled = self->_previousIdleTimerDisabled;
                self->_ownsOperation = NO; [WQMLongOperationBanner.shared hide];
            }
            [self endBackgroundTask];
            if (self->_queue.persistenceError) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BATCH_SAVE_FAILED", @"任务记录保存失败") message:self->_queue.persistenceError];
            [self updateQueue];
        };
    }
    return self;
}

- (void)dealloc { [_clock invalidate]; [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)endBackgroundTask
{
    if (_backgroundTask != UIBackgroundTaskInvalid) { [UIApplication.sharedApplication endBackgroundTask:_backgroundTask]; _backgroundTask = UIBackgroundTaskInvalid; }
}

- (void)enteredBackground
{
    if (!_queue.running) return;
    _queue.suspended = YES;
    __weak typeof(self) weakSelf = self;
    _backgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQMBackupQueue" expirationHandler:^{ [weakSelf endBackgroundTask]; }];
    [self updateQueue];
}

- (void)enteredForeground
{
    [self endBackgroundTask];
    _queue.suspended = NO;
    [self updateQueue];
}

- (void)rebuildGridApps
{
    NSMutableArray<WQMAppModel *> *open = [NSMutableArray new], *closed = [NSMutableArray new];
    for (WQMAppModel *app in _apps) [(WQMBatchAppAvailable(app) ? open : closed) addObject:app];
    _gridApps = [open arrayByAddingObjectsFromArray:closed];
}

- (void)updateApps:(NSArray<WQMAppModel *> *)apps
{
    if (_queue.running) return;
    _apps = apps;
    [_queue resolveApps:apps];
    NSMutableSet *available = [NSMutableSet new];
    for (WQMAppModel *app in apps) if (WQMBatchAppAvailable(app)) [available addObject:app.bundleIdentifier];
    [_selected intersectSet:available];
    [self rebuildGridApps];
    if (self.isViewLoaded) {
        [self updateSelectHeader];
        [self updateNavigationItem];
        [self updateStartButton];
        if (!_showingRun) [self.tableView reloadData];
    }
}

#pragma mark View

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"BATCH_BACKUP", @"批量备份");
    WQMInstallLeadingTitle(self);
    self.view.tintColor = WQMTheme.accentColor;
    UITableView *table = self.tableView;
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 130;
    table.sectionHeaderTopPadding = 0;
    table.accessibilityIdentifier = @"backup.queue.table";
    [table registerClass:WQMBatchGridCell.class forCellReuseIdentifier:@"grid"];
    [table registerClass:WQMBatchGroupHeaderCell.class forCellReuseIdentifier:@"group"];
    [table registerClass:WQMBatchResultCell.class forCellReuseIdentifier:@"result"];

    [self buildSelectHeader];
    [self buildRunHeader];
    [self buildDock];
    [self buildRunDock];

    _showingRun = _queue.running;
    _wasRunning = _queue.running;
    [self updateQueue];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self refitHeader];
    _dockBottom.constant = -(self.tableView.safeAreaInsets.bottom + 10);
    _runDockBottom.constant = _dockBottom.constant;
    [self.tableView bringSubviewToFront:_dock];
    [self.tableView bringSubviewToFront:_runDock];
    [self updateInsets];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [scrollView bringSubviewToFront:_dock];
    [scrollView bringSubviewToFront:_runDock];
}

/// The header is a stack sized by hand: tables do not size their headers themselves.
- (void)refitHeader
{
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (!header || width <= 0) return;
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                       withHorizontalFittingPriority:UILayoutPriorityRequired
                             verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = ceil(size.height);
    if (fabs(header.frame.size.width - width) > 0.5 || fabs(header.frame.size.height - height) > 0.5) {
        header.frame = CGRectMake(0, 0, width, height);
        self.tableView.tableHeaderView = header;
    }
}

- (void)updateInsets
{
    UIView *dock = _showingRun ? _runDock : _dock;
    CGFloat bottom = dock.hidden ? 24 : CGRectGetHeight(dock.bounds) + 24;
    UIEdgeInsets insets = self.tableView.contentInset;
    if (fabs(insets.bottom - bottom) < 0.5) return;
    insets.bottom = bottom;
    self.tableView.contentInset = insets;
    UIEdgeInsets indicators = self.tableView.verticalScrollIndicatorInsets;
    indicators.bottom = bottom;
    self.tableView.verticalScrollIndicatorInsets = indicators;
}

#pragma mark Selection header

- (UIView *)noticeWithLabel:(UILabel *__strong *)labelOut button:(NSString *)title action:(SEL)action identifier:(NSString *)identifier
{
    UIView *notice = [UIView new];
    notice.backgroundColor = WQMSoftFillColor();
    notice.layer.cornerRadius = 20;
    notice.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = WQMMakeLabel(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24), UIColor.labelColor, 0);
    UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = WQMTheme.accentColor;
    config.baseForegroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
    config.title = title;
    config.contentInsets = NSDirectionalEdgeInsetsMake(7, 14, 7, 14);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, button]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [notice addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:notice.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:notice.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:notice.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:notice.trailingAnchor constant:-8],
    ]];
    if (labelOut) *labelOut = label;
    return notice;
}

- (void)buildSelectHeader
{
    UILabel *resumeLabel = nil, *retryLabel = nil;
    _resumeNotice = [self noticeWithLabel:&resumeLabel button:WQML(@"BATCH_RESUME_SHORT", @"继续")
                                   action:@selector(resumeTapped) identifier:@"backup.queue.resume"];
    _resumeLabel = resumeLabel;
    _retryNotice = [self noticeWithLabel:&retryLabel button:WQML(@"BATCH_RETRY_SHORT", @"重试")
                                  action:@selector(retryTapped) identifier:@"backup.queue.retry"];
    _retryLabel = retryLabel;

    _summaryLabel = WQMMakeLabel(WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24), UIColor.secondaryLabelColor, 0);
    _summaryLabel.accessibilityIdentifier = @"backup.queue.summary";
    _restrictedLabel = WQMMakeLabel(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.tertiaryLabelColor, 0);
    _restrictedLabel.text = WQML(@"BATCH_RESTRICTED_HINT", @"受限的 App 不能选");
    _restrictedLabel.textAlignment = NSTextAlignmentRight;
    [_summaryLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_summaryLabel, _restrictedLabel]];
    summary.spacing = 8;
    summary.alignment = UIStackViewAlignmentFirstBaseline;
    summary.layoutMarginsRelativeArrangement = YES;
    summary.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 4, 0, 4);

    _selectHeader = [[UIStackView alloc] initWithArrangedSubviews:@[_resumeNotice, _retryNotice, summary]];
    _selectHeader.axis = UILayoutConstraintAxisVertical;
    _selectHeader.spacing = 8;
    [_selectHeader setCustomSpacing:14 afterView:_retryNotice];
    _selectHeader.layoutMarginsRelativeArrangement = YES;
    _selectHeader.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(4, 16, 12, 16);
    _selectHeader.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 40);
}

- (void)updateSelectHeader
{
    if (!_selectHeader) return;
    unsigned long long bytes = 0;
    NSUInteger count = 0;
    for (WQMAppModel *app in _apps) {
        if (![_selected containsObject:app.bundleIdentifier]) continue;
        count++;
        if (app.sizeKnown) bytes += app.dataSize;
    }
    if (count) {
        NSString *countText = [NSString stringWithFormat:@"%lu", (unsigned long)count];
        NSString *sizeText = WQMFormatBytes(bytes);
        NSString *text = [NSString stringWithFormat:WQML(@"BATCH_SUMMARY_SELECTED", @"已选 %@ 个 · 约 %@"), countText, sizeText];
        NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: _summaryLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
        UIFont *bold = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 24);
        NSRange first = [text rangeOfString:countText];
        if (first.location != NSNotFound) [attributed addAttributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.labelColor} range:first];
        NSRange second = [text rangeOfString:sizeText options:NSBackwardsSearch];
        if (second.location != NSNotFound) [attributed addAttributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.labelColor} range:second];
        _summaryLabel.attributedText = attributed;
    } else {
        _summaryLabel.attributedText = nil;
        _summaryLabel.text = WQML(@"BATCH_SUMMARY_NONE", @"点选要备份的 App");
    }

    BOOL restricted = NO;
    for (WQMAppModel *app in _apps) if (!WQMBatchAppAvailable(app)) { restricted = YES; break; }
    _restrictedLabel.hidden = !restricted;

    NSUInteger remaining = 0, failed = 0;
    for (WQMBackupJob *job in _queue.jobs) {
        if (job.status == WQMBackupJobPending || job.status == WQMBackupJobInterrupted) remaining++;
        if (job.status == WQMBackupJobFailed) failed++;
    }
    BOOL idle = !_queue.running;
    BOOL showResume = idle && remaining > 0, showRetry = idle && failed > 0;
    _resumeLabel.text = [NSString stringWithFormat:WQML(@"BATCH_RESUME_NOTICE", @"上次还有 %lu 个没做完"), (unsigned long)remaining];
    _retryLabel.text = [NSString stringWithFormat:WQML(@"BATCH_FAILED_NOTICE", @"%lu 个失败"), (unsigned long)failed];
    BOOL changed = _resumeNotice.hidden == showResume || _retryNotice.hidden == showRetry;
    _resumeNotice.hidden = !showResume;
    _retryNotice.hidden = !showRetry;
    if (changed && self.tableView.tableHeaderView == _selectHeader) [self.view setNeedsLayout];
}

#pragma mark Run header

- (void)buildRunHeader
{
    _currentIcon = [[WQMBatchAppIconView alloc] initWithSide:84];
    UIView *iconShadow = [UIView new];
    iconShadow.translatesAutoresizingMaskIntoConstraints = NO;
    iconShadow.layer.shadowColor = UIColor.blackColor.CGColor;
    iconShadow.layer.shadowOpacity = 0.12;
    iconShadow.layer.shadowRadius = 12;
    iconShadow.layer.shadowOffset = CGSizeMake(0, 8);
    [iconShadow addSubview:_currentIcon];
    [NSLayoutConstraint activateConstraints:@[
        [iconShadow.widthAnchor constraintEqualToConstant:84], [iconShadow.heightAnchor constraintEqualToConstant:84],
        [_currentIcon.centerXAnchor constraintEqualToAnchor:iconShadow.centerXAnchor],
        [_currentIcon.centerYAnchor constraintEqualToAnchor:iconShadow.centerYAnchor],
    ]];
    _stack = [WQMBatchStackView new];
    _runTitle = WQMMakeLabel(WQMScaledFont(24, UIFontWeightBold, UIFontTextStyleTitle2, 34), UIColor.labelColor, 2);
    _runTitle.textAlignment = NSTextAlignmentCenter;
    _runTitle.accessibilityIdentifier = @"backup.queue.current";
    _runDetail = WQMMakeLabel(WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 22), UIColor.secondaryLabelColor, 3);
    _runDetail.textAlignment = NSTextAlignmentCenter;
    UIStackView *hero = [[UIStackView alloc] initWithArrangedSubviews:@[iconShadow, _stack, _runTitle, _runDetail]];
    hero.axis = UILayoutConstraintAxisVertical;
    hero.alignment = UIStackViewAlignmentCenter;
    hero.spacing = 4;
    [hero setCustomSpacing:16 afterView:iconShadow];
    [hero setCustomSpacing:14 afterView:_stack];
    hero.isAccessibilityElement = YES;
    hero.accessibilityIdentifier = @"backup.queue.summary";

    _stats = [WQMBatchStatCard new];

    _runHeader = [[UIStackView alloc] initWithArrangedSubviews:@[hero, _stats]];
    _runHeader.axis = UILayoutConstraintAxisVertical;
    _runHeader.spacing = 18;
    _runHeader.layoutMarginsRelativeArrangement = YES;
    _runHeader.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 16, 14, 16);
    _runHeader.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 260);
}

/// The app being backed up breathes a little while it is.
- (void)setCurrentBreathing:(BOOL)breathing
{
    UIView *view = _currentIcon.superview;
    if (breathing && !WQMTheme.shouldReduceMotion) {
        if ([view.layer animationForKey:@"wqm.breathe"]) return;
        CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        breathe.fromValue = @1;
        breathe.toValue = @1.06;
        breathe.duration = 1.1;
        breathe.autoreverses = YES;
        breathe.repeatCount = HUGE_VALF;
        breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [view.layer addAnimation:breathe forKey:@"wqm.breathe"];
    } else {
        [view.layer removeAnimationForKey:@"wqm.breathe"];
    }
}

- (NSTimeInterval)elapsed
{
    NSTimeInterval total = 0;
    for (WQMBackupJob *job in _queue.jobs) total += job.seconds;
    if (_currentJob >= 0 && _currentStartedAt) total += -_currentStartedAt.timeIntervalSinceNow;
    return total;
}

- (NSString *)clockText:(NSTimeInterval)seconds
{
    NSUInteger whole = (NSUInteger)MAX(0, seconds);
    return [NSString stringWithFormat:@"%lu:%02lu", (unsigned long)(whole / 60), (unsigned long)(whole % 60)];
}

- (NSAttributedString *)line:(NSArray<NSArray *> *)parts
{
    NSMutableAttributedString *line = [NSMutableAttributedString new];
    UIFont *font = _runDetail.font;
    UIFont *bold = [UIFont systemFontOfSize:font.pointSize weight:UIFontWeightSemibold];
    for (NSArray *part in parts) {
        NSString *text = part[0];
        NSInteger kind = [part[1] integerValue];   // 0 plain, 1 bold, 2 alert
        [line appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: kind ? bold : font,
            NSForegroundColorAttributeName: kind == 2 ? UIColor.systemRedColor : kind == 1 ? UIColor.labelColor : UIColor.secondaryLabelColor}]];
    }
    return line;
}

- (void)updateRunHeader
{
    NSArray<WQMBackupJob *> *jobs = _queue.jobs;
    NSUInteger total = jobs.count, succeeded = 0, failed = 0, left = 0;
    unsigned long long bytes = 0;
    NSInteger current = -1;
    for (NSUInteger index = 0; index < total; index++) {
        WQMBackupJob *job = jobs[index];
        if (job.status == WQMBackupJobSucceeded) { succeeded++; bytes += job.bytes; }
        if (job.status == WQMBackupJobFailed || job.status == WQMBackupJobCancelled) failed++;
        if (job.status == WQMBackupJobPending || job.status == WQMBackupJobRunning || job.status == WQMBackupJobInterrupted) left++;
        if (job.status == WQMBackupJobRunning) current = (NSInteger)index;
    }
    if (current != _currentJob) {
        _currentJob = current;
        _currentStartedAt = current >= 0 ? NSDate.date : nil;
    }
    BOOL running = current >= 0;
    _currentIcon.superview.hidden = !running;
    _stack.hidden = running;
    _stats.hidden = !running;
    [self setCurrentBreathing:running];
    if (running) {
        WQMBackupJob *job = jobs[(NSUInteger)current];
        [_currentIcon showApp:job.app];
        _runTitle.text = [NSString stringWithFormat:WQML(@"BATCH_RUN_TITLE", @"正在备份 %@"), job.app.displayName];
        NSString *position = [NSString stringWithFormat:WQML(@"BATCH_RUN_POSITION", @"第 %lu 个，共 %lu 个"),
                              (unsigned long)current + 1, (unsigned long)total];
        _runDetail.attributedText = [self line:@[@[job.message.length ? [NSString stringWithFormat:@"%@ · %@", position, job.message] : position, @0]]];
        [_stats setValues:@[[NSString stringWithFormat:@"%lu", (unsigned long)(succeeded + failed)],
                            [NSString stringWithFormat:@"%lu", (unsigned long)left], [self clockText:self.elapsed]]
                 captions:@[WQML(@"BATCH_STAT_DONE", @"已完成"), WQML(@"BATCH_STAT_LEFT", @"剩下"), WQML(@"BATCH_STAT_TIME", @"已用时")]];
        if (!_clock) {
            __weak typeof(self) weakSelf = self;
            _clock = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *timer) { [weakSelf tick]; }];
        }
    } else {
        [_clock invalidate];
        _clock = nil;
        // Those that need attention first, then the rest in order; the stack shows four.
        NSMutableArray<WQMAppModel *> *apps = [NSMutableArray new];
        for (WQMBackupJob *job in jobs) if (job.status == WQMBackupJobFailed) [apps addObject:job.app];
        for (WQMBackupJob *job in jobs) if (job.status != WQMBackupJobFailed && apps.count < 4) [apps addObject:job.app];
        NSString *spent = WQMBatchDurationText(self.elapsed);
        if (left && !_queue.running) {
            // Stopped part way (the app was closed, or a backup could not go on).
            [_stack showApps:apps total:total symbol:@"pause.fill" tint:UIColor.systemGrayColor];
            _runTitle.text = WQML(@"BATCH_RUN_UNFINISHED", @"还没做完");
            _runDetail.attributedText = [self line:@[@[[NSString stringWithFormat:@"%lu", (unsigned long)(succeeded + failed)], @1],
                @[WQML(@"BATCH_RUN_DONE_PART", @" 个完成 · 还剩 "), @0], @[[NSString stringWithFormat:@"%lu", (unsigned long)left], @1],
                @[WQML(@"BATCH_RUN_LEFT_PART", @" 个"), @0]]];
        } else if (left) {
            // Between two apps, held back in the background.
            [_stack showApps:apps total:total symbol:@"pause.fill" tint:UIColor.systemGrayColor];
            _runTitle.text = _queue.suspended ? WQML(@"BATCH_RUN_PAUSED", @"已暂停") : WQML(@"BATCH_BACKUP", @"批量备份");
            _runDetail.attributedText = [self line:@[@[[NSString stringWithFormat:@"%lu", (unsigned long)(succeeded + failed)], @1],
                @[WQML(@"BATCH_RUN_DONE_PART", @" 个完成 · 还剩 "), @0], @[[NSString stringWithFormat:@"%lu", (unsigned long)left], @1],
                @[_queue.suspended ? WQML(@"BATCH_RUN_LEFT_PAUSED", @" 个 · 回到前台后继续") : WQML(@"BATCH_RUN_LEFT_PART", @" 个"), @0]]];
        } else if (failed) {
            [_stack showApps:apps total:total symbol:@"exclamationmark" tint:UIColor.systemOrangeColor];
            _runTitle.text = [NSString stringWithFormat:WQML(@"BATCH_RUN_SOME_FAILED", @"%lu 个已备份，%lu 个没有备份"),
                              (unsigned long)succeeded, (unsigned long)failed];
            NSMutableArray *parts = [NSMutableArray arrayWithArray:@[@[[NSString stringWithFormat:@"%lu", (unsigned long)succeeded], @1],
                @[WQML(@"BATCH_RUN_OK_PART", @" 个成功 · "), @0],
                @[[NSString stringWithFormat:WQML(@"BATCH_RUN_FAILED_PART", @"%lu 个没有备份"), (unsigned long)failed], @2]]];
            if (bytes) [parts addObject:@[[NSString stringWithFormat:WQML(@"BATCH_RUN_TOTAL_PART", @" · 共 %@"), WQMFormatBytes(bytes)], @0]];
            _runDetail.attributedText = [self line:parts];
        } else {
            [_stack showApps:apps total:total symbol:@"checkmark" tint:UIColor.systemGreenColor];
            _runTitle.text = [NSString stringWithFormat:WQML(@"BATCH_RUN_ALL_DONE", @"%lu 个 App 已备份"), (unsigned long)total];
            NSMutableArray *parts = [NSMutableArray arrayWithArray:@[@[[NSString stringWithFormat:@"%lu", (unsigned long)succeeded], @1],
                @[WQML(@"BATCH_RUN_OK_ONLY", @" 个成功"), @0]]];
            if (bytes) [parts addObjectsFromArray:@[@[WQML(@"BATCH_RUN_TOTAL_LEAD", @" · 共 "), @0], @[WQMFormatBytes(bytes), @1]]];
            if (self.elapsed >= 1) [parts addObject:@[[NSString stringWithFormat:WQML(@"BATCH_RUN_TIME_PART", @" · 用时 %@"), spent], @0]];
            _runDetail.attributedText = [self line:parts];
        }
    }
    UIView *hero = _runTitle.superview;
    hero.accessibilityLabel = _runTitle.text;
    hero.accessibilityValue = _runDetail.attributedText.string;
    [self updateRunDock];
}

/// The time while running, once a second.
- (void)tick
{
    if (_currentJob < 0) return;
    [self updateRunHeader];
}

#pragma mark Run list

/// Groups: while running, what is being done and what is left first; when stopped, what did not
/// get backed up first. Each: a title, whether it alerts, the job indexes.
- (NSArray<NSDictionary *> *)runGroups
{
    NSArray<WQMBackupJob *> *jobs = _queue.jobs;
    NSMutableArray<NSNumber *> *active = [NSMutableArray new], *notDone = [NSMutableArray new], *done = [NSMutableArray new];
    for (NSUInteger index = 0; index < jobs.count; index++) {
        WQMBackupJobStatus status = jobs[index].status;
        if (status == WQMBackupJobSucceeded) [done addObject:@(index)];
        else if (status == WQMBackupJobFailed || status == WQMBackupJobCancelled) [notDone addObject:@(index)];
        else [active addObject:@(index)];
    }
    NSMutableArray<NSDictionary *> *groups = [NSMutableArray new];
    NSDictionary *notDoneGroup = notDone.count ? @{@"title": [NSString stringWithFormat:WQML(@"BATCH_GROUP_NOT_DONE", @"%lu 个没有备份"), (unsigned long)notDone.count],
                                                   @"alert": @YES, @"jobs": notDone} : nil;
    if (_queue.running) {
        if (active.count) [groups addObject:@{@"title": [NSString stringWithFormat:WQML(@"BATCH_GROUP_ACTIVE", @"正在备份和等待 · %lu 个"), (unsigned long)active.count],
                                              @"alert": @NO, @"jobs": active}];
        if (notDoneGroup) [groups addObject:notDoneGroup];
        if (done.count) [groups addObject:@{@"title": [NSString stringWithFormat:WQML(@"BATCH_GROUP_DONE_RUNNING", @"已完成 · %lu 个"), (unsigned long)done.count],
                                            @"alert": @NO, @"jobs": done}];
    } else {
        if (notDoneGroup) [groups addObject:notDoneGroup];
        if (active.count) [groups addObject:@{@"title": [NSString stringWithFormat:WQML(@"BATCH_GROUP_LEFT", @"还没备份 · %lu 个"), (unsigned long)active.count],
                                              @"alert": @NO, @"jobs": active}];
        if (done.count) [groups addObject:@{@"title": [NSString stringWithFormat:WQML(@"BATCH_GROUP_DONE", @"%lu 个已备份"), (unsigned long)done.count],
                                            @"alert": @NO, @"jobs": done}];
    }
    return groups;
}

- (void)configureRunCellAtIndexPath:(NSIndexPath *)path
{
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
    if ([cell isKindOfClass:WQMBatchGroupHeaderCell.class] || [cell isKindOfClass:WQMBatchResultCell.class]) {
        [self configureRunCell:cell indexPath:path];
    }
}

- (void)configureRunCell:(UITableViewCell *)cell indexPath:(NSIndexPath *)path
{
    if ((NSUInteger)path.section >= _groups.count) return;
    NSDictionary *group = _groups[(NSUInteger)path.section];
    NSArray<NSNumber *> *indexes = group[@"jobs"];
    if (path.row == 0) {
        [(WQMBatchGroupHeaderCell *)cell configureWithTitle:group[@"title"] alert:[group[@"alert"] boolValue]];
        return;
    }
    NSUInteger row = (NSUInteger)path.row - 1;
    if (row >= indexes.count || indexes[row].unsignedIntegerValue >= _queue.jobs.count) return;
    WQMBackupJob *job = _queue.jobs[indexes[row].unsignedIntegerValue];
    WQMBatchResultCell *result = (WQMBatchResultCell *)cell;
    __weak typeof(self) weakSelf = self;
    NSString *bundleIdentifier = job.app.bundleIdentifier;
    result.retryHandler = job.status == WQMBackupJobFailed && !_queue.running
        ? ^{ [weakSelf retryApps:[NSSet setWithObject:bundleIdentifier]]; } : nil;
    [result configureWithJob:job first:row == 0 last:row + 1 == indexes.count];
}

#pragma mark Run dock

- (UIButton *)runButton:(NSString *)title kind:(NSInteger)kind action:(SEL)action identifier:(NSString *)identifier
{
    // 0 primary, 1 plain, 2 stop
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.title = title;
    configuration.baseBackgroundColor = kind == 0 ? WQMTheme.accentColor
        : kind == 2 ? [UIColor.systemRedColor colorWithAlphaComponent:0.14] : UIColor.tertiarySystemFillColor;
    configuration.baseForegroundColor = kind == 0
        ? [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
            return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1] : UIColor.whiteColor;
        }]
        : kind == 2 ? UIColor.systemRedColor : UIColor.labelColor;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(0, 18, 0, 18);
    configuration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 26);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    return button;
}

- (void)buildRunDock
{
    _runDock = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular]];
    _runDock.layer.cornerRadius = 33;
    _runDock.layer.cornerCurve = kCACornerCurveContinuous;
    _runDock.clipsToBounds = YES;
    _runDock.layer.zPosition = 1000;
    _runDock.translatesAutoresizingMaskIntoConstraints = NO;
    _runDock.hidden = YES;
    _runButtons = [UIStackView new];
    _runButtons.spacing = 8;
    _runButtons.alignment = UIStackViewAlignmentFill;
    _runButtons.translatesAutoresizingMaskIntoConstraints = NO;
    [_runDock.contentView addSubview:_runButtons];
    UITableView *table = self.tableView;
    [table addSubview:_runDock];
    UILayoutGuide *frame = table.frameLayoutGuide;
    _runDockBottom = [_runDock.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-10];
    NSLayoutConstraint *fill = [_runDock.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [_runButtons.topAnchor constraintEqualToAnchor:_runDock.contentView.topAnchor constant:8],
        [_runButtons.bottomAnchor constraintEqualToAnchor:_runDock.contentView.bottomAnchor constant:-8],
        [_runButtons.leadingAnchor constraintEqualToAnchor:_runDock.contentView.leadingAnchor constant:8],
        [_runButtons.trailingAnchor constraintEqualToAnchor:_runDock.contentView.trailingAnchor constant:-8],
        [_runDock.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_runDock.widthAnchor constraintLessThanOrEqualToConstant:560],
        fill, _runDockBottom,
    ]];
}

/// Running: stop what is left. Stopped part way: go on. Failures: retry them. All done: see them.
- (void)updateRunDock
{
    NSUInteger failed = 0, left = 0;
    for (WQMBackupJob *job in _queue.jobs) {
        if (job.status == WQMBackupJobFailed) failed++;
        if (job.status == WQMBackupJobPending || job.status == WQMBackupJobInterrupted) left++;
    }
    NSString *key = _queue.running ? @"running" : left ? @"left" : failed ? [NSString stringWithFormat:@"failed%lu", (unsigned long)failed] : @"done";
    if ([key isEqualToString:_runDockKey]) return;
    _runDockKey = key;
    for (UIView *view in _runButtons.arrangedSubviews.copy) [view removeFromSuperview];
    UIButton *finish = [self runButton:WQML(@"BATCH_FINISH", @"完成") kind:1 action:@selector(finishRun) identifier:@"backup.queue.finish"];
    if (_queue.running) {
        [_runButtons addArrangedSubview:[self runButton:WQML(@"BATCH_STOP_LEFT", @"停止剩下的") kind:2 action:@selector(confirmStop)
                                             identifier:@"backup.queue.stop"]];
        return;
    }
    UIButton *primary = left ? [self runButton:WQML(@"BATCH_SHEET_ACTION_RESUME", @"继续备份") kind:0 action:@selector(resumeTapped) identifier:@"backup.queue.resume"]
        : failed ? [self runButton:[NSString stringWithFormat:WQML(@"BATCH_RETRY_FAILED", @"重试失败的 %lu 个"), (unsigned long)failed] kind:0
                            action:@selector(retryTapped) identifier:@"backup.queue.retry"]
        : [self runButton:WQML(@"BATCH_SEE_BACKUPS", @"查看备份") kind:0 action:@selector(seeBackups) identifier:@"backup.queue.see"];
    [_runButtons addArrangedSubview:primary];
    [_runButtons addArrangedSubview:finish];
    [finish.widthAnchor constraintEqualToAnchor:primary.widthAnchor multiplier:0.55].active = YES;
}

- (void)setRunDockShown:(BOOL)shown
{
    if (_runDock.hidden != shown) return;
    _runDock.hidden = !shown;
    if (shown && !WQMTheme.shouldReduceMotion && self.view.window) {
        _runDock.transform = CGAffineTransformMakeTranslation(0, 40);
        _runDock.alpha = 0;
        [UIView animateWithDuration:0.5 delay:0.1 usingSpringWithDamping:0.8 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction animations:^{
            self->_runDock.transform = CGAffineTransformIdentity;
            self->_runDock.alpha = 1;
        } completion:nil];
    }
    [self updateInsets];
}

- (void)confirmStop
{
    NSUInteger left = 0;
    for (WQMBackupJob *job in _queue.jobs) if (job.status == WQMBackupJobPending) left++;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:WQML(@"BATCH_STOP_TITLE", @"停止剩下的 %lu 个？"), (unsigned long)left]
                         message:WQML(@"BATCH_STOP_MESSAGE", @"正在备份的这个会做完，剩下的不再备份。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BATCH_STOP_CONFIRM", @"停止") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        typeof(self) self = weakSelf;
        if (self) [self->_queue stopRemaining];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// The backups just made, in the Backups tab; this page goes back to choosing.
- (void)seeBackups
{
    UITabBarController *tabs = self.tabBarController;
    [self finishRun];
    for (UIViewController *controller in tabs.viewControllers) {
        UIViewController *root = [controller isKindOfClass:UINavigationController.class]
            ? ((UINavigationController *)controller).viewControllers.firstObject : controller;
        if (![NSStringFromClass(root.class) isEqualToString:@"WQMBackupsViewController"]) continue;
        if ([controller isKindOfClass:UINavigationController.class]) [(UINavigationController *)controller popToRootViewControllerAnimated:NO];
        tabs.selectedViewController = controller;
        return;
    }
}

- (void)retryApps:(NSSet<NSString *> *)bundleIdentifiers
{
    _retrySubset = bundleIdentifiers;
    [self confirmScope:0 retry:YES];
}

#pragma mark Dock

- (void)buildDock
{
    _dock = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular]];
    _dock.layer.cornerRadius = 28;
    _dock.layer.cornerCurve = kCACornerCurveContinuous;
    _dock.clipsToBounds = YES;
    _dock.layer.zPosition = 1000;
    _dock.translatesAutoresizingMaskIntoConstraints = NO;

    _scopeControl = [[WQMSlidingSegmentView alloc] initWithTitles:@[
        WQML(@"BATCH_SCOPE_QUICK", @"快速"), WQML(@"BATCH_SCOPE_FULL", @"完整")]];
    _scopeControl.accessibilityIdentifier = @"backup.queue.scope";

    UIButtonConfiguration *start = [UIButtonConfiguration filledButtonConfiguration];
    start.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    start.baseBackgroundColor = WQMTheme.accentColor;
    start.baseForegroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
    start.title = WQML(@"BATCH_START", @"开始");
    start.image = [UIImage systemImageNamed:@"play.fill"];
    start.imagePadding = 6;
    start.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleSmall];
    start.contentInsets = NSDirectionalEdgeInsetsMake(0, 20, 0, 22);
    start.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 26);
        return attributes;
    };
    _startButton = [UIButton buttonWithConfiguration:start primaryAction:nil];
    _startButton.accessibilityIdentifier = @"backup.queue.start";
    [_startButton addTarget:self action:@selector(startTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_startButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_startButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_startButton.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_scopeControl, _startButton]];
    row.spacing = 8;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_dock.contentView addSubview:row];

    UITableView *table = self.tableView;
    [table addSubview:_dock];
    UILayoutGuide *frame = table.frameLayoutGuide;
    _dockBottom = [_dock.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-10];
    NSLayoutConstraint *fill = [_dock.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:_dock.contentView.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:_dock.contentView.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:_dock.contentView.leadingAnchor constant:8],
        [row.trailingAnchor constraintEqualToAnchor:_dock.contentView.trailingAnchor constant:-8],
        [_dock.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_dock.widthAnchor constraintLessThanOrEqualToConstant:560],
        fill, _dockBottom,
    ]];
}

- (void)updateStartButton
{
    BOOL enabled = _selected.count > 0 && !_queue.running;
    _startButton.enabled = enabled;
    _startButton.alpha = enabled ? 1 : 0.35;
}

- (void)setDockShown:(BOOL)shown animated:(BOOL)animated
{
    if (!_dock) return;
    BOOL motion = animated && !WQMTheme.shouldReduceMotion && self.view.window;
    if (shown) {
        if (!_dock.hidden && CGAffineTransformIsIdentity(_dock.transform)) return;
        _dock.hidden = NO;
        if (motion) {
            _dock.transform = CGAffineTransformMakeTranslation(0, 40);
            _dock.alpha = 0;
            [UIView animateWithDuration:0.5 delay:0.1 usingSpringWithDamping:0.8 initialSpringVelocity:0
                                options:UIViewAnimationOptionAllowUserInteraction animations:^{
                self->_dock.transform = CGAffineTransformIdentity;
                self->_dock.alpha = 1;
            } completion:nil];
        } else {
            _dock.transform = CGAffineTransformIdentity;
            _dock.alpha = 1;
        }
    } else {
        if (_dock.hidden) return;
        if (motion) {
            [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
                self->_dock.transform = CGAffineTransformMakeTranslation(0, 40);
                self->_dock.alpha = 0;
            } completion:^(__unused BOOL finished) {
                if (self->_showingRun || self->_launching) self->_dock.hidden = YES;
            }];
        } else {
            _dock.hidden = YES;
        }
    }
    [self updateInsets];
}

#pragma mark State

- (void)updateQueue
{
    if (_queue.running) {
        NSUInteger finished = 0;
        NSString *current = @"";
        for (WQMBackupJob *job in _queue.jobs) {
            if (WQMBatchJobFinished(job)) finished++;
            if (job.status == WQMBackupJobRunning) current = [NSString stringWithFormat:@"%@ · %@", job.app.displayName, job.message];
        }
        [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:@"%lu/%lu · %@", (unsigned long)finished, (unsigned long)_queue.jobs.count, current]];
    }
    if (!self.isViewLoaded) return;

    // A round running when the page opens (or started elsewhere) shows its progress.
    if (_queue.running && !_showingRun && !_launching) _showingRun = YES;
    BOOL justFinished = _wasRunning && !_queue.running && _showingRun;
    _wasRunning = _queue.running;

    [self updateNavigationItem];
    [self updateStartButton];
    if (_launching) return;
    [self applyMode];
    if (justFinished) {
        if (!WQMTheme.shouldReduceMotion) WQMMotionPopIn(_stack, 0.5, 0);
        BOOL failed = NO;
        for (WQMBackupJob *job in _queue.jobs) failed = failed || job.status == WQMBackupJobFailed;
        [[UINotificationFeedbackGenerator new] notificationOccurred:failed ? UINotificationFeedbackTypeWarning : UINotificationFeedbackTypeSuccess];
    }
}

- (void)applyMode
{
    UIView *header = _showingRun ? _runHeader : _selectHeader;
    // The run's cards sit on the grouped background; the grid on the plain one.
    self.tableView.backgroundColor = _showingRun ? UIColor.systemGroupedBackgroundColor : UIColor.systemBackgroundColor;
    if (_showingRun) [self updateRunHeader]; else [self updateSelectHeader];
    if (self.tableView.tableHeaderView != header) {
        header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, header.frame.size.height);
        self.tableView.tableHeaderView = header;
    }
    [self refitHeader];
    [self setDockShown:!_showingRun animated:YES];
    [self setRunDockShown:_showingRun];
    if (_showingRun) {
        NSArray<NSDictionary *> *groups = [self runGroups];
        NSMutableString *key = [NSMutableString new];
        for (NSDictionary *group in groups) [key appendFormat:@"%@:%@|", group[@"title"], [group[@"jobs"] componentsJoinedByString:@","]];
        _groups = groups;
        // Rows change in place while the groups stay the same; a job moving between groups reloads.
        if (_renderedRun && [key isEqualToString:_groupsKey]) {
            for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) [self configureRunCellAtIndexPath:path];
            return;
        }
        _groupsKey = key;
    } else {
        _groups = nil;
        _groupsKey = nil;
    }
    _renderedRun = _showingRun;
    [self.tableView reloadData];
}

- (void)updateNavigationItem
{
    NSString *title = nil;
    BOOL danger = NO, enabled = YES;
    if (_showingRun) {
        // The run's own buttons are at the bottom (stopping included).
    } else {
        NSUInteger available = 0, chosen = 0;
        for (WQMAppModel *app in _apps) {
            if (!WQMBatchAppAvailable(app)) continue;
            available++;
            if ([_selected containsObject:app.bundleIdentifier]) chosen++;
        }
        BOOL all = available > 0 && chosen == available;
        title = all ? WQML(@"BATCH_DESELECT", @"取消全选") : WQML(@"BATCH_SELECT_ALL_SHORT", @"全选");
        enabled = available > 0;
    }
    NSString *key = title ? [NSString stringWithFormat:@"%@|%d|%d", title, danger, enabled] : nil;
    if ((key == nil && _barTitle == nil) || [key isEqualToString:_barTitle]) return;
    _barTitle = key;
    if (!title) {
        self.navigationItem.rightBarButtonItem = nil;
        return;
    }
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:title style:UIBarButtonItemStylePlain
                                                            target:self action:@selector(barButtonTapped)];
    item.tintColor = danger ? UIColor.systemRedColor : UIColor.labelColor;
    item.enabled = enabled;
    item.accessibilityIdentifier = danger ? @"backup.queue.stop" : @"backup.queue.select-all";
    self.navigationItem.rightBarButtonItem = item;
}

- (void)barButtonTapped
{
    if (_queue.running) { [_queue stopRemaining]; return; }
    if (_showingRun) return;
    NSMutableArray<NSString *> *available = [NSMutableArray new];
    for (WQMAppModel *app in _gridApps) if (WQMBatchAppAvailable(app)) [available addObject:app.bundleIdentifier];
    BOOL all = available.count > 0 && [[NSSet setWithArray:available] isSubsetOfSet:_selected];
    if (all) {
        [_selected removeAllObjects];
    } else {
        [_selected addObjectsFromArray:available];
    }
    // Visible tiles follow one after another; the rest pick it up when they scroll in.
    NSUInteger step = 0;
    BOOL motion = !WQMTheme.shouldReduceMotion;
    for (NSIndexPath *path in [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
        WQMBatchGridCell *cell = (WQMBatchGridCell *)[self.tableView cellForRowAtIndexPath:path];
        if (![cell isKindOfClass:WQMBatchGridCell.class]) continue;
        for (WQMBatchTile *tile in cell.tiles) {
            if (!tile.appKey || !tile.available) continue;
            BOOL checked = [_selected containsObject:tile.appKey];
            if (tile.checked == checked) continue;
            if (motion && checked) {
                NSTimeInterval delay = 0.045 * step++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [tile setChecked:checked animated:YES];
                });
            } else {
                [tile setChecked:checked animated:motion];
            }
        }
    }
    [[UISelectionFeedbackGenerator new] selectionChanged];
    [self updateSelectHeader];
    [self updateNavigationItem];
    [self updateStartButton];
}

- (void)toggleTile:(WQMBatchTile *)tile
{
    if (_queue.running || _showingRun || !tile.appKey || !tile.available) return;
    BOOL checked = ![_selected containsObject:tile.appKey];
    if (checked) [_selected addObject:tile.appKey]; else [_selected removeObject:tile.appKey];
    [tile setChecked:checked animated:YES];
    [[UISelectionFeedbackGenerator new] selectionChanged];
    [self updateSelectHeader];
    [self updateNavigationItem];
    [self updateStartButton];
}

- (void)startTapped
{
    if (!_selected.count || _queue.running) return;
    NSInteger scope = _scopeControl.selectedIndex == 1 ? WQMBackupScopeFull : WQMBackupScopeQuick;
    [self confirmScope:scope retry:NO];
}

- (void)resumeTapped { [self confirmScope:-1 retry:NO]; }
- (void)retryTapped { _retrySubset = nil; [self confirmScope:0 retry:YES]; }

- (void)confirmScope:(NSInteger)scope retry:(BOOL)retry
{
    NSMutableArray *apps = [NSMutableArray new], *names = [NSMutableArray new];
    unsigned long long bytes = 0;
    for (WQMAppModel *app in _apps) if ([_selected containsObject:app.bundleIdentifier]) { [apps addObject:app]; [names addObject:app.displayName]; bytes += app.dataSize; }
    BOOL resume = scope == -1;
    NSSet<NSString *> *only = retry ? _retrySubset : nil;
    _retrySubset = nil;
    if (retry || resume) {
        [names removeAllObjects];
        bytes = 0;
        for (WQMBackupJob *job in _queue.jobs) {
            BOOL wanted = retry ? job.status == WQMBackupJobFailed && (!only || [only containsObject:job.app.bundleIdentifier])
                                : (job.status == WQMBackupJobPending || job.status == WQMBackupJobInterrupted);
            if (!wanted) continue;
            [names addObject:job.app.displayName];
            bytes += job.app.dataSize;
        }
    }
    NSInteger effectiveScope = (resume || retry) ? _queue.scope : scope;
    NSString *scopeTitle = [WQMBackupScopeDescriptor descriptorForScope:(WQMBackupScope)effectiveScope].title ?: @"";
    NSString *title = resume ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE_RESUME", @"继续备份 %lu 个 App"), (unsigned long)names.count]
                    : retry ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE_RETRY", @"重新备份 %lu 个 App"), (unsigned long)names.count]
                            : [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE", @"批量备份 %lu 个 App"), (unsigned long)names.count];
    NSString *subtitle = bytes ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_SUBTITLE", @"%@ · 约 %@"), scopeTitle, WQMFormatBytes(bytes)] : scopeTitle;
    NSString *action = resume ? WQML(@"BATCH_SHEET_ACTION_RESUME", @"继续备份") : retry ? WQML(@"BATCH_SHEET_ACTION_RETRY", @"重新备份")
                              : WQML(@"BATCH_SHEET_ACTION", @"开始批量备份");
    WQMBatchBackupSheet *sheet = [[WQMBatchBackupSheet alloc] initWithTitle:title subtitle:subtitle names:names bytes:bytes actionTitle:action];
    __weak typeof(self) weakSelf = self;
    sheet.startHandler = ^{
        typeof(self) self = weakSelf;
        if (!self) return;
        if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BATCH_BACKUP", @"批量备份") status:WQML(@"PREPARING", @"准备中…") cancelHandler:^{ [self->_queue stopRemaining]; }]) {
            return;
        }
        self->_previousIdleTimerDisabled = UIApplication.sharedApplication.idleTimerDisabled;
        UIApplication.sharedApplication.idleTimerDisabled = YES;
        self->_ownsOperation = YES;
        [self->_queue resolveApps:self->_apps];
        // The grid stays put until its tiles have flown off.
        self->_launching = YES;
        BOOL started = resume ? [self->_queue resumeRemaining] : retry ? [self->_queue retryFailuresOf:only] : [self->_queue startApps:apps scope:scope];
        if (!started) {
            self->_ownsOperation = NO; UIApplication.sharedApplication.idleTimerDisabled = self->_previousIdleTimerDisabled; [WQMLongOperationBanner.shared hide];
        }
        if (self->_queue.persistenceError) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BATCH_SAVE_FAILED", @"任务记录保存失败") message:self->_queue.persistenceError];
        if (started) {
            [self launchRunFlyingTiles:!resume && !retry];
        } else {
            self->_launching = NO;
            [self updateQueue];
        }
    };
    [self presentViewController:sheet animated:YES completion:nil];
}

/// The chosen tiles drop away one after another, the bar sinks, and the run card rises in their place.
- (void)launchRunFlyingTiles:(BOOL)flying
{
    NSMutableArray<WQMBatchTile *> *tiles = [NSMutableArray new];
    if (flying && !WQMTheme.shouldReduceMotion) {
        for (NSIndexPath *path in [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
            WQMBatchGridCell *cell = (WQMBatchGridCell *)[self.tableView cellForRowAtIndexPath:path];
            if (![cell isKindOfClass:WQMBatchGridCell.class]) continue;
            for (WQMBatchTile *tile in cell.tiles) if (tile.checked && tile.appKey) [tiles addObject:tile];
        }
    }
    if (!tiles.count) {
        [self revealRun];
        return;
    }
    [self setDockShown:NO animated:YES];
    [tiles enumerateObjectsUsingBlock:^(WQMBatchTile *tile, NSUInteger index, __unused BOOL *stop) {
        [UIView animateWithDuration:0.55 delay:0.06 * index options:UIViewAnimationOptionCurveEaseIn animations:^{
            tile.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, 260), 0.4, 0.4);
            tile.alpha = 0;
        } completion:nil];
    }];
    NSTimeInterval total = 0.55 + 0.06 * (tiles.count - 1);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(total * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf revealRun];
    });
}

- (void)revealRun
{
    _launching = NO;
    _showingRun = YES;
    _currentJob = -1;
    [self updateQueue];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
    [self.tableView layoutIfNeeded];
    if (WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_runHeader, 0.56, 0);
    NSUInteger step = 0;
    for (NSIndexPath *path in [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
        WQMMotionRiseIn([self.tableView cellForRowAtIndexPath:path], 0.45, 0.18 + MIN(step++, 6) * 0.04);
    }
}

/// Back to choosing. The queue keeps its saved record of the round.
- (void)finishRun
{
    if (_queue.running) return;
    _showingRun = NO;
    _currentJob = -1;
    [_clock invalidate];
    _clock = nil;
    [_selected removeAllObjects];
    [self updateQueue];
    [self.tableView layoutIfNeeded];
    if (WQMTheme.shouldReduceMotion) return;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        NSUInteger index = [self.tableView indexPathForCell:cell].row;
        WQMMotionRiseIn(cell, 0.45, MIN(index, 5) * 0.05);
    }
}

#if DEBUG
- (void)showRunForUIChecks:(NSString *)page
{
    NSUInteger count = [page hasSuffix:@"-16"] ? 16 : 4;
    NSString *state = [page componentsSeparatedByString:@"-"].firstObject;
    NSArray<NSNumber *> *sizes = @[@812, @364, @1200, @96, @540, @2100, @73, @410, @1600, @230, @688, @55, @920, @310, @1100, @148];
    NSMutableArray<WQMBackupJob *> *jobs = [NSMutableArray new];
    NSUInteger current = count > 4 ? 6 : 1;
    for (NSUInteger index = 0; index < count; index++) {
        WQMBackupJob *job = [WQMBackupJob new];
        NSString *name = index ? [NSString stringWithFormat:@"示例 App %lu", (unsigned long)index + 1] : @"示例 App";
        job.app = [[WQMAppModel alloc] initWithBundleIdentifier:[NSString stringWithFormat:@"com.example.app%lu", (unsigned long)index]
                                                    displayName:name containerPath:@"" dataSize:0];
        job.message = @"";
        WQMBackupJobStatus status = WQMBackupJobSucceeded;
        if ([state isEqualToString:@"run"]) status = index < current ? WQMBackupJobSucceeded : index == current ? WQMBackupJobRunning : WQMBackupJobPending;
        if ([state isEqualToString:@"pause"]) status = index < count / 2 ? WQMBackupJobSucceeded : WQMBackupJobInterrupted;
        if ([state isEqualToString:@"fail"] && index == 2) status = WQMBackupJobFailed;
        job.status = status;
        if (status == WQMBackupJobSucceeded) {
            job.bytes = sizes[index].unsignedLongLongValue * 1000ULL * 1000ULL;
            job.seconds = 3 + (double)(index * 7 % 40);
        }
        if (status == WQMBackupJobRunning) job.message = @"正在备份… 62%";
        if (status == WQMBackupJobFailed) job.message = @"示例 App 3 还在运行。从多任务里划掉它，再点「重试」。";
        [jobs addObject:job];
    }
    [_queue setJobsForUIChecks:jobs running:[state isEqualToString:@"run"] suspended:NO];
    _showingRun = YES;
    _wasRunning = _queue.running;
    _currentJob = -1;
    [self updateQueue];
}
#endif

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return _showingRun ? (NSInteger)_groups.count : 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (_showingRun) {
        if ((NSUInteger)section >= _groups.count) return 0;
        return 1 + (NSInteger)[_groups[(NSUInteger)section][@"jobs"] count];
    }
    return (NSInteger)((_gridApps.count + 2) / 3);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (_showingRun) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:indexPath.row == 0 ? @"group" : @"result" forIndexPath:indexPath];
        [self configureRunCell:cell indexPath:indexPath];
        return cell;
    }
    WQMBatchGridCell *cell = [tableView dequeueReusableCellWithIdentifier:@"grid" forIndexPath:indexPath];
    BOOL locked = _queue.running;
    for (NSUInteger slot = 0; slot < 3; slot++) {
        NSUInteger index = (NSUInteger)indexPath.row * 3 + slot;
        WQMAppModel *app = index < _gridApps.count ? _gridApps[index] : nil;
        BOOL available = app && WQMBatchAppAvailable(app) && !locked;
        [cell.tiles[slot] configureWithApp:app checked:app && [_selected containsObject:app.bundleIdentifier] available:available];
    }
    __weak typeof(self) weakSelf = self;
    cell.tileTapped = ^(WQMBatchTile *tile) { [weakSelf toggleTile:tile]; };
    return cell;
}

@end
