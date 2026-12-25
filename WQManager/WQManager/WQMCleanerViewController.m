#import "WQMDataRefresh.h"
#import "WQMOperationStore.h"
#import "WQMAppModel.h"
#import "WQMCleanerViewController.h"
#import "WQMCacheService.h"
#import "WQMAppIconService.h"
#import "WQMBackupListCells.h"
#import "WQMCleanConfirmViewController.h"
#import "WQMLanguageManager.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMCleanerBar.h"
#import "WQMCleanerRowCell.h"
#import "WQMCleanerOverviewView.h"
#import "WQMCleanerStyle.h"
#import "WQMFileOperationMenu.h"

#pragma mark - Summary beside the title

/// A glass capsule beside the title once the overview scrolls away: a small
/// ring and "已选 / 可清理".
@interface WQMCleanerTitleSummary : UIView
@property (nonatomic, strong, readonly) WQMCleanRingView *ring;
- (void)setPicked:(NSString *)picked total:(NSString *)total;
@end

@implementation WQMCleanerTitleSummary {
    UILabel *_label;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect new]];
        glass.layer.cornerRadius = 18;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = YES;
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:glass];
        _ring = [[WQMCleanRingView alloc] initWithDiameter:20 lineWidth:4 showsCenter:NO];
        _label = [UILabel new];
        _label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, _label]];
        row.spacing = 7;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [glass.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [glass.topAnchor constraintEqualToAnchor:self.topAnchor],
            [glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [glass.heightAnchor constraintEqualToConstant:36],
            [row.centerYAnchor constraintEqualToAnchor:glass.contentView.centerYAnchor],
            [row.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:9],
            [row.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @"cleaner.title.summary";
    }
    return self;
}

- (void)setPicked:(NSString *)picked total:(NSString *)total
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:picked attributes:@{
        NSForegroundColorAttributeName: UIColor.labelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" / " stringByAppendingString:total] attributes:@{
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium]}]];
    _label.attributedText = text;
    self.accessibilityLabel = [NSString stringWithFormat:WQML(@"CLEAN_RING_A11Y", @"已选 %@，可清理 %@"), picked, total];
}

@end

#pragma mark - Table

/// The list keeps adding cells as it scrolls; this keeps the floating clean
/// bar above them, for touches as well as for drawing.
@interface WQMCleanerTableView : UITableView
/// Bottom to top: the fade, then the bar.
@property (nonatomic, copy) NSArray<UIView *> *floatingViews;
@end

@implementation WQMCleanerTableView

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (!self.floatingViews.count || self.subviews.lastObject == self.floatingViews.lastObject) return;
    for (UIView *view in self.floatingViews) [self bringSubviewToFront:view];
}

@end

/// How far above the clean bar the list starts to fade.
static const CGFloat kWQMCleanFadeLead = 32;

/// Fades the list out towards the bottom so the clean bar sits on a calm background.
@interface WQMCleanerBottomFade : UIView
@end

@implementation WQMCleanerBottomFade

+ (Class)layerClass
{
    return CAGradientLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanerBottomFade *view, __unused UITraitCollection *previous) {
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    // Clear at the top, solid from the bar's top edge down.
    CGFloat height = MAX(self.bounds.size.height, 1);
    ((CAGradientLayer *)self.layer).locations = @[@0, @(MIN(0.9, kWQMCleanFadeLead / height)), @1];
}

- (void)applyColors
{
    UIColor *base = [UIColor.systemBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
    ((CAGradientLayer *)self.layer).colors = @[(id)[base colorWithAlphaComponent:0].CGColor,
                                               (id)base.CGColor, (id)base.CGColor];
}

@end

#pragma mark - Controller

typedef NS_ENUM(NSInteger, WQMCleanStage) {
    WQMCleanStageIdle,
    /// Apps are being cleaned one after another.
    WQMCleanStageRunning,
    /// All cleaned: the result stays on the card for a moment.
    WQMCleanStageDone,
};

@implementation WQMCleanerViewController {
    NSArray<WQMCleanItem *> *_items;
    NSArray<WQMCleanItem *> *_eligible;
    NSArray<WQMCleanItem *> *_limited;
    NSString *_status;
    WQScanCancellation *_scanCancellation;
    WQScanCancellation *_cleanCancellation;
    WQMCleanerOverviewView *_overview;
    WQMCleanerTitleSummary *_titleSummary;
    WQMCleanerBar *_cleanBar;
    NSLayoutConstraint *_cleanBarBottom;
    WQMConfirmationGate *_cleanGate;
    BOOL _scanning;
    BOOL _cleaning;
    NSUInteger _scanGeneration;
    NSMutableSet<NSString *> *_expandedKeys;
    CGFloat _dockProgress;
    /// The first results, and the results after a clean, make an entrance.
    BOOL _entrancePending;
    BOOL _hasResults;

    // A clean in progress, as the page shows it. The service reports each app
    // as it starts and ends; the page plays those reports in order, never
    // faster than the eye can follow, so it may run a little behind the disk.
    WQMCleanStage _stage;
    NSUInteger _stageGeneration;
    NSArray<WQMCleanItem *> *_cleanQueue;
    /// The app the page is on, and how many the service has started.
    NSUInteger _cleanIndex;
    NSUInteger _cleanStarted;
    /// Index → @[succeeded, freed] for every app the service has finished.
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *_cleanFinished;
    /// @[freed, cleaned, failed, cancelled] once the service is done with the whole queue.
    NSArray<NSNumber *> *_cleanResult;
    BOOL _cleanShowingWork;
    BOOL _cleanStepBusy;
    CFTimeInterval _cleanWorkSince;
    unsigned long long _cleanFreedShown;
    /// 1 for a handful of apps; smaller when there are many, so the whole clean stays a few seconds of show.
    CGFloat _cleanPace;
    /// The disk work is over: what is left to show plays out faster, or all at once.
    BOOL _cleanSettled;
    BOOL _cleanFlushPending;
    WQMCleanItem *_workingItem;
    NSHashTable<WQMCleanItem *> *_doneItems;

    /// Opened for one app: only it is selected, and the list starts at it.
    NSString *_focusedBundleIdentifier;
    NSString *_focusedDisplayName;
    /// Another screen changed app data; rescan once the page is visible and idle.
    BOOL _needsOperationRefresh;
    NSUInteger _operationRefreshToken;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _focusedBundleIdentifier = [app.bundleIdentifier copy];
        _focusedDisplayName = [app.displayName copy];
    }
    return self;
}

- (void)loadView
{
    WQMCleanerTableView *table = [[WQMCleanerTableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.dataSource = self;
    table.delegate = self;
    self.tableView = table;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    // Opened for one app, the title says so: this page is about that app's cache.
    self.title = _focusedDisplayName.length
        ? [NSString stringWithFormat:WQML(@"CLEAN_FOCUS_TITLE", @"清理 · %@"), _focusedDisplayName]
        : WQML(@"TAB_CLEAN", @"清理");
    _items = @[];
    _eligible = @[];
    _limited = @[];
    _expandedKeys = [NSMutableSet new];
    _dockProgress = -1;
    _entrancePending = YES;
    _doneItems = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory];
    [self installNavigationBar];
    UITableView *table = self.tableView;
    table.accessibilityIdentifier = @"cleaner.table";
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 76;
    table.sectionHeaderTopPadding = 0;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self installOverview];
    [self installCleanBar];
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(scan) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(contentSizeDidChange)
                                               name:UIContentSizeCategoryDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification object:nil];
    [self scan];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [WQMAppIconService cancelPendingRequests];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (!_scanning && !_items.count) [self scan];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    [self refreshAfterOperationIfNeeded];
    // Results that came in while the page was out of sight make their entrance now.
    if (_entrancePending && _hasResults && !_scanning) [self playEntrance];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    // Leaving the tab is not a reason to drop work. A clean runs to the end; the
    // banner's Stop is the way to end it early, wherever the user is. A scan goes
    // on in the background, so coming back shows the whole list rather than part
    // of it. Only a page closed for good (the one-app cleaner popped off a stack)
    // stops scanning, since nobody would see the result; a clean it started still
    // finishes, and the banner and the history report it.
    if (self.isMovingFromParentViewController || self.isBeingDismissed) [_scanCancellation cancel];
}

/// The card and its figures, then the rows one after another, then the bar from below.
- (void)playEntrance
{
    _entrancePending = NO;
    if (WQMTheme.shouldReduceMotion || !self.view.window || _stage != WQMCleanStageIdle) return;
    UITableView *table = self.tableView;
    [table layoutIfNeeded];
    [_overview playEntrance];
    NSArray<UITableViewCell *> *cells = [table.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    NSUInteger order = 0;
    for (UITableViewCell *cell in cells) {
        NSTimeInterval delay = 0.18 + MIN(order, 8) * 0.04;
        if ([cell isKindOfClass:WQMCleanerRowCell.class]) [(WQMCleanerRowCell *)cell playEntranceWithDelay:delay];
        else WQMMotionRiseIn(cell.contentView, 0.52, delay);
        order++;
    }
    UIView *bar = _cleanBar;
    if (bar.isHidden) return;
    [UIView performWithoutAnimation:^{
        bar.alpha = 0;
        bar.transform = CGAffineTransformMakeTranslation(0, 26);
    }];
    WQMMotionAnimate(0.56, 0.32, ^{
        bar.alpha = 1;
        bar.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMScaledFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    // The summary docks beside the title as the overview scrolls away.
    _titleSummary = [WQMCleanerTitleSummary new];
    _titleSummary.alpha = 0;
    _titleSummary.accessibilityElementsHidden = YES;
    UIBarButtonItem *summaryItem = [[UIBarButtonItem alloc] initWithCustomView:_titleSummary];
    summaryItem.hidesSharedBackground = YES;
    item.leftBarButtonItems = @[titleItem, summaryItem];

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

}

- (void)installOverview
{
    _overview = [[WQMCleanerOverviewView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 400)];
    [_overview.allButton addTarget:self action:@selector(toggleAll) forControlEvents:UIControlEventTouchUpInside];
    [_overview.largeButton addTarget:self action:@selector(selectLarge) forControlEvents:UIControlEventTouchUpInside];
    _overview.animatesChanges = _hasResults;
    self.tableView.tableHeaderView = _overview;
    _dockProgress = -1;
}

/// The clean bar floats above the tab bar, wherever the list is scrolled.
- (void)installCleanBar
{
    _cleanBar = [WQMCleanerBar new];
    _cleanBar.translatesAutoresizingMaskIntoConstraints = NO;
    WQMCleanSweepButton *button = _cleanBar.button;
    button.title = WQML(@"CLEAN_BAR_ACTION", @"清理");
    button.accessibilityIdentifier = @"cleaner.clean";
    [button addTarget:self action:@selector(confirmClean) forControlEvents:UIControlEventTouchUpInside];
    UITableView *table = self.tableView;
    WQMCleanerBottomFade *fade = [WQMCleanerBottomFade new];
    fade.translatesAutoresizingMaskIntoConstraints = NO;
    [table addSubview:fade];
    [table addSubview:_cleanBar];
    ((WQMCleanerTableView *)table).floatingViews = @[fade, _cleanBar];
    UILayoutGuide *frame = table.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [fade.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [fade.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],
        [fade.topAnchor constraintEqualToAnchor:_cleanBar.topAnchor constant:-kWQMCleanFadeLead],
    ]];
    NSLayoutConstraint *fill = [_cleanBar.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
    fill.priority = 999;
    _cleanBarBottom = [_cleanBar.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-100];
    [NSLayoutConstraint activateConstraints:@[
        [_cleanBar.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_cleanBar.widthAnchor constraintLessThanOrEqualToConstant:560],
        fill,
        _cleanBarBottom,
    ]];
}

- (void)viewSafeAreaInsetsDidChange
{
    [super viewSafeAreaInsetsDidChange];
    [self updateCleanBarPosition];
}

- (void)updateCleanBarPosition
{
    UITableView *table = self.tableView;
    _cleanBarBottom.constant = -(table.safeAreaInsets.bottom + 12);
    CGFloat barHeight = MAX(56, [_cleanBar systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height);
    UIEdgeInsets insets = table.contentInset;
    insets.bottom = barHeight + 28;
    if (fabs(table.contentInset.bottom - insets.bottom) > 0.5) table.contentInset = insets;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGSize fitting = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - fitting.height) > 0.5 || fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, fitting.height);
        self.tableView.tableHeaderView = header;
    }
    [self updateCleanBarPosition];
    [self updateTitleDocking];
}

- (void)contentSizeDidChange
{
    [self installOverview];
    [self updateSummary];
    [self.tableView reloadData];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [self updateTitleDocking];
}

/// The summary beside the title follows the scroll: it fades in and settles
/// as the overview card slides under the bar, and back out on the way up.
- (void)updateTitleDocking
{
    UIView *card = _overview.card;
    if (!card.window || !_titleSummary) return;
    UITableView *table = self.tableView;
    CGRect frame = [table convertRect:card.bounds fromView:card];
    CGFloat barBottom = table.contentOffset.y + table.adjustedContentInset.top;
    CGFloat span = 56;
    CGFloat progress = MIN(1, MAX(0, (barBottom - (CGRectGetMaxY(frame) - span)) / span));
    if (fabs(progress - _dockProgress) < 0.001) return;
    _dockProgress = progress;
    BOOL reduceMotion = WQMTheme.shouldReduceMotion;
    _titleSummary.alpha = progress;
    CGFloat scale = reduceMotion ? 1 : 0.9 + 0.1 * progress;
    CGFloat lift = reduceMotion ? 0 : 8 * (1 - progress);
    _titleSummary.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, lift), scale, scale);
    _titleSummary.accessibilityElementsHidden = progress < 0.5;
}

#pragma mark Data

- (void)scan
{
    // Not while a clean is on the page: a scan swaps the rows the stage is working through.
    if (_cleaning || _stage != WQMCleanStageIdle) {
        [self.refreshControl endRefreshing];
        return;
    }
    [_scanCancellation cancel];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _scanCancellation = cancellation;
    NSUInteger generation = ++_scanGeneration;
    _scanning = YES;
    // Every scan's results make their entrance, not only the first page
    // load: pull-to-refresh and post-operation rescans replay it as well.
    _entrancePending = YES;
    _needsOperationRefresh = NO;
    _status = WQML(@"CLEAN_SCANNING_APPS", @"正在扫描 App 缓存…");
    [self updateSummary];
    [self.tableView reloadData];
    WQMCacheService *service = [WQMCacheService new];
    __weak typeof(self) weakSelf = self;
    [service scanWithCancellation:cancellation progress:^(NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        self->_status = status;
        [self updateSummary];
    } completion:^(NSArray<WQMCleanItem *> *items, NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        self->_scanCancellation = nil;
        self->_scanning = NO;
        self->_items = items;
        self->_eligible = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == YES"]];
        self->_limited = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == NO"]];
        [self->_expandedKeys removeAllObjects];
        if (self->_focusedBundleIdentifier.length) {
            // Opened for one app: only it is selected and open. Otherwise "清理 · 社交"
            // would clean every app's cache.
            for (WQMCleanItem *item in items) {
                BOOL mine = [item.bundleIdentifier isEqualToString:self->_focusedBundleIdentifier];
                item.selected = item.eligible && mine;
                if (mine && item.bundleIdentifier.length) [self->_expandedKeys addObject:item.bundleIdentifier];
            }
        }
        self->_status = status;
        [self.refreshControl endRefreshing];
        [self updateSummary];
        [self.tableView reloadData];
        [self scrollToFocusedAppIfNeeded];
        self->_hasResults = YES;
        if (self->_entrancePending && self.view.window) [self playEntrance];
        // From here on a figure that changes counts to its new value.
        self->_overview.animatesChanges = YES;
    }];
}

/// Brings the focused app into view; leaves the list alone when it is already visible,
/// so the overview card is not pushed under the bar for nothing.
- (void)scrollToFocusedAppIfNeeded
{
    if (!_focusedBundleIdentifier.length) return;
    // The rows of apps that can be cleaned come first, one per entry of _eligible.
    NSUInteger index = [_eligible indexOfObjectPassingTest:^BOOL(WQMCleanItem *item, __unused NSUInteger i, __unused BOOL *stop) {
        return [item.bundleIdentifier isEqualToString:self->_focusedBundleIdentifier];
    }];
    if (index == NSNotFound) return;
    NSIndexPath *target = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *table = self.tableView;
        if (target.section >= table.numberOfSections || target.row >= [table numberOfRowsInSection:target.section]) return;
        [table layoutIfNeeded];
        CGRect rect = [table rectForRowAtIndexPath:target];
        CGFloat top = table.contentOffset.y + table.adjustedContentInset.top;
        CGFloat bottom = CGRectGetMaxY(table.bounds) - table.adjustedContentInset.bottom;
        if (CGRectGetMinY(rect) >= top && CGRectGetMaxY(rect) <= bottom) return;
        [table scrollToRowAtIndexPath:target atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
    });
}

// Deleting, restoring or putting files back elsewhere changes the caches too: rescan.
// Busy or out of sight, the page keeps the flag and rescans once visible and idle.
- (void)operationStoreDidChange:(NSNotification *)notification
{
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record] : [WQMDataRefreshPlan planForRecord:nil];
    if (!(plan.scope & WQMDataRefreshScopeAppData)) return;
    if (_focusedBundleIdentifier.length && ![plan affectsAppWithBundleIdentifier:_focusedBundleIdentifier]) return;
    _needsOperationRefresh = YES;
    NSUInteger token = ++_operationRefreshToken;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || token != self->_operationRefreshToken) return;
        [self refreshAfterOperationIfNeeded];
    });
}

- (void)refreshAfterOperationIfNeeded
{
    if (!_needsOperationRefresh || _scanning || _cleaning || _stage != WQMCleanStageIdle || !self.viewIfLoaded.window) return;
    [self scan];
}


- (NSArray<WQMCleanItem *> *)selectedItems
{
    return [_eligible filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"selected == YES"]];
}

- (void)updateSummary
{
    BOOL interactive = !_scanning && !_cleaning;
    [_overview updateWithItems:_items scanning:_scanning status:_status ?: @"" interactive:interactive];
    BOOL animated = _overview.animatesChanges;
    unsigned long long picked = 0, total = 0;
    NSUInteger count = 0;
    for (WQMCleanItem *item in _eligible) {
        total += item.bytes;
        if (!item.selected) continue;
        picked += item.selectedBytes;
        count++;
    }
    [_titleSummary setPicked:WQMFormatBytes(picked) total:WQMFormatBytes(total)];
    // The small ring: picked against the rest.
    [_titleSummary.ring setFractions:total ? @[@((double)picked / total), @((double)(total - picked) / total)] : @[]
                              colors:@[WQMCleanAccentColor(), UIColor.clearColor]
                              picked:@[@YES, @NO]];

    // While a clean runs the bar shows what has been freed: see the stage methods.
    if (_stage != WQMCleanStageIdle) return;
    // The bar: what is picked on the left; the button carries the same for VoiceOver.
    WQMCleanSweepButton *button = _cleanBar.button;
    NSString *pickedText = WQMFormatBytes(picked);
    if (_scanning) {
        [_cleanBar setCaption:WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…") bytes:picked format:nil
                       dimmed:YES animated:animated duration:0.52];
        button.accessibilityLabel = WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…");
        button.accessibilityValue = nil;
    } else if (!count) {
        [_cleanBar setCaption:WQML(@"CLEAN_BAR_NONE", @"还没有选择 App") bytes:picked format:nil
                       dimmed:YES animated:animated duration:0.52];
        button.accessibilityLabel = WQML(@"CLEAN_PICK_FIRST", @"先选择要清理的 App");
        button.accessibilityValue = nil;
    } else {
        NSString *caption = [NSString stringWithFormat:WQML(@"CLEAN_BAR_PICKED", @"已选 %lu 个 App"), (unsigned long)count];
        [_cleanBar setCaption:caption
                        bytes:picked format:nil dimmed:NO animated:animated duration:0.52];
        button.accessibilityLabel = [NSString stringWithFormat:WQML(@"CLEAN_SELECTED_ACTION_BYTES", @"清理已选 %@"), pickedText];
        button.accessibilityValue = caption;
    }
    button.enabled = interactive && count > 0;
    _cleanBar.hidden = !_scanning && _eligible.count == 0;
}

- (void)selectionDidChange
{
    [self updateSummary];
    BOOL changed = NO;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.section != 0 || indexPath.row >= (NSInteger)_eligible.count) continue;
        WQMCleanerRowCell *cell = (WQMCleanerRowCell *)[self.tableView cellForRowAtIndexPath:indexPath];
        WQMCleanItem *item = _eligible[(NSUInteger)indexPath.row];
        WQMCleanCheckState before = cell.checkState;
        [cell configureWithItem:item expanded:[_expandedKeys containsObject:item.bundleIdentifier ?: @""]
                    interactive:!_scanning && !_cleaning];
        // A check that changed pops, whether the row or a quick pick changed it.
        if (cell.checkState == before || _cleaning) continue;
        changed = YES;
        [cell playCheckChange];
    }
    if (changed) [_cleanBar.button nudge];
}

/// Select All is a switch: with every app picked it drops them all, otherwise
/// (none or some picked) it picks them all.
- (void)toggleAll
{
    BOOL all = YES;
    for (WQMCleanItem *item in _eligible) {
        if (WQMCleanItemCheckState(item) != WQMCleanCheckOn) { all = NO; break; }
    }
    for (WQMCleanItem *item in _eligible) item.selected = !all;
    [self selectionDidChange];
}

- (void)selectLarge
{
    for (WQMCleanItem *item in _eligible) item.selected = item.bytes >= kWQMCleanLargeBytes;
    [self selectionDidChange];
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_eligible.count && !_limited.count) return 1;
    return (NSInteger)_eligible.count + (_limited.count ? 1 : 0) + (!_eligible.count ? 1 : 0);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSInteger row = indexPath.row;
    // With nothing to clean, the empty state comes before the limited row.
    if (!_eligible.count && row == 0) {
        WQMBackupEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"] ?:
            [[WQMBackupEmptyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        if (_scanning) {
            [cell configureWithTitle:WQML(@"CLEAN_SCANNING_CACHES", @"正在扫描缓存") detail:_status ?: @"" symbol:@"hourglass"];
        } else {
            [cell configureWithTitle:WQML(@"CLEAN_NO_ELIGIBLE_CACHES", @"没有可清理的 App 缓存")
                              detail:WQML(@"CLEAN_EMPTY_RESCAN_HINT", @"点按此卡片可重新扫描") symbol:@"checkmark.circle"];
        }
        cell.accessibilityIdentifier = @"cleaner.empty";
        return cell;
    }
    if (row < (NSInteger)_eligible.count) {
        WQMCleanerRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"] ?:
            [[WQMCleanerRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
        WQMCleanItem *item = _eligible[(NSUInteger)row];
        NSString *key = item.bundleIdentifier ?: @"";
        // The phase first: a reused row must not carry the last row's into this one.
        [cell setPhase:WQMCleanRowPhaseIdle animated:NO];
        [cell configureWithItem:item expanded:[_expandedKeys containsObject:key] interactive:!_scanning && !_cleaning];
        [cell setPhase:item == _workingItem ? WQMCleanRowPhaseWorking
            : [_doneItems containsObject:item] ? WQMCleanRowPhaseDone : WQMCleanRowPhaseIdle animated:NO];
        __weak typeof(self) weakSelf = self;
        cell.changeHandler = ^{ [weakSelf selectionDidChange]; };
        cell.expandHandler = ^{ [weakSelf toggleExpansionForItem:item]; };
        return cell;
    }
    WQMCleanerLimitedCell *cell = [tableView dequeueReusableCellWithIdentifier:@"limited"] ?:
        [[WQMCleanerLimitedCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"limited"];
    [cell configureWithItems:_limited];
    return cell;
}

- (void)toggleExpansionForItem:(WQMCleanItem *)item
{
    NSString *key = item.bundleIdentifier ?: @"";
    if ([_expandedKeys containsObject:key]) [_expandedKeys removeObject:key];
    else [_expandedKeys addObject:key];
    NSUInteger index = [_eligible indexOfObject:item];
    if (index == NSNotFound) return;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
    WQMCleanerRowCell *cell = (WQMCleanerRowCell *)[self.tableView cellForRowAtIndexPath:indexPath];
    void (^update)(void) = ^{
        [cell configureWithItem:item expanded:[self->_expandedKeys containsObject:key] interactive:!self->_scanning && !self->_cleaning];
        [cell layoutIfNeeded];
    };
    // The new places are new elements; tell VoiceOver the row changed.
    void (^announce)(BOOL) = ^(__unused BOOL finished) {
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, cell);
    };
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{
            [self.tableView performBatchUpdates:update completion:announce];
        }];
    } else {
        [self.tableView performBatchUpdates:update completion:announce];
    }
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    // App rows handle their own taps; limited and empty rows are tappable.
    return indexPath.row >= (NSInteger)_eligible.count;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_eligible.count) return;
    if (!_eligible.count && indexPath.row == 0) {
        if (!_scanning && !_cleaning) [self scan];
        return;
    }
    [self showLimitedApps];
}

- (void)showLimitedApps
{
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (WQMCleanItem *item in _limited) {
        [lines addObject:[NSString stringWithFormat:@"%@：%@", item.name ?: item.bundleIdentifier,
                          item.limitedReason ?: WQML(@"CLEAN_INCOMPLETE_INFO", @"缓存信息不完整")]];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:WQML(@"CLEAN_LIMITED_COUNT", @"%lu 个 App 不可清理"), (unsigned long)_limited.count]
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark File operations

/// The places a long press acts on. A picked row stands for the whole
/// selection (the picked places of every picked app); an unpicked row stands
/// for its own places that are actually there.
- (NSArray<WQMCleanTarget *> *)fileOperationTargetsForItem:(WQMCleanItem *)item
{
    NSMutableArray<WQMCleanTarget *> *targets = [NSMutableArray new];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    if (item.selected) {
        for (WQMCleanItem *picked in [self selectedItems]) {
            for (WQMCleanTarget *target in WQMCleanVisibleTargets(picked)) {
                if (target.selected && target.path.length &&
                    ![paths containsObject:target.path]) {
                    [paths addObject:target.path];
                    [targets addObject:target];
                }
            }
        }
    }
    if (!targets.count) {
        for (WQMCleanTarget *target in WQMCleanVisibleTargets(item)) {
            if (target.path.length && ![paths containsObject:target.path]) {
                [paths addObject:target.path];
                [targets addObject:target];
            }
        }
    }
    return targets;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    // Only app rows are files. The empty row and the limited-apps row
    // aggregate other things, and mid-scan or mid-clean the rows are moving.
    if (_scanning || _cleaning || _stage != WQMCleanStageIdle) return nil;
    if (indexPath.section != 0 || indexPath.row < 0 ||
        indexPath.row >= (NSInteger)_eligible.count) return nil;
    NSArray<WQMCleanTarget *> *targets =
        [self fileOperationTargetsForItem:_eligible[(NSUInteger)indexPath.row]];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    BOOL noAccess = NO;
    for (WQMCleanTarget *target in targets) {
        [paths addObject:target.path];
        if (target.limited) noAccess = YES;
    }
    if (!paths.count) return nil;
    BOOL writable = YES;
    for (NSString *path in paths) {
        if ([WQMFileOperationMenu writeRefusedForPath:path]) writable = NO;
    }
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        // A rename moves a cache place, so the list has to be rescanned
        // rather than just redrawn with the old path.
        return [UIMenu menuWithChildren:[WQMFileOperationMenu actionsForPaths:paths
                                                                     allowCut:writable
                                                                  allowRename:writable
                                                                     noAccess:noAccess
                                                                    presenter:weakSelf
                                                                      refresh:^{ [weakSelf scan]; }]];
    }];
}

- (nullable UITargetedPreview *)tableView:(UITableView *)tableView
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForConfiguration:configuration inTableView:tableView];
}

- (nullable UITargetedPreview *)tableView:(UITableView *)tableView
    previewForDismissingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForConfiguration:configuration inTableView:tableView];
}

- (nullable UITargetedPreview *)cardPreviewForConfiguration:(UIContextMenuConfiguration *)configuration
                                               inTableView:(UITableView *)tableView
{
    id identifier = configuration.identifier;
    NSIndexPath *indexPath = [identifier isKindOfClass:NSIndexPath.class] ? identifier : nil;
    UITableViewCell *cell = indexPath ? [tableView cellForRowAtIndexPath:indexPath] : nil;
    if (![cell isKindOfClass:WQMCleanerRowCell.class]) return nil;
    return [(WQMCleanerRowCell *)cell targetedCardPreview];
}

#pragma mark Clean

- (void)confirmClean
{
    // The result of a clean is on screen: the button, now "完成", puts the page back.
    if (_stage == WQMCleanStageDone) {
        [self leaveCleanResult];
        return;
    }
    if (_scanning || _cleaning) return;
    NSArray<WQMCleanItem *> *selected = [self selectedItems];
    if (!selected.count) return;
    WQMConfirmationGate *gate = [WQMConfirmationGate new];
    NSString *operation = [@"clean:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![gate beginForOperation:operation]) return;
    _cleanGate = gate;
    WQMCleanConfirmViewController *confirm = [[WQMCleanConfirmViewController alloc]
        initWithItems:selected];
    __weak typeof(self) weakSelf = self;
    confirm.confirmHandler = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_cleanGate != gate) return;
        if (![gate acknowledgeScopeForOperation:operation] || ![gate authorizeExecutionForOperation:operation]) return;
        [self cleanItems:selected];
    };
    confirm.cancelHandler = ^{ [gate cancel]; };
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)cleanItems:(NSArray<WQMCleanItem *> *)items
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:^{ [cancellation cancel]; }]) {
        return;
    }
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    _cleanCancellation = cancellation;
    _cleaning = YES;
    [self selectionDidChange];
    [self beginCleanStageWithItems:items];
    NSUInteger generation = _stageGeneration;
    WQMCacheService *service = [WQMCacheService new];
    __weak typeof(self) weakSelf = self;
    [service cleanItems:items cancellation:cancellation progress:^(NSString *status) {
        [banner updateStatus:status];
    } step:^(NSUInteger index, __unused WQMCleanItem *item, BOOL finished, BOOL succeeded, unsigned long long freed) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_stageGeneration) return;
        if (finished) self->_cleanFinished[@(index)] = @[@(succeeded), @(freed)];
        self->_cleanStarted = MAX(self->_cleanStarted, index + 1);
        [self advanceCleanStage];
    } completion:^(unsigned long long freed, NSUInteger cleanedCount, NSUInteger failedCount, BOOL cancelled) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_stageGeneration) {
            [banner hide];
            return;
        }
        self->_cleanResult = @[@(freed), @(cleanedCount), @(failedCount), @(cancelled)];
        // The disk work is over. The banner goes now, so nothing else waits on
        // the page catching up, and what is left to show gets a bounded time.
        [banner hide];
        [self settleCleanStage];
        [self advanceCleanStage];
    }];
}

#pragma mark Clean in progress

- (void)afterDelay:(NSTimeInterval)delay perform:(dispatch_block_t)block
{
    NSUInteger generation = _stageGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, delay) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && generation == self->_stageGeneration) block();
    });
}

- (WQMCleanerRowCell *)cellForItem:(WQMCleanItem *)item
{
    NSUInteger index = [_eligible indexOfObjectIdenticalTo:item];
    if (index == NSNotFound) return nil;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)index inSection:0]];
    return [cell isKindOfClass:WQMCleanerRowCell.class] ? (WQMCleanerRowCell *)cell : nil;
}

- (NSString *)cleanStepTextForIndex:(NSUInteger)index
{
    return [NSString stringWithFormat:WQML(@"CLEAN_STAGE_STEP", @"正在清理 %lu / %lu · %@"),
            (unsigned long)(index + 1), (unsigned long)_cleanQueue.count, _cleanQueue[index].name ?: @""];
}

/// The page becomes the progress of the clean: the card, the rows and the bar.
- (void)beginCleanStageWithItems:(NSArray<WQMCleanItem *> *)items
{
    _stageGeneration++;
    _stage = WQMCleanStageRunning;
    _cleanQueue = [items copy];
    _cleanIndex = 0;
    _cleanStarted = 0;
    _cleanFinished = [NSMutableDictionary new];
    _cleanResult = nil;
    _cleanShowingWork = NO;
    _cleanStepBusy = NO;
    _cleanFreedShown = 0;
    _cleanSettled = NO;
    _cleanFlushPending = NO;
    _workingItem = nil;
    [_doneItems removeAllObjects];
    _cleanPace = MAX(0.22, MIN(1.0, 6.0 / MAX(1, (double)items.count)));
    // Back to the top: the card is where the progress shows.
    UITableView *table = self.tableView;
    [table setContentOffset:CGPointMake(0, -table.adjustedContentInset.top) animated:!WQMTheme.shouldReduceMotion];
    [_overview beginCleaningCount:items.count
                             name:items.firstObject.name ?: @""];
    WQMCleanSweepButton *button = _cleanBar.button;
    button.enabled = YES;
    button.working = YES;
    button.accessibilityLabel = WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理");
    button.accessibilityValue = nil;
    [_cleanBar setCaption:[self cleanStepTextForIndex:0]
                    bytes:0 format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@")
                   dimmed:NO animated:YES duration:0.3];
}

/// Plays the next report, if it is in and the last one has had its time.
- (void)advanceCleanStage
{
    if (_stage != WQMCleanStageRunning || _cleanStepBusy) return;
    if (_cleanFlushPending) {
        [self flushCleanStage];
        return;
    }
    NSUInteger index = _cleanIndex;
    if (index >= _cleanQueue.count) {
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    NSArray<NSNumber *> *finished = _cleanFinished[@(index)];
    if (_cleanStarted <= index && !finished) {
        // Not started. If the service is done, the clean was stopped before this app.
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    WQMCleanItem *item = _cleanQueue[index];
    if (!_cleanShowingWork) {
        _cleanShowingWork = YES;
        _cleanWorkSince = CACurrentMediaTime();
        _workingItem = item;
        if (index) {
            [_overview showCleaningIndex:index count:_cleanQueue.count name:item.name];
            [_cleanBar setCaption:[self cleanStepTextForIndex:index] bytes:_cleanFreedShown
                           format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:NO duration:0];
        }
        [[self cellForItem:item] setPhase:WQMCleanRowPhaseWorking animated:YES];
    }
    if (!finished) {
        // Still on the disk; its report will call back here. If the service is
        // already done, no report is coming: the clean stopped inside this app.
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    _cleanStepBusy = YES;
    BOOL succeeded = finished[0].boolValue;
    unsigned long long freed = finished[1].unsignedLongLongValue;
    // Every app is seen being worked on for a moment, however fast the disk was.
    [self afterDelay:0.38 * _cleanPace - (CACurrentMediaTime() - _cleanWorkSince) perform:^{
        [self playCleanedItem:item succeeded:succeeded freed:freed];
    }];
}

/// An app is done. Its size counts down, its share of the ring drains, the
/// freed total counts up; then the row shows a green tick and folds away.
- (void)playCleanedItem:(WQMCleanItem *)item succeeded:(BOOL)succeeded freed:(unsigned long long)freed
{
    NSTimeInterval drain = succeeded ? MAX(_cleanSettled ? 0.08 : 0.2, 0.72 * _cleanPace) : 0;
    if (succeeded) {
        _cleanFreedShown += freed;
        [_overview drainItem:item freed:_cleanFreedShown duration:drain];
        [_cleanBar setCaption:[self cleanStepTextForIndex:_cleanIndex] bytes:_cleanFreedShown
                       format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:drain];
        [[self cellForItem:item] countSizeDownOver:drain];
    }
    [self afterDelay:drain + 0.04 perform:^{
        self->_workingItem = nil;
        if (succeeded) [self->_doneItems addObject:item];
        // An app that failed goes back to how it was; the result says so at the end.
        [[self cellForItem:item] setPhase:succeeded ? WQMCleanRowPhaseDone : WQMCleanRowPhaseIdle animated:YES];
        [self afterDelay:(succeeded ? 0.33 : 0.1) * self->_cleanPace perform:^{
            if (succeeded) [self removeCleanedItem:item];
            [self afterDelay:0.2 * self->_cleanPace perform:^{
                self->_cleanIndex++;
                self->_cleanShowingWork = NO;
                self->_cleanStepBusy = NO;
                [self advanceCleanStage];
            }];
        }];
    }];
}

/// The cleaned row folds away and the rows under it move up.
- (void)removeCleanedItem:(WQMCleanItem *)item
{
    [self removeCleanedItems:@[item]];
}

- (void)removeCleanedItems:(NSArray<WQMCleanItem *> *)items
{
    NSMutableIndexSet *indexes = [NSMutableIndexSet new];
    for (WQMCleanItem *item in items) {
        NSUInteger index = [_eligible indexOfObjectIdenticalTo:item];
        if (index != NSNotFound) [indexes addIndex:index];
    }
    if (!indexes.count) return;
    NSMutableArray<WQMCleanItem *> *eligible = [_eligible mutableCopy];
    [eligible removeObjectsAtIndexes:indexes];
    _eligible = eligible;
    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray new];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger index, __unused BOOL *stop) {
        [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)index inSection:0]];
    }];
    UITableView *table = self.tableView;
    void (^update)(void) = ^{
        [table deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
        // The last app gone, the empty state takes the first row.
        if (!eligible.count) {
            [table insertRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:0]]
                         withRowAnimation:UITableViewRowAnimationFade];
        }
    };
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{ [table performBatchUpdates:update completion:nil]; }];
    } else {
        [table performBatchUpdates:update completion:nil];
    }
    [self updateSummary];
}

/// How many apps may still play out one by one once the disk work is over, and
/// how long they get between them. More than that are shown in one move.
static const NSUInteger WQMCleanSettleLimit = 8;
static const NSTimeInterval WQMCleanSettleBudget = 2.5;

/// The disk work is over. Whatever the page has not shown yet gets a bounded
/// time: a few apps play out faster, many are shown at once.
- (void)settleCleanStage
{
    if (_stage != WQMCleanStageRunning) return;
    NSUInteger pending = 0;
    for (NSUInteger index = _cleanIndex; index < _cleanQueue.count; index++) {
        if (_cleanFinished[@(index)]) pending++;
    }
    _cleanSettled = YES;
    if (pending > WQMCleanSettleLimit) {
        // The step that is playing ends first; advanceCleanStage then shows the rest together.
        _cleanFlushPending = YES;
        return;
    }
    if (!pending) return;
    // One app takes about 1.63 × pace plus a fixed 0.04 s (see playCleanedItem).
    CGFloat pace = (CGFloat)((WQMCleanSettleBudget / (double)pending - 0.04) / 1.63);
    _cleanPace = MAX(0.05, MIN(_cleanPace, pace));
}

/// Shows every app that is still waiting in one move: their rows go together,
/// the ring loses their share and the freed total counts up once.
- (void)flushCleanStage
{
    _cleanFlushPending = NO;
    _cleanStepBusy = YES;
    NSMutableArray<WQMCleanItem *> *cleaned = [NSMutableArray new];
    for (NSUInteger index = _cleanIndex; index < _cleanQueue.count; index++) {
        NSArray<NSNumber *> *report = _cleanFinished[@(index)];
        if (!report || !report[0].boolValue) continue;
        WQMCleanItem *item = _cleanQueue[index];
        _cleanFreedShown += report[1].unsignedLongLongValue;
        [_doneItems addObject:item];
        [cleaned addObject:item];
    }
    WQMCleanItem *working = _workingItem;
    _workingItem = nil;
    if (working && ![_doneItems containsObject:working]) {
        [[self cellForItem:working] setPhase:WQMCleanRowPhaseIdle animated:NO];
    }
    NSUInteger last = _cleanQueue.count ? _cleanQueue.count - 1 : 0;
    _cleanIndex = _cleanQueue.count;
    _cleanShowingWork = NO;
    NSTimeInterval duration = WQMTheme.shouldReduceMotion ? 0 : 0.4;
    if (cleaned.count) {
        [_overview drainItems:cleaned freed:_cleanFreedShown duration:duration];
        if (_cleanQueue.count) {
            [_overview showCleaningIndex:last count:_cleanQueue.count name:_cleanQueue[last].name];
            [_cleanBar setCaption:[self cleanStepTextForIndex:last] bytes:_cleanFreedShown
                           format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:duration];
        }
        [self removeCleanedItems:cleaned];
    }
    [self afterDelay:duration + 0.05 perform:^{
        self->_cleanStepBusy = NO;
        [self finishCleanStage];
    }];
}

/// The service is done and the page has shown every app it got to.
- (void)finishCleanStage
{
    unsigned long long freed = _cleanResult[0].unsignedLongLongValue;
    NSUInteger cleanedCount = _cleanResult[1].unsignedIntegerValue, failedCount = _cleanResult[2].unsignedIntegerValue;
    BOOL cancelled = _cleanResult[3].boolValue;
    _cleaning = NO;
    _cleanCancellation = nil;
    // The banner was released when the disk work ended; by now it may belong to another operation.
    if (!cancelled && !failedCount && cleanedCount) {
        // All of it worked: the card says so, and no alert gets in the way.
        _stage = WQMCleanStageDone;
        [_overview finishCleaningFreed:freed cleaned:cleanedCount failed:failedCount];
        WQMCleanSweepButton *button = _cleanBar.button;
        button.working = NO;
        button.title = WQML(@"DONE", @"完成");
        button.done = YES;
        button.accessibilityLabel = WQML(@"DONE", @"完成");
        [_cleanBar setCaption:WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成") bytes:freed
                       format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:0.3];
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
            [NSString stringWithFormat:@"%@。%@", WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成"),
             [NSString stringWithFormat:WQML(@"CLEAN_RESULT_MESSAGE", @"已释放约 %@。\n成功 %lu 个，失败 %lu 个。"),
              WQMFormatBytes(freed), (unsigned long)cleanedCount, (unsigned long)failedCount]]);
        // The result stays a moment, then the page goes back to what is left to clean.
        [self afterDelay:3.0 perform:^{
            if (self->_stage == WQMCleanStageDone) [self leaveCleanResult];
        }];
        return;
    }
    // Something failed, or the clean was stopped: say exactly what happened.
    [self endCleanStage];
    [self scan];
    UIAlertController *result = [UIAlertController
        alertControllerWithTitle:cancelled
            ? WQML(@"CLEAN_STOPPED_TITLE", @"清理已停止")
            : WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成")
                         message:[NSString stringWithFormat:
                                  WQML(@"CLEAN_RESULT_MESSAGE",
                                       @"已释放约 %@。\n成功 %lu 个，失败 %lu 个。"),
                                  WQMFormatBytes(freed),
                                  (unsigned long)cleanedCount, (unsigned long)failedCount]
                  preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *ok = [UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                 style:UIAlertActionStyleDefault handler:nil];
    [result addAction:ok];
    result.preferredAction = ok;
    [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
}

/// Puts the card, the rows and the bar back to showing what can be cleaned.
- (void)endCleanStage
{
    _stageGeneration++;
    _stage = WQMCleanStageIdle;
    // What was cleaned is gone; the scan that follows will say what is really left.
    NSHashTable<WQMCleanItem *> *done = _doneItems;
    _items = [_items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(WQMCleanItem *item, __unused NSDictionary *bindings) { return ![done containsObject:item]; }]];
    WQMCleanItem *working = _workingItem;
    _workingItem = nil;
    [[self cellForItem:working] setPhase:WQMCleanRowPhaseIdle animated:NO];
    _cleanQueue = nil;
    _cleanFinished = nil;
    _cleanResult = nil;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                  withRowAnimation:UITableViewRowAnimationNone];
    [_doneItems removeAllObjects];
    [_overview endCleaning];
    WQMCleanSweepButton *button = _cleanBar.button;
    button.working = NO;
    button.done = NO;
    button.title = WQML(@"CLEAN_BAR_ACTION", @"清理");
    [self updateSummary];
}

- (void)leaveCleanResult
{
    [self endCleanStage];
    _entrancePending = YES;
    [self scan];
}

@end
