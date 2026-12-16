#import "WQMStorageChangesViewController.h"
#import "WQMDirectoryChangesViewController.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBackupSelectionViewController.h"
#import "WQMFilesViewController.h"
#import "WQMFileAuditViewController.h"
#import "WQMGlobalFileSearchViewController.h"
#import "WQMContainersViewController.h"
#import "WQMSystemGroupViewController.h"
#import "WQMToolsViewController.h"
#import "WQMAppsViewController.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQMAccessViewController.h"
#import "WQMFilePreviewViewController.h"
#import "WQMAppCache.h"
#import "WQMScanHistory.h"
#import "WQMOperationStore.h"
#import "WQMDataRefresh.h"
#import "WQMAppOverviewView.h"
#import "WQMCleanerViewController.h"
#import "WQMTrashViewController.h"
#import "WQMAppIconService.h"
#import "WQMAppActionsViewController.h"
#import "WQMSpaceLensViewController.h"
#import "WQMBackupFlowViewController.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMDeviceStorage.h"
#import "WQMAppRowCell.h"
#import "WQMAppsSummaryView.h"
#import "WQMExtraTools.h"

static BOOL WQMAppModelIsSystem(WQMAppModel *app)
{
    return [app.bundleIdentifier hasPrefix:@"com.apple."];
}

static dispatch_queue_t WQMIndexSaveQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("mumu.wqmanager.index-save", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

/// Tracks whether the index scan currently owns the global operation banner.
/// The scan keeps running when the user leaves the screen, so it gives the
/// banner back on the way out: the capsule must not hover over another tab and
/// the long-operation gate must not block a backup from a different screen.
/// Ownership lives in this object (not in the view controller) so a scan that
/// outlives the controller still releases the banner exactly once.
@interface WQMScanBannerLease : NSObject
@property (nonatomic, readwrite, getter=isActive) BOOL active;
- (void)end;
@end

@implementation WQMScanBannerLease

- (void)end
{
    if (!self.active) return;
    self.active = NO;
    [WQMLongOperationBanner.shared hide];
}

@end

@interface WQMAppsViewController () <UIAdaptivePresentationControllerDelegate, UISearchResultsUpdating>
@property (nonatomic, strong, nullable) UIVisualEffectView *sheetBlurView;
@end

static BOOL WQMUIHidesFixtureSpinner(void);

@implementation WQMAppsViewController {
    NSArray<WQMAppModel *> *_apps;
    NSArray<WQMAppModel *> *_visibleApps;
    NSString *_query;
    NSString *_status;
    BOOL _statusStale;
    WQScanCancellation *_scanCancellation;
    WQMBackupQueueViewController *_batchController;
    NSUInteger _scanGeneration;
    BOOL _scanning;
    BOOL _scanWaitsForFree;
    WQMRestoreConfirmationPresenter *_restorePresenter;
    WQMAppsSummaryView *_summaryView;
    /// Search lives behind the magnifier in the navigation bar.
    UISearchController *_searchController;
    /// Change of all measured app data since the last comparable scan; nil when there is none.
    NSNumber *_appDataDelta;
    /// Totals of all measured app data over the recent scans, oldest first.
    NSArray<NSNumber *> *_totalSamples;
    /// How many backups there are, for Batch backup on the tools page.
    NSUInteger _backupCount;
    BOOL _storageKnown;
    unsigned long long _storageTotal;
    unsigned long long _storageAvailable;
    WQMAppModel *_growthApp;
    long long _growthAmount;
    /// Bundle identifier → bytes gained since the last comparable scan (> 0 only).
    NSDictionary<NSString *, NSNumber *> *_growthByApp;
    NSUInteger _growthGeneration;
    NSMutableSet<NSString *> *_pendingRefreshBundles;
    BOOL _pendingRefreshAll;
    BOOL _refreshDeferredUntilScanFinishes;
    NSUInteger _refreshBatchGeneration;
    WQScanCancellation *_refreshCancellation;
    NSMutableSet<NSString *> *_animatedApps;
    /// When the screen first came on: rows wait for the cards above them to start.
    CFTimeInterval _entranceStart;
    BOOL _didEnter;
    BOOL _presentedFixtureActions;
    BOOL _pushedFixtureLens;
    BOOL _pendingDataReload;
    WQMScanBannerLease *_bannerLease;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_APPS", @"应用");
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.accessibilityIdentifier = @"apps.table";
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.definesPresentationContext = YES;
    _animatedApps = [NSMutableSet new];

    _summaryView = [[WQMAppsSummaryView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 146)];
    [self installNavigationBar];
    [_summaryView.changeButton addTarget:self action:@selector(showStorageChanges) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.systemGroupTile addTarget:self action:@selector(showSystemGroup) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.favoritesTile addTarget:self action:@selector(showFavorites) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.appSharedTile addTarget:self action:@selector(showContainers) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.goToPathTile addTarget:self action:@selector(showGoToPath) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.searchFilesTile addTarget:self action:@selector(showGlobalSearch) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.batchBackupTile addTarget:self action:@selector(showBackupQueue) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.usedButton addTarget:self action:@selector(showFileAudit) forControlEvents:UIControlEventTouchUpInside];
    // Endless animations keep XCUITest waiting for the app to settle; fixtures get the plain spinner.
    _summaryView.continuousScanMotion = !WQMUIHidesFixtureSpinner();
    self.tableView.tableHeaderView = _summaryView;
    // The header is sized by hand in viewDidLayoutSubviews; rebuild its
    // fonts at a new text size.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class]
                       withTarget:self
                           action:@selector(contentSizeDidChange)];
    [_summaryView setStorage:(WQMStorageSplit){0} fractions:@[] status:WQML(@"PREPARING_SCAN", @"准备扫描")
                    scanning:YES stale:NO];
    [self refreshDeviceStorage];
    [self refreshBackupSummary];
    UITapGestureRecognizer *dismissTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard:)];
    dismissTap.cancelsTouchesInView = NO;
    [self.tableView addGestureRecognizer:dismissTap];
    // 从备份页恢复或回滚后，索引里的体积已经过期：标记一下，回到本页时重扫，
    // 免得用户看到恢复前的旧数字。
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];

    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(refreshApps) forControlEvents:UIControlEventValueChanged];
    [self loadInitialIndex];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [WQMAppIconService cancelPendingRequests];
    [_bannerLease end];
    if (_scanning) [_scanCancellation cancel];
}

#if DEBUG
// The fixture scan runs on a timer; keeping the refresh spinner turning makes
// XCUITest wait for the app to go idle, so a UI test could never reach the tab
// bar while that scan is running. Production keeps the spinner.
static BOOL WQMUIHidesFixtureSpinner(void)
{
    return [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue];
}
#else
static BOOL WQMUIHidesFixtureSpinner(void) { return NO; }
#endif

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // Coming back to a scan that ran while the tab was hidden: pick up the
    // status, the banner and the rows it produced instead of starting a
    // second one.
    if (_scanning) {
        [self restoreScanBanner];
        [self updateSummary];
        if (!self.refreshControl.isRefreshing && !WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
    }
    [self flushDeferredListUpdates];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    _entranceStart = CACurrentMediaTime();
    [_summaryView playEntrance];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (![self.presentedViewController isKindOfClass:WQMAppActionsViewController.class]) [self removeSheetBlur];
#if DEBUG
    if (!_presentedFixtureActions &&
        [NSProcessInfo.processInfo.environment[@"WQM_UI_ACTION_PANEL"] boolValue] &&
        _visibleApps.count) {
        _presentedFixtureActions = YES;
        [self presentActionsForApp:_visibleApps.firstObject];
    }
    [self presentFixtureLensIfNeeded];
#endif
}

- (void)presentFixtureLensIfNeeded
{
#if DEBUG
    if (_pushedFixtureLens) return;
    if (!_visibleApps.count) {
        // 扫描还没回来时先退让，扫描完成前会再次调用；这里再兜一次，避免时序卡住。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self presentFixtureLensIfNeeded]; });
        return;
    }
    NSString *feature = NSProcessInfo.processInfo.environment[@"WQM_UI_FEATURE"];
    if (![NSProcessInfo.processInfo.environment[@"WQM_UI_LENS"] boolValue] && !feature.length) return;
    _pushedFixtureLens = YES;
    WQMAppModel *app = _visibleApps.firstObject;
    NSString *wanted = NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_APP"];
    if (wanted.length) {
        for (WQMAppModel *candidate in _visibleApps) {
            if ([candidate.bundleIdentifier isEqualToString:wanted]) { app = candidate; break; }
        }
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([@[@"sqlite", @"sqlitedb", @"plist", @"text", @"image"] containsObject:feature]) {
            NSDictionary *names = @{@"sqlite":@"inspection.sqlite", @"sqlitedb":@"inspection-database", @"plist":@"inspection.plist", @"text":@"large.txt", @"image":@"large.png"};
            NSString *path = [[app.containerPath stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:names[feature]];
            [self.navigationController pushViewController:[[WQMFilePreviewViewController alloc] initWithFilePath:path name:nil] animated:NO];
        }
        else if ([feature isEqual:@"diagnostics"]) [self.navigationController pushViewController:[WQMAccessViewController new] animated:NO];
        else if ([feature isEqual:@"history"]) [self showStorageChanges];
        else if ([feature isEqual:@"trend"]) [self.navigationController pushViewController:[[WQMStorageChangesViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"directory"]) [self.navigationController pushViewController:[[WQMDirectoryChangesViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"batch"]) [self showBackupQueue];
        else if ([feature isEqual:@"files"]) [self.navigationController pushViewController:[[WQMSpaceLensViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"audit"]) [self showFileAudit];
        else if ([feature isEqual:@"search"]) [self showGlobalSearch];
        else if ([feature isEqual:@"containers"]) [self showContainers];
        else if ([feature isEqual:@"tools"]) [self showAllTools];
        else if ([feature isEqual:@"cleaner"]) [self.navigationController pushViewController:[[WQMCleanerViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"trash"]) [self.navigationController pushViewController:[WQMTrashViewController new] animated:NO];
        else if ([feature isEqual:@"selection"]) [self.navigationController pushViewController:[[WQMBackupSelectionViewController alloc] initWithApp:app completion:^(WQMBackupScopeDescriptor *selection) {}] animated:NO];
        else if ([feature isEqual:@"backup"] || [feature isEqual:@"compare"]) {
            NSArray *records = [WQMBackupStore allBackups];
            WQMBackupRecord *first = records.firstObject, *second = nil;
            for (WQMBackupRecord *record in records) if (![record.path isEqual:first.path] && [record.bundleIdentifier isEqual:first.bundleIdentifier] && [record.requestedParts isEqual:first.requestedParts]) { second = record; break; }
            if (first) [self.navigationController pushViewController:second && [feature isEqual:@"compare"] ? [[WQMFilesViewController alloc] initComparingOlder:second newer:first] : [[WQMFilesViewController alloc] initWithBackup:first] animated:NO];
        } else [self showSpaceLensForApp:app];
    });
#endif
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [self dismissSearchKeyboard];
    [WQMAppIconService cancelPendingRequests];
    // Opening a detail page or another tab is not a reason to throw away a
    // read-only index refresh: it keeps running and the list fills in behind.
    // The banner is handed back so it neither hovers over another tab nor
    // blocks a backup from another screen; coming back re-takes it.
    [_bannerLease end];
}

- (void)restoreScanBanner
{
    if (!_scanning || _bannerLease.isActive) return;
    WQScanCancellation *cancellation = _scanCancellation;
    BOOL taken = [WQMLongOperationBanner tryStartOperationWithTitle:WQML(@"SCANNING_APPS", @"正在扫描")
                                                            status:[self taggedStatus:_status]
                                                     cancelHandler:^{ [cancellation cancel]; }];
    if (!taken) return;   // Another operation owns the banner; the summary still shows the scan.
    if (!_bannerLease) _bannerLease = [WQMScanBannerLease new];
    _bannerLease.active = YES;
}

- (void)dismissKeyboard:(__unused UITapGestureRecognizer *)gesture
{
    [self dismissSearchKeyboard];
}

- (void)dismissSearchKeyboard
{
    [self.view endEditing:YES];
    [_searchController.searchBar resignFirstResponder];
}

- (BOOL)exitSearchIfActive
{
    if (!_searchController.isActive && !_query.length) return NO;
    _searchController.searchBar.text = nil;
    _searchController.active = NO;
    // Deactivating reports the empty text through the results updater, which
    // clears the query and brings the card back; make sure of it either way.
    if (_query.length) {
        _query = nil;
        [self rebuildVisibleApps];
        [self.tableView reloadData];
        [self updateSummaryCardForSearchStateScrollToTop:NO];
    }
    return YES;
}

#pragma mark - Search

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    NSString *query = [searchController.searchBar.text stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ((query.length ? query : nil) == _query || [query isEqualToString:_query]) {
        // Called with the same text when the search opens or closes: only the card changes.
        [self updateSummaryCardForSearchStateScrollToTop:searchController.isActive];
        return;
    }
    [WQMAppIconService cancelPendingRequests];
    _query = query.length ? query : nil;
    [self rebuildVisibleApps];
    // 输入过滤时保留已播过入场动画的 key，避免每敲一个字整列表重播。
    _pendingDataReload = NO;
    [self.tableView reloadData];
    [self updateSummaryCardForSearchStateScrollToTop:NO];
}

// 搜索态把首页顶部的存储卡片和工具入口收起，只留结果列表。
// 原因：卡片很高，键盘弹出后过滤结果会被挤到键盘下方看不见。
- (void)updateSummaryCardForSearchStateScrollToTop:(BOOL)scrollToTop
{
    BOOL searching = _searchController.isActive || _query.length > 0;
    BOOL changed = _summaryView.isCardCollapsed != searching;
    [_summaryView setCardCollapsed:searching];
    if (!changed) return;
    [self relayoutSummaryHeader];
    if (!scrollToTop) return;
    // 收起后表头变矮，把列表拉回顶部让结果进入视野；
    // 等这一轮布局落地再滚动，避免和键盘弹出时的自动滚动打架。
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self_ = weakSelf;
        if (!self_) return;
        [self_.tableView layoutIfNeeded];
        CGFloat top = -self_.tableView.adjustedContentInset.top;
        if (self_.tableView.contentOffset.y > top + 1) {
            [self_.tableView setContentOffset:CGPointMake(0, top) animated:YES];
        }
    });
}

- (void)relayoutSummaryHeader
{
    UIView *header = self.tableView.tableHeaderView;
    if (!header) return;
    CGSize fitting = [_summaryView systemLayoutSizeFittingSize:
                      CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                                        withHorizontalFittingPriority:UILayoutPriorityRequired
                                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGRect frame = header.frame;
    frame.size.width = self.tableView.bounds.size.width;
    frame.size.height = fitting.height;
    header.frame = frame;
    // 重新赋值才会让 UITableView 采用新的表头高度。
    self.tableView.tableHeaderView = header;
}
- (void)refreshApps
{
    if (_scanning) {
        // A pull while the index scan runs must not invalidate the caches that
        // scan is walking; keep the spinner showing the scan that exists.
        if (!self.refreshControl.isRefreshing && !WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
        return;
    }
    // 首页下拉刷新只扫 App：图标用缓存，不刷新图标源、不清图标缓存。
    // 图标源只在启动时和设置页手动刷新。
    wq_enumerate_invalidate();
    wq_display_names_reset_miss();
    [self scan];
}

- (void)loadInitialIndex
{
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
        [self scan];
        return;
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FORCE_SCAN"] boolValue]) {
        [self scan];
        return;
    }
#endif
    WQMAppCacheSnapshot *cache = [WQMAppCache load];
    if (cache.apps.count) {
        _apps = cache.apps;
        [WQMAppIconService prewarmIconsForBundleIdentifiers:[_apps valueForKey:@"bundleIdentifier"]];
        _scanning = NO;
        _status = [self cacheStatusForDate:cache.updatedAt];
        if (cache.limitedCount > 0) {
            _status = [NSString stringWithFormat:
                       WQML(@"APP_INDEX_LIMITED_SUFFIX", @"%@ · %lu 个受限"),
                       _status, (unsigned long)cache.limitedCount];
        }
        _statusStale = NO;
        [self rebuildVisibleApps];
        [self updateSummary];
        [self updateRecentGrowthForApps:_apps];
        [self.tableView reloadData];

        // 启动全扫：有缓存先显示缓存，扫完一次替换，不等 30 分钟。
        [self scanWhenFree];
        return;
    }
    [self scanWhenFree];
}

- (NSString *)cacheStatusForDate:(NSDate *)date
{
    NSTimeInterval age = MAX(0, -[date timeIntervalSinceNow]);
    NSString *relative;
    if (age < 60) relative = WQML(@"TIME_JUST_NOW", @"刚刚");
    else if (age < 3600) relative = [NSString stringWithFormat:
                                     WQML(@"TIME_MINUTES_AGO", @"%ld 分钟前"), (long)(age / 60)];
    else if (age < 86400) relative = [NSString stringWithFormat:
                                      WQML(@"TIME_HOURS_AGO", @"%ld 小时前"), (long)(age / 3600)];
    else relative = [NSString stringWithFormat:
                     WQML(@"TIME_DAYS_AGO", @"%ld 天前"), (long)(age / 86400)];
    return [NSString stringWithFormat:WQML(@"APP_INDEX_UPDATED", @"App 索引 · %@更新"), relative];
}

/// A scan the app starts by itself (stale index at launch, coming back to the tab, apps changed):
/// while another operation runs it waits quietly and starts once that ends, instead of the busy
/// alert a pull or the rescan button shows.
- (void)scanWhenFree
{
    if (_scanning) return;
    if (!WQMLongOperationBanner.shared.isBusy) {
        _scanWaitsForFree = NO;
        [self scan];
        return;
    }
    if (_scanWaitsForFree) return;
    _scanWaitsForFree = YES;
    [self pollForFreeScan];
}

- (void)pollForFreeScan
{
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_scanWaitsForFree) return;
        if (self->_scanning) { self->_scanWaitsForFree = NO; return; }
        if (WQMLongOperationBanner.shared.isBusy) { [self pollForFreeScan]; return; }
        self->_scanWaitsForFree = NO;
        [self scan];
    });
}

- (void)scan
{
    if (_scanning) { [self.refreshControl endRefreshing]; return; }
    WQScanCancellation *gateCancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"SCANNING_APPS", @"正在扫描") status:nil cancelHandler:^{ [gateCancellation cancel]; }]) { [self.refreshControl endRefreshing]; return; }
    WQMScanBannerLease *lease = [WQMScanBannerLease new];
    lease.active = YES;
    _bannerLease = lease;
    [_scanCancellation cancel];
    WQScanCancellation *cancellation = gateCancellation;
    NSArray *previousApps = _apps;
    _scanCancellation = cancellation;
    NSUInteger generation = ++_scanGeneration;
    _scanning = YES;
    [WQMAppIconService cancelPendingRequests];
    _status = _apps.count
        ? WQML(@"APP_INDEX_REFRESHING", @"正在后台更新 App 索引…")
        : WQML(@"SCANNING_APPS", @"正在扫描");
    _statusStale = NO;
    [_animatedApps removeAllObjects];
    [self updateSummary];
    if (!WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
    if (!_apps.count) [self.tableView reloadData];

    WQMAppScanner *scanner = [WQMAppScanner new];
    __weak typeof(self) weakSelf = self;
    [scanner scanWithCancellation:cancellation progress:^(NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration || cancellation.isCancelled) return;
        self->_status = status;
        self->_statusStale = NO;
        [self updateSummary];
        if (self->_bannerLease.isActive) [WQMLongOperationBanner.shared updateStatus:status];
    } partial:^(NSArray<WQMAppModel *> *apps) {
        // 有缓存列表时刷新中不更新，扫完 completion 一次替换，避免重排闪动；
        // 无缓存首次扫描边扫边更新。
        if (previousApps.count) return;
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration || cancellation.cancelled) return;
        self->_apps = apps;
        [self rebuildVisibleApps]; [self updateSummary]; [self reloadAppListForDataChange];
    } completion:^(WQMAppScanResult *result) {
        [lease end];
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        if (self->_bannerLease == lease) self->_bannerLease = nil;
        if (result.cancelled) self->_apps = previousApps;
        self->_scanning = NO;
        self->_scanCancellation = nil;
        if (result.apps.count && !result.cancelled) {
            self->_apps = result.apps;
            // Every icon ready on disk before another page needs it.
            [WQMAppIconService prewarmIconsForBundleIdentifiers:[result.apps valueForKey:@"bundleIdentifier"]];
            self->_status = result.status;
            self->_statusStale = NO;
            [self->_animatedApps removeAllObjects];
            dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result]; });
            [self updateRecentGrowthForApps:result.apps];
        } else if (self->_apps.count) {
            self->_status = result.cancelled
                ? WQML(@"APP_INDEX_UPDATE_CANCELLED", @"更新已取消，继续显示缓存索引")
                : WQML(@"APP_INDEX_REFRESH_FAILED", @"刷新失败，继续显示上次索引");
            self->_statusStale = YES;
        } else {
            self->_apps = @[];
            self->_status = result.status;
            self->_statusStale = NO;
        }
        [self rebuildVisibleApps];
        [self updateSummary];
        [self.refreshControl endRefreshing];
        [self reloadAppListForDataChange];
        if (self->_refreshDeferredUntilScanFinishes) [self flushPendingAppRefresh];
#if DEBUG
        if (!self->_presentedFixtureActions &&
            [NSProcessInfo.processInfo.environment[@"WQM_UI_ACTION_PANEL"] boolValue] &&
            self->_visibleApps.count) {
            self->_presentedFixtureActions = YES;
            WQMAppModel *fixture = self->_visibleApps.firstObject;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self presentActionsForApp:fixture];
            });
        }
        [self presentFixtureLensIfNeeded];
#endif
    }];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record]
        : [WQMDataRefreshPlan planForRecord:nil];
    // 备份、导入、导出不改变容器占用，列表不用动。
    if (!(plan.scope & WQMDataRefreshScopeAppData)) return;
    [self scheduleAppRefreshWithPlan:plan];
}

// 清理、恢复、删除、还原往往连着来（清理一次会为每个 App 各写一条记录），
// 合并成一批，只对受影响的 App 各刷一次，不重扫整台设备。
- (void)scheduleAppRefreshWithPlan:(WQMDataRefreshPlan *)plan
{
    if (!_pendingRefreshBundles) _pendingRefreshBundles = [NSMutableSet new];
    if (plan.requiresFullReload || plan.bundleIdentifiers.count == 0) {
        _pendingRefreshAll = YES;
    } else {
        [_pendingRefreshBundles addObjectsFromArray:plan.bundleIdentifiers];
    }
    NSUInteger generation = ++_refreshBatchGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_refreshBatchGeneration) return;
        [self flushPendingAppRefresh];
    });
}

- (void)flushPendingAppRefresh
{
    if (!_pendingRefreshAll && !_pendingRefreshBundles.count) return;
    if (_scanning) {
        // 全量扫描正在进行，等它结束再补，避免两个遍历同时压磁盘。
        _refreshDeferredUntilScanFinishes = YES;
        return;
    }
    _refreshDeferredUntilScanFinishes = NO;
    BOOL all = _pendingRefreshAll;
    NSSet<NSString *> *identifiers = _pendingRefreshBundles ? [_pendingRefreshBundles copy] : [NSSet set];
    [_pendingRefreshBundles removeAllObjects];
    _pendingRefreshAll = NO;

    if (all) { [self scanWhenFree]; return; }

    NSMutableArray<WQMAppModel *> *targets = [NSMutableArray new];
    for (WQMAppModel *app in _apps) {
        if (!app.bundleIdentifier.length) continue;
        if ([identifiers containsObject:app.bundleIdentifier]) [targets addObject:app];
    }
    if (!targets.count) return;
    [self refreshAppsInPlace:targets];
}

// 逐个刷新：一次只重算一个容器，滚动和交互不会被一轮全量扫描卡住。
- (void)refreshAppsInPlace:(NSArray<WQMAppModel *> *)apps
{
    [_refreshCancellation cancel];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _refreshCancellation = cancellation;
    [self refreshAppsInPlace:apps index:0 cancellation:cancellation changed:NO];
}

- (void)refreshAppsInPlace:(NSArray<WQMAppModel *> *)apps
                     index:(NSUInteger)index
              cancellation:(WQScanCancellation *)cancellation
                   changed:(BOOL)changed
{
    if (index >= apps.count || cancellation.isCancelled) {
        if (changed) {
            [self updateSummary];
            [self updateRecentGrowthForApps:_apps];
            [self saveIndexWithoutHistory];
        }
        return;
    }
    WQMAppModel *app = apps[index];
    __weak typeof(self) weakSelf = self;
    [[WQMAppScanner new] refreshApp:app cancellation:cancellation completion:^(WQMAppModel *updated) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || cancellation.isCancelled) return;
        BOOL didChange = NO;
        if (updated) {
            NSMutableArray<WQMAppModel *> *list = [self->_apps mutableCopy];
            NSUInteger position = [list indexOfObjectPassingTest:
                ^BOOL(WQMAppModel *item, NSUInteger __unused idx, BOOL *__unused stop) {
                    return [item.containerPath isEqualToString:app.containerPath];
                }];
            if (position != NSNotFound) {
                list[position] = updated;
                self->_apps = list;
                didChange = YES;
            }
        }
        if (didChange) {
            [self rebuildVisibleApps];
            [self updateSummary];
            [self reloadAppListForDataChange];
        }
        [self refreshAppsInPlace:apps
                           index:index + 1
                    cancellation:cancellation
                         changed:(changed || didChange)];
    }];
}

- (void)saveIndexWithoutHistory
{
    WQMAppScanResult *result = [WQMAppScanResult new];
    result.apps = _apps;
    result.status = _status;
    for (WQMAppModel *item in _apps) {
        if (!item.sizeKnown || !item.identityKnown || !item.accessAvailable) result.limitedCount++;
    }
    dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result recordHistory:NO]; });
}

// 「当前情况」的点按：每一行都落到已有的那一屏，并带上这个 App 的上下文。
- (void)handleOverviewRoute:(WQMAppPanelRoute)route forApp:(WQMAppModel *)app
{
    if (!app) return;
    switch (route) {
        case WQMAppPanelRouteSpace:
            [self showSpaceLensForApp:app];
            break;
        case WQMAppPanelRouteGrowth:
            [self.navigationController pushViewController:
                [[WQMDirectoryChangesViewController alloc] initWithApp:app] animated:YES];
            break;
        case WQMAppPanelRouteCache:
            [self.navigationController pushViewController:
                [[WQMSpaceLensViewController alloc] initWithCacheForApp:app] animated:YES];
            break;
        case WQMAppPanelRouteTrash:
            [self.navigationController pushViewController:[WQMTrashViewController new] animated:YES];
            break;
        case WQMAppPanelRouteBackups: {
            UITabBarController *tabs = self.tabBarController;
            if (!tabs || tabs.viewControllers.count < 2) break;
            tabs.selectedIndex = 1;
            UINavigationController *navigation = (UINavigationController *)tabs.viewControllers[1];
            UIViewController *root = navigation.viewControllers.firstObject;
            // 备份页的这个入口用 performSelector 调用：它由备份页自己提供，
            // 应用页不因此多依赖一个控制器头文件。
            SEL focus = NSSelectorFromString(@"showBackupsForBundleIdentifier:");
            if (root && [root respondsToSelector:focus]) {
                IMP imp = [root methodForSelector:focus];
                ((void (*)(id, SEL, NSString *))imp)(root, focus, app.bundleIdentifier);
            }
            break;
        }
    }
}

- (void)reloadAppListForDataChange
{
    if (!self.view.window ||
        self.tableView.isTracking || self.tableView.isDragging || self.tableView.isDecelerating) {
        _pendingDataReload = YES;
        return;
    }
    [self reloadListAnimated];
}

- (void)flushDeferredListUpdates
{
    if (_pendingDataReload) {
        _pendingDataReload = NO;
        [self reloadListAnimated];
    }
}

/// Redraws the list after its order or its rows changed. Rows that stay slide
/// to their new places, rows that are new fade in, rows that left fade out,
/// and a size that changed counts to its new value. The header may have
/// changed height too: the rows slide for that as well.
- (void)reloadListAnimated
{
    UITableView *table = self.tableView;
    NSMutableDictionary<NSString *, WQMAppRowCell *> *rows = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *before = [NSMutableDictionary new];
    if (self.view.window && !WQMTheme.shouldReduceMotion) {
        for (UITableViewCell *cell in table.visibleCells) {
            if (![cell isKindOfClass:WQMAppRowCell.class]) continue;
            WQMAppRowCell *row = (WQMAppRowCell *)cell;
            if (!row.appKey) continue;
            rows[row.appKey] = row;
            before[row.appKey] = @[@(CGRectGetMinY(row.frame)), @(row.shownBytes), @(row.showsGrowth)];
        }
    }
    if (!before.count || !_visibleApps.count) {
        // From or to an empty state there is nothing to slide: the rows make their entrance.
        if (self.view.window && !before.count) [_animatedApps removeAllObjects];
        [table reloadData];
        return;
    }
    NSMutableSet<NSString *> *staying = [NSMutableSet new];
    for (WQMAppModel *app in _visibleApps) [staying addObject:WQMAppsRowKey(app)];
    NSMutableArray<UIView *> *ghosts = [NSMutableArray new];
    [rows enumerateKeysAndObjectsUsingBlock:^(NSString *key, WQMAppRowCell *row, __unused BOOL *stop) {
        if ([staying containsObject:key]) return;
        UIView *ghost = [row snapshotViewAfterScreenUpdates:NO];
        if (!ghost) return;
        ghost.frame = row.frame;
        ghost.userInteractionEnabled = NO;
        ghost.isAccessibilityElement = NO;
        [ghosts addObject:ghost];
    }];
    [rows removeAllObjects];
    [_animatedApps unionSet:staying];   // These rows move; they do not make an entrance.
    [table reloadData];
    // Twice: the first pass gives the header its new height, the second lays the rows out under it.
    [self.view layoutIfNeeded];
    [table layoutIfNeeded];

    CGFloat reach = table.bounds.size.height;
    NSArray<UITableViewCell *> *cells = [table.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    NSUInteger order = 0;
    for (UITableViewCell *cell in cells) {
        if (![cell isKindOfClass:WQMAppRowCell.class]) continue;
        WQMAppRowCell *row = (WQMAppRowCell *)cell;
        if (!row.appKey) continue;
        NSArray<NSNumber *> *was = before[row.appKey];
        if (!was) {
            [row playAppearWithDelay:0.09 + order * 0.025];
        } else {
            CGFloat offset = MAX(-reach, MIN(reach, was[0].doubleValue - CGRectGetMinY(row.frame)));
            if (fabs(offset) >= 1) [row slideFromOffset:offset delay:order * 0.022];
            [row countSizeFromBytes:was[1].unsignedLongLongValue growthWasShown:was[2].boolValue];
        }
        order++;
    }
    for (UIView *ghost in ghosts) {
        [table insertSubview:ghost atIndex:0];
        [UIView animateWithDuration:0.22 delay:0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            ghost.alpha = 0;
            ghost.transform = CGAffineTransformMakeScale(0.94, 0.94);
        } completion:^(__unused BOOL finished) { [ghost removeFromSuperview]; }];
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate
{
    if (!decelerate) [self flushDeferredListUpdates];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView
{
    [self flushDeferredListUpdates];
}

/// The apps with a measured size, largest first.
- (NSArray<WQMAppModel *> *)measuredAppsBySize
{
    NSArray<WQMAppModel *> *measured = [_apps filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMAppModel *app, NSDictionary *__unused bindings) { return app.sizeKnown; }]];
    return [measured sortedArrayUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
        return a.dataSize == b.dataSize ? NSOrderedSame : a.dataSize > b.dataSize ? NSOrderedAscending : NSOrderedDescending;
    }];
}

- (void)updateSummary
{
    NSArray<WQMAppModel *> *bySize = [self measuredAppsBySize];
    unsigned long long measured = 0, top = 0;
    NSMutableArray<NSNumber *> *largest = [NSMutableArray new];
    for (WQMAppModel *app in bySize) {
        measured += app.dataSize;
        if (largest.count < 3) {
            [largest addObject:@(app.dataSize)];
            top += app.dataSize;
        }
    }
    WQMStorageSplit split = _storageKnown
        ? WQMStorageSplitMake(_storageTotal, _storageAvailable, measured)
        : (WQMStorageSplit){0};
    // Storage bar: the three largest apps, the other apps, then the rest in use.
    NSMutableArray<NSNumber *> *storage = [NSMutableArray new];
    if (split.valid) {
        double total = (double)split.total, scale = measured ? (double)split.apps / (double)measured : 0;
        for (NSUInteger index = 0; index < 3; index++) {
            [storage addObject:@(index < largest.count ? largest[index].doubleValue * scale / total : 0)];
        }
        [storage addObject:@((double)(measured - top) * scale / total)];
        [storage addObject:@((double)split.other / total)];
    }
    [_summaryView setStorage:split fractions:storage status:[self taggedStatus:_status]
                    scanning:_scanning stale:_statusStale];
    [_summaryView setAppData:measured appCount:bySize.count];
    [_summaryView setChange:_appDataDelta];
    [self.view setNeedsLayout];
}

/// Reads the device volume off the main thread, then redraws the storage card.
- (void)refreshDeviceStorage
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        unsigned long long total = 0, available = 0;
        BOOL known = WQMDeviceStorageRead(NSHomeDirectory(), &total, &available);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_storageKnown = known;
            self->_storageTotal = total;
            self->_storageAvailable = available;
            [self updateSummary];
        });
    });
}

/// How many backups there are, for the tools page; read off the main thread.
- (void)refreshBackupSummary
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<WQMBackupRecord *> *backups = [WQMBackupStore allBackups];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_backupCount = backups.count;
        });
    });
}

/// "前往路径": type a path, land on that folder (or file preview).
- (void)showGoToPath
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"GO_TO_PATH", @"前往路径")
                         message:WQML(@"GO_TO_PATH_PROMPT", @"输入要打开的完整路径。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"/var/mobile/…";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = UIKeyboardTypeURL;
        field.accessibilityIdentifier = @"apps.go-to-path.field";
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"GO_TO_PATH_CONFIRM", @"前往")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf openPath:alert.textFields.firstObject.text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentGoToPathMessage:(NSString *)title body:(NSString *)body
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                     message:body
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openPath:(NSString *)rawPath
{
    NSString *path = [rawPath stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([path hasPrefix:@"file://"]) path = [NSURL URLWithString:path].path ?: path;
    path = path.stringByExpandingTildeInPath;
    if (path.length && ![path hasPrefix:@"/"]) path = [@"/" stringByAppendingString:path];
    path = path.stringByStandardizingPath;
    if (!path.length) {
        [self presentGoToPathMessage:WQML(@"GO_TO_PATH", @"前往路径")
                                body:WQML(@"GO_TO_PATH_PROMPT", @"输入要打开的完整路径。")];
        return;
    }
    // Probe with the same grant the browser uses, off the main thread: a path
    // that is not there, or a folder that cannot be listed, says so instead of
    // opening an empty page. The borrow is given back either way; the browser
    // takes its own grant when it opens.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(path);
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        BOOL isDirectory = exists && S_ISDIR(st.st_mode);
        NSString *listError = nil;
        BOOL readable = !isDirectory || wq_list(path, &listError) != nil;
        NSString *hint = readable ? nil : wq_permission_hint(path, NO);
        if (borrowed) wq_grant_release(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.navigationController.topViewController != self) return;
            if (!exists) {
                [self presentGoToPathMessage:WQML(@"GO_TO_PATH_NOT_FOUND", @"路径不存在") body:path];
                return;
            }
            if (!readable) {
                [self presentGoToPathMessage:WQML(@"GO_TO_PATH_UNREADABLE", @"无法读取这个路径")
                                        body:hint.length ? hint : (listError.length ? listError : path)];
                return;
            }
            NSString *name = path.lastPathComponent;
            if (isDirectory) {
                // The same file browser as from an app's detail page. When
                // the path sits inside a known app container, open it as
                // that app so title, breadcrumb and trash behave the same;
                // any other path browses standalone by its real segments.
                WQMAppModel *owner = nil;
                for (WQMAppModel *app in self->_apps) {
                    NSString *container = app.containerPath;
                    if (!container.length) continue;
                    if ([path isEqualToString:container] ||
                        [path hasPrefix:[container stringByAppendingString:@"/"]]) {
                        if (!owner || container.length > owner.containerPath.length) owner = app;
                    }
                }
                WQMSpaceLensViewController *browser;
                if (owner) {
                    NSString *relative = [path isEqualToString:owner.containerPath] ? @""
                        : [path substringFromIndex:owner.containerPath.length + 1];
                    browser = relative.length
                        ? [[WQMSpaceLensViewController alloc] initWithApp:owner relativePath:relative]
                        : [[WQMSpaceLensViewController alloc] initWithApp:owner];
                } else {
                    browser = [[WQMSpaceLensViewController alloc]
                        initWithPath:path title:name.length ? name : path];
                }
                [self.navigationController pushViewController:browser animated:YES];
            } else {
                [self.navigationController pushViewController:
                    [[WQMFilePreviewViewController alloc] initWithFilePath:path name:name] animated:YES];
            }
        });
    });
}

- (void)updateRecentGrowthForApps:(NSArray<WQMAppModel *> *)apps
{
    NSUInteger generation = ++_growthGeneration;
    __weak typeof(self) weakSelf = self;
    // The serial queue orders this read after the completed scan has saved its history.
    dispatch_async(WQMIndexSaveQueue(), ^{
        WQMAppModel *largest = nil;
        long long highest = 0;
        NSMutableDictionary<NSString *, NSNumber *> *growth = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) {
            NSNumber *change = [WQMScanHistory changeForApp:app];
            if (change.longLongValue > 0 && app.bundleIdentifier.length) growth[app.bundleIdentifier] = change;
            if (change.longLongValue > highest) {
                highest = change.longLongValue;
                largest = app;
            }
        }
        // All app data against the previous scan, when the two are comparable.
        NSArray<NSDictionary *> *totals = [WQMScanHistory totalSamples];
        NSNumber *delta = nil;
        if (totals.count >= 2 && [totals.lastObject[@"ComparableToPrevious"] boolValue]) {
            long long now = [totals.lastObject[@"Bytes"] longLongValue];
            long long before = [totals[totals.count - 2][@"Bytes"] longLongValue];
            delta = @(now - before);
        }
        // The recent run of comparable totals for the trend line.
        NSMutableArray<NSNumber *> *trend = [NSMutableArray new];
        for (NSDictionary *sample in totals.reverseObjectEnumerator) {
            [trend insertObject:@([sample[@"Bytes"] longLongValue]) atIndex:0];
            if (trend.count >= 8 || ![sample[@"ComparableToPrevious"] boolValue]) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_growthGeneration) return;
            self->_growthApp = largest;
            self->_growthAmount = highest;
            self->_growthByApp = growth;
            self->_appDataDelta = delta;
            self->_totalSamples = trend;
            [self updateSummary];
            [self reloadAppListForDataChange];
        });
    });
}

- (void)openRecentGrowth
{
    if (_growthApp) {
        WQMDirectoryChangesViewController *detail = [[WQMDirectoryChangesViewController alloc] initWithApp:_growthApp];
        [self.navigationController pushViewController:detail animated:YES];
    } else {
        [self showStorageChanges];
    }
}

/// UI tests need to see whether a scan was restarted or simply kept running.
/// Off unless the test asks for it, and it never leaves DEBUG builds.
- (NSString *)taggedStatus:(NSString *)status
{
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_SCAN_TAG"] boolValue]) {
        return [NSString stringWithFormat:@"%@ · 第%lu次扫描",
                status, (unsigned long)_scanGeneration];
    }
#endif
    return status;
}

/// A small "应用" on the leading side, and search on the
/// trailing side. No large title: the storage card is the screen's headline.
- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // The centred title gives way to the leading one.
    item.titleView = [UIView new];

    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMScaledFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;

    // A clear bar over the plain page; the system's scroll edge effect keeps it
    // readable once the list runs underneath.
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    appearance.titleTextAttributes = self.navigationController.navigationBar.standardAppearance.titleTextAttributes ?: @{};
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self;
    _searchController.obscuresBackgroundDuringPresentation = NO;
    _searchController.searchBar.placeholder = WQML(@"SEARCH_APPS", @"搜索 App");
    _searchController.searchBar.searchTextField.accessibilityIdentifier = @"apps.search.field";
    item.searchController = _searchController;
    // Only a magnifier until it is tapped; it then opens in the bar itself.
    item.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementIntegratedButton;
    item.searchBarPlacementAllowsToolbarIntegration = NO;
    UIBarButtonItem *search = item.searchBarPlacementBarButtonItem;
    search.accessibilityIdentifier = @"apps.search";

    if (@available(iOS 27.0, *)) {
        item.rightBarButtonItems = @[search];
    }
    // iOS 26: the integrated-button placement puts the search button in
    // the bar on its own. Refresh is pull-to-refresh only.
}

- (void)contentSizeDidChange
{
    // This runs while the new text size is still being handed down the view
    // tree. Rebuild on the next turn of the run loop, when every view has
    // the new size, so the header is measured with them.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_summaryView updateForContentSize];
        [self updateSummary];
        [self.tableView reloadData];
    });
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGSize fitting = [_summaryView systemLayoutSizeFittingSize:
                      CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                                        withHorizontalFittingPriority:UILayoutPriorityRequired
                                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(self.tableView.tableHeaderView.frame.size.height - fitting.height) > 0.5) {
        [self relayoutSummaryHeader];
    }
}

- (void)rebuildVisibleApps
{
    // Fixed default (scan) order; search is the only narrowing left.
    if (_query.length) {
        NSString *query = _query;
        _visibleApps = [_apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(WQMAppModel *app, NSDictionary *__unused bindings) {
                return [app.displayName localizedCaseInsensitiveContainsString:query] ||
                       [app.bundleIdentifier localizedCaseInsensitiveContainsString:query] ||
                       [app.searchInitials containsString:query.lowercaseString];
            }]];
    } else {
        _visibleApps = _apps;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_visibleApps.count) return 1;
    return _visibleApps.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMAppRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"];
    if (!cell) {
        cell = [[WQMAppRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
    }

    if (!_visibleApps.count) {
        if (_apps.count) {
            [cell configureEmptySearch];
        } else {
            [cell configureEmptyScanning:_scanning status:_status];
        }
        return cell;
    }

    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_visibleApps.count) return cell;
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [cell configureWithApp:app growth:app.bundleIdentifier.length
        ? _growthByApp[app.bundleIdentifier].longLongValue : 0];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMAppRowCell.class] || indexPath.row >= (NSInteger)_visibleApps.count ||
        !_animatedApps) return;
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    NSString *key = app.bundleIdentifier.length ? app.bundleIdentifier : app.containerPath;
    if ([_animatedApps containsObject:key]) return;
    [_animatedApps addObject:key];
    if (self.tableView.isTracking || self.tableView.isDragging || self.tableView.isDecelerating ||
        indexPath.row >= 8) {
        return;
    }
    // On the first appearance the rows follow the cards above them.
    NSTimeInterval lead = MAX(0, _entranceStart + 0.3 - CACurrentMediaTime());
    [(WQMAppRowCell *)cell playEntranceWithDelay:lead + MIN(indexPath.row, 7) * 0.04];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_visibleApps.count) return;
    [self dismissSearchKeyboard];
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [self presentActionsForApp:app];
}

- (void)presentActionsForApp:(WQMAppModel *)app
{
    [self dismissSearchKeyboard];
    [self installSheetBlur];
    WQMAppActionsViewController *actions = [[WQMAppActionsViewController alloc] initWithApp:app];
    actions.growth = app.bundleIdentifier.length ? _growthByApp[app.bundleIdentifier].longLongValue : 0;
    actions.systemApp = WQMAppModelIsSystem(app);
    __weak typeof(self) weakSelf = self;
    actions.willDismissHandler = ^(id<UIViewControllerTransitionCoordinator> coordinator) {
        [weakSelf hideSheetBlurAlongside:coordinator];
    };
    actions.overviewHandler = ^(NSInteger route) {
        [weakSelf handleOverviewRoute:(WQMAppPanelRoute)route forApp:app];
    };
    actions.actionHandler = ^(WQMAppAction action) {
        if (action == WQMAppActionClearData) {
            [WQMExtraTools confirmClearDataForApp:app presenter:self completion:nil];
            return;
        }
        if (action == WQMAppActionRefresh) { [self refreshApp:app]; return; }
        if (action == WQMAppActionCopyBundleID) {
            if (!app.bundleIdentifier.length) return;
            UIPasteboard.generalPasteboard.string = app.bundleIdentifier;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            return;
        }
        if (action == WQMAppActionRestore) {
            [self openRestoreWorkbenchForApp:app];
            return;
        }
        if (action == WQMAppActionInspectSpace) {
            [self showSpaceLensForApp:app];
            return;
        }
        if (action == WQMAppActionCustomBackup) {
            WQMBackupSelectionViewController *picker = [[WQMBackupSelectionViewController alloc] initWithApp:app completion:^(WQMBackupScopeDescriptor *selection) {
                [weakSelf confirmBackupForApp:app scope:selection];
            }];
            [self.navigationController pushViewController:picker animated:YES];
            return;
        }
        WQMBackupScopeDescriptor *descriptor =
            [WQMBackupScopeDescriptor descriptorForScope:WQMBackupScopeQuick];
        if (descriptor) [self confirmBackupForApp:app scope:descriptor];
    };
    [self presentViewController:actions animated:YES completion:^{
        actions.presentationController.delegate = self;
    }];
    [self showSheetBlurAlongside:actions.transitionCoordinator];
}


- (void)showStorageChanges
{
    [self.navigationController pushViewController:[[WQMStorageChangesViewController alloc] initWithApps:_apps] animated:YES];
}

/// "全部" beside the Tools title: every tool on its own page.
- (void)showAllTools
{
    __weak typeof(self) weakSelf = self;
    NSString *grown = _growthApp && _growthAmount > 0 ? (_growthApp.displayName ?: _growthApp.bundleIdentifier) : nil;
    WQMToolsViewController *tools = [[WQMToolsViewController alloc] initWithChange:_appDataDelta
                                                                           samples:_totalSamples ?: @[]
                                                                        growthName:grown
                                                                      growthAmount:_growthAmount
                                                                       backupCount:_backupCount
                                                                           handler:^(WQMTool tool) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        switch (tool) {
            case WQMToolRecentGrowth: [self openRecentGrowth]; break;
            case WQMToolStorageChanges: [self showStorageChanges]; break;
            case WQMToolLargeFiles: [self showFileAudit]; break;
            case WQMToolSearchFiles: [self showGlobalSearch]; break;
            case WQMToolBatchBackup: [self showBackupQueue]; break;
            case WQMToolSharedData: [self showContainers]; break;
        }
    }];
    [self.navigationController pushViewController:tools animated:YES];
}

- (void)showBackupQueue
{
    if (!_batchController) _batchController = [[WQMBackupQueueViewController alloc] initWithApps:_apps];
    else [_batchController updateApps:_apps];
    [self.navigationController pushViewController:_batchController animated:YES];
}

- (void)showFileAudit
{
    [self.navigationController pushViewController:[[WQMFileAuditViewController alloc] initWithApps:_apps] animated:YES];
}

- (void)showGlobalSearch
{
    [self.navigationController pushViewController:[[WQMGlobalFileSearchViewController alloc] initWithApps:_apps] animated:YES];
}

- (void)showSystemGroup
{
    [self.navigationController pushViewController:[[WQMSystemGroupViewController alloc] initSystemGroup] animated:YES];
}

- (void)showFavorites
{
    [self.navigationController pushViewController:[WQMFavoritesViewController new] animated:YES];
}

- (void)refreshApp:(WQMAppModel *)app
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"APP_REFRESH_ONE", @"刷新这个 App") status:app.displayName cancelHandler:^{ [cancellation cancel]; }]) return;
    [[WQMAppScanner new] refreshApp:app cancellation:cancellation completion:^(WQMAppModel *updated) {
        [WQMLongOperationBanner.shared hide];
        if (!updated) return;
        NSMutableArray *apps = [self->_apps mutableCopy];
        NSUInteger index = [apps indexOfObjectPassingTest:^BOOL(WQMAppModel *item, NSUInteger idx, BOOL *stop) { return [item.containerPath isEqual:app.containerPath]; }];
        if (index == NSNotFound) return;
        apps[index] = updated; self->_apps = apps;
        [self rebuildVisibleApps]; [self updateSummary]; [self reloadAppListForDataChange];
        WQMAppScanResult *result = [WQMAppScanResult new]; result.apps = apps;
        for (WQMAppModel *item in apps) if (!item.sizeKnown || !item.identityKnown || !item.accessAvailable) result.limitedCount++;
        dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result recordHistory:NO]; });
    }];
}

- (void)showContainers
{
    [self.navigationController pushViewController:[[WQMContainersViewController alloc] init] animated:YES];
}

- (void)showSpaceLensForApp:(WQMAppModel *)app
{
    if (!app.containerPath.length) return;
    WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc] initWithApp:app];
    if (self.navigationController) {
        [self.navigationController pushViewController:lens animated:YES];
        return;
    }
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:lens];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)installSheetBlur
{
    if (self.sheetBlurView) return;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.userInteractionEnabled = NO;
    blur.accessibilityIdentifier = @"apps.sheet-blur";
    blur.alpha = 0;
    UIView *host = self.navigationController.view ?: self.view;
    [host addSubview:blur];
    [NSLayoutConstraint activateConstraints:@[
        [blur.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [blur.topAnchor constraintEqualToAnchor:host.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
    ]];
    self.sheetBlurView = blur;
}

/// The blur comes in with the sheet, on the sheet's own curve.
- (void)showSheetBlurAlongside:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    BOOL queued = coordinator && !WQMTheme.shouldReduceMotion &&
        [coordinator animateAlongsideTransitionInView:blur.superview
                                            animation:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            blur.alpha = 0.55;
        } completion:nil];
    if (!queued) [UIView animateWithDuration:0.28 animations:^{ blur.alpha = 0.55; }];
}

/// The blur leaves with the sheet. A swipe that is taken back keeps it.
- (void)hideSheetBlurAlongside:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    __weak typeof(self) weakSelf = self;
    BOOL queued = coordinator && !WQMTheme.shouldReduceMotion &&
        [coordinator animateAlongsideTransitionInView:blur.superview
                                            animation:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            blur.alpha = 0;
        } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            if (context.isCancelled) {
                blur.alpha = 0.55;
                return;
            }
            if (weakSelf.sheetBlurView == blur) weakSelf.sheetBlurView = nil;
            [blur removeFromSuperview];
        }];
    if (!queued) [self removeSheetBlur];
}

- (void)removeSheetBlur
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    self.sheetBlurView = nil;
    [UIView animateWithDuration:0.22 animations:^{ blur.alpha = 0; } completion:^(__unused BOOL finished) {
        [blur removeFromSuperview];
    }];
}

- (void)presentationControllerWillDismiss:(UIPresentationController *)presentationController
{
    [self hideSheetBlurAlongside:presentationController.presentedViewController.transitionCoordinator];
}
- (void)presentationControllerDidDismiss:(__unused UIPresentationController *)presentationController
{
    [self removeSheetBlur];
}

- (UIViewController *)restorePreviewForImportedBackup:(WQMBackupRecord *)backup
{
    [self loadViewIfNeeded];
    WQMAppModel *target = nil;
    for (WQMAppModel *app in _apps) {
        if (![app.bundleIdentifier isEqualToString:backup.bundleIdentifier] || !app.identityKnown || !app.accessAvailable) continue;
        if (target && ![target.containerPath isEqualToString:app.containerPath]) {
            target = nil;
            break;
        }
        target = app;
    }
    if (!target) return [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:nil restore:nil];
    WQMAppModel *snapshot = [target snapshotCopy];
    __weak typeof(self) weakSelf = self;
    return [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:snapshot
        restore:^(WQMBackupRecord *selected) {
            [weakSelf beginRestoreConfirmationForBackup:selected app:snapshot];
        }];
}

- (void)openRestoreWorkbenchForApp:(WQMAppModel *)app
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"RESTORE_LOADING_TITLE", @"正在读取备份")
                                                     status:nil cancelHandler:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *matching = [[WQMBackupStore allBackups]
            filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(WQMBackupRecord *backup, NSDictionary *__unused bindings) {
                return [backup.bundleIdentifier isEqualToString:app.bundleIdentifier];
            }]];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (self.navigationController.topViewController != self || !self.viewIfLoaded.window) return;
                __weak typeof(self) weakSelf = self;
                WQMRestoreWorkbenchViewController *workbench = [[WQMRestoreWorkbenchViewController alloc]
                    initWithBackups:matching targetApp:app restore:^(WQMBackupRecord *backup) {
                    [weakSelf beginRestoreConfirmationForBackup:backup app:app];
                }];
                [self.navigationController pushViewController:workbench animated:YES];
            }];
        });
    });
}

- (void)beginRestoreConfirmationForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    // 确认流程与备份页共用同一个 presenter，避免两个入口的文案和顺序漂移。
    _restorePresenter = [[WQMRestoreConfirmationPresenter alloc]
        initWithNavigationController:self.navigationController];
    __weak typeof(self) weakSelf = self;
    [_restorePresenter beginForBackup:backup app:app completion:^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !restored) return;
        // 只有这个 App 的容器变了，不重扫整台设备。
        [self refreshAppsInPlace:@[app]];
    }];
}

- (void)confirmBackupForApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    // Closing the app, starting the backup, progress and the result, in one sheet.
    WQMBackupFlowViewController *flow = [[WQMBackupFlowViewController alloc] initWithApp:app scope:scope];
    __weak typeof(self) weakSelf = self;
    flow.finishHandler = ^(WQMBackupRecord *backup) {
        if (backup) [weakSelf refreshBackupSummary];
    };
    flow.viewBackupHandler = ^(WQMBackupRecord *backup) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.navigationController pushViewController:
            [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:app restore:^(WQMBackupRecord *selected) {
                [self beginRestoreConfirmationForBackup:selected app:app];
            }] animated:YES];
    };
    [WQMAlertPresenter presentViewController:flow animated:YES completion:nil];
}

@end

