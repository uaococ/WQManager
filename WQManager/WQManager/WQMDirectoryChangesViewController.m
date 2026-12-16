#import "WQMDirectoryChangesViewController.h"
#import <math.h>
#import "WQAccess.h"
#import "WQMAppModel.h"
#import "WQMDirectorySnapshot.h"
#import "WQMFileCatalog.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMContainerAccess.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQMFileAccessMark.h"
#import "WQMCardListCell.h"

/// How many folders the current-usage section lists. Beyond that the list stops
/// being a summary and starts being a space lens with extra steps.
static const NSUInteger kWQMUsageRowLimit = 8;
/// Folder names shown flattened from Library, so the summary answers "where did
/// the space go" instead of stopping at one opaque "Library" row.
static NSString *const kWQMLibraryFolderName = @"Library";

@interface WQMDirectoryChangesViewController ()
@property (nonatomic, strong) WQMAppModel *app;
@property (nonatomic, copy) NSArray<WQMDirectorySnapshot *> *snapshots;
@property (nonatomic, strong, nullable) NSDate *baselineDate;
@property (nonatomic, strong, nullable) WQMDirectorySnapshot *baseline;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *comparison;
@property (nonatomic, copy) NSArray<NSDictionary *> *directoryRows;
@property (nonatomic, copy) NSArray<NSDictionary *> *fileRows;
@property (nonatomic, copy) NSArray<NSDictionary *> *usageRows;
@property (nonatomic) BOOL usageLoaded;
@property (nonatomic) WQMeasureResult usageResult;
@property (nonatomic) unsigned long long usageTotalBytes;
@property (nonatomic) BOOL usageTotalPartial;
@property (nonatomic) BOOL busy;
@property (nonatomic) CGFloat lastHeaderWidth;
@property (nonatomic, strong, nullable) WQMFileCatalogCancellation *cancellation;
@property (nonatomic, strong, nullable) WQScanCancellation *usageCancellation;
@property (nonatomic, strong) dispatch_queue_t usageQueue;
@end

@implementation WQMDirectoryChangesViewController

- (instancetype)initWithApp:(WQMAppModel *)app
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _app = app;
        _usageQueue = dispatch_queue_create("com.wqmanager.directoryusage", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"DIR_USAGE_TITLE", @"目录占用");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"directory.snapshot.table";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;
    WQMCardListTableConfigure(self.tableView);
    [self.tableView registerClass:WQMCardListCell.class forCellReuseIdentifier:@"directory"];
    self.tableView.contentInset = UIEdgeInsetsMake(4, 0, 82, 0);
    self.tableView.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, 82, 0);
    UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
    [WQMTheme styleRefreshControl:refresh];
    [refresh addTarget:self action:@selector(refreshPulled) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;
    [self reloadSnapshots];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) {
        [self.cancellation cancel];
        [self.usageCancellation cancel];
    }
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width > 0 && fabs(width - self.lastHeaderWidth) > 0.5) {
        self.lastHeaderWidth = width;
        [self updateHeader];
    }
}

- (void)dealloc
{
    [_cancellation cancel];
    [_usageCancellation cancel];
}

- (void)refreshPulled
{
    [self reloadSnapshots];
}

- (void)reloadSnapshots
{
    self.busy = YES;
    [self measureUsage];
    NSString *bundleID = self.app.bundleIdentifier;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMDirectorySnapshot *> *stored = [[WQMDirectorySnapshotStore snapshotsForBundleIdentifier:bundleID]
            reverseObjectEnumerator].allObjects;
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.busy = NO;
            [weakSelf showSnapshots:stored];
            [weakSelf.refreshControl endRefreshing];
        });
    });
}

#pragma mark - Current usage

/// Measures what the container holds right now, so the page answers "where is
/// the space" before it asks the user to record anything. Library is expanded
/// one level because "Library" alone hides every folder people actually look for.
- (void)measureUsage
{
    [self.usageCancellation cancel];
    self.usageCancellation = nil;
    self.usageLoaded = NO;
    self.usageRows = @[];
    self.usageResult = WQMeasureResultKnown;
    self.usageTotalBytes = 0;
    self.usageTotalPartial = NO;
    [self.tableView reloadData];
    [self updateHeader];

    NSString *root = self.app.containerPath;
    if (root.length == 0) {
        self.usageLoaded = YES;
        self.usageResult = WQMeasureResultMissing;
        [self.tableView reloadData];
        [self updateHeader];
        return;
    }
    WQScanCancellation *token = [WQScanCancellation new];
    self.usageCancellation = token;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.usageQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) return;
        WQMeasureBudget budget = {0, 20.0};
        WQMeasureResult result = WQMeasureResultMissing;
        NSArray<NSDictionary<NSString *, id> *> *children = wq_measure_children(root, token, budget, &result);
        if (token.isCancelled) {
            return;
        }
        // Borrow the container grant while judging access below, as the
        // other lists do; without it rows would be marked on a guess.
        BOOL borrowed = wq_grant_acquire(root);
        NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
        unsigned long long total = 0;
        BOOL partial = NO;
        NSDictionary<NSString *, id> *library = nil;
        for (NSDictionary<NSString *, id> *child in children) {
            if (![child isKindOfClass:[NSDictionary class]]) continue;
            BOOL isDirectory = [child[WQChildIsDirectoryKey] boolValue];
            unsigned long long bytes = [child[WQChildBytesKey] unsignedLongLongValue];
            // Root-level files count toward the total but are not rows, so the
            // headline number matches the container, not just its folders.
            total += bytes;
            if (!isDirectory) continue;
            if ([child[WQChildLimitedKey] boolValue]) partial = YES;
            NSString *name = [child[WQChildNameKey] isKindOfClass:[NSString class]] ? child[WQChildNameKey] : @"";
            if ([name isEqualToString:kWQMLibraryFolderName]) {
                library = child;
                continue;
            }
            [rows addObject:@{@"Path": name, @"Bytes": @(bytes),
                              @"NoAccess": @(borrowed && WQMPathHasNoAccess(
                                  [root stringByAppendingPathComponent:name], YES)),
                              @"Limited": @([child[WQChildLimitedKey] boolValue])}];
        }
        if (library) {
            NSString *libraryPath = [root stringByAppendingPathComponent:kWQMLibraryFolderName];
            WQMeasureBudget libraryBudget = {0, 10.0};
            WQMeasureResult libraryResult = WQMeasureResultMissing;
            NSArray<NSDictionary<NSString *, id> *> *libraryChildren =
                wq_measure_children(libraryPath, token, libraryBudget, &libraryResult);
            if (token.isCancelled) {
                if (borrowed) wq_grant_release(root);
                return;
            }
            BOOL flattened = NO;
            for (NSDictionary<NSString *, id> *child in libraryChildren) {
                if (![child isKindOfClass:[NSDictionary class]]) continue;
                if (![child[WQChildIsDirectoryKey] boolValue]) continue;
                NSString *name = [child[WQChildNameKey] isKindOfClass:[NSString class]] ? child[WQChildNameKey] : @"";
                if (name.length == 0) continue;
                NSString *relative = [kWQMLibraryFolderName stringByAppendingPathComponent:name];
                [rows addObject:@{@"Path": relative,
                                  @"Bytes": @([child[WQChildBytesKey] unsignedLongLongValue]),
                                  @"NoAccess": @(borrowed && WQMPathHasNoAccess(
                                      [root stringByAppendingPathComponent:relative], YES)),
                                  @"Limited": @([child[WQChildLimitedKey] boolValue])}];
                flattened = YES;
            }
            if (!flattened) {
                [rows addObject:@{@"Path": kWQMLibraryFolderName,
                                  @"Bytes": @([library[WQChildBytesKey] unsignedLongLongValue]),
                                  @"NoAccess": @(borrowed && WQMPathHasNoAccess(libraryPath, YES)),
                                  @"Limited": @([library[WQChildLimitedKey] boolValue])}];
            }
            if (libraryResult == WQMeasureResultLimited || libraryResult == WQMeasureResultBudgetExceeded) {
                partial = YES;
            }
        }
        if (borrowed) wq_grant_release(root);
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            unsigned long long left = [a[@"Bytes"] unsignedLongLongValue];
            unsigned long long right = [b[@"Bytes"] unsignedLongLongValue];
            if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"Path"] compare:b[@"Path"] options:NSCaseInsensitiveSearch];
        }];
        if (rows.count > kWQMUsageRowLimit) {
            [rows removeObjectsInRange:NSMakeRange(kWQMUsageRowLimit, rows.count - kWQMUsageRowLimit)];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.usageCancellation != token) return;
            self.usageCancellation = nil;
            self.usageLoaded = YES;
            self.usageResult = result;
            self.usageRows = rows;
            self.usageTotalBytes = total;
            self.usageTotalPartial = partial || result == WQMeasureResultLimited ||
                result == WQMeasureResultBudgetExceeded;
            [self.tableView reloadData];
            [self updateHeader];
        });
    });
}

#pragma mark - Snapshots

- (void)showSnapshots:(NSArray<WQMDirectorySnapshot *> *)snapshots
{
    self.snapshots = snapshots;
    [self updateComparison];
    [self updateCaptureItem];
}

- (BOOL)matchesCurrentContainer:(WQMDirectorySnapshot *)snapshot
{
    return self.app.identityKnown && snapshot.containerDevice == self.app.containerDevice &&
        snapshot.containerInode == self.app.containerInode;
}

- (NSUInteger)currentContainerRecordCount
{
    NSUInteger count = 0;
    for (WQMDirectorySnapshot *snapshot in self.snapshots) {
        if ([self matchesCurrentContainer:snapshot]) count++;
    }
    return count;
}

- (BOOL)canUseBaseline:(WQMDirectorySnapshot *)candidate
{
    WQMDirectorySnapshot *latest = self.snapshots.firstObject;
    return latest != candidate && [self matchesCurrentContainer:latest] && [self matchesCurrentContainer:candidate];
}

- (void)updateComparison
{
    self.comparison = nil;
    WQMDirectorySnapshot *baseline = nil;
    for (WQMDirectorySnapshot *candidate in self.snapshots) {
        if (![self canUseBaseline:candidate]) continue;
        if (!baseline) baseline = candidate;
        if (self.baselineDate && [candidate.capturedAt isEqualToDate:self.baselineDate]) {
            baseline = candidate;
            break;
        }
    }
    if (self.baselineDate && ![baseline.capturedAt isEqualToDate:self.baselineDate]) self.baselineDate = nil;
    self.baseline = baseline;
    if (baseline) self.comparison = [WQMDirectorySnapshot compareOlder:baseline newer:self.snapshots.firstObject];
    NSMutableArray<NSDictionary *> *directories = [NSMutableArray array];
    for (NSDictionary *row in self.comparison[@"Directories"]) {
        if ([row isKindOfClass:[NSDictionary class]]) {
            [directories addObject:row];
        }
    }
    self.directoryRows = directories;

    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    for (NSString *kind in @[@"Added", @"Removed", @"Resized"]) {
        for (NSDictionary *row in self.comparison[kind]) {
            if (![row isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSMutableDictionary *tagged = [row mutableCopy];
            tagged[@"Kind"] = kind;
            [files addObject:tagged];
        }
    }
    [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        unsigned long long left = MAX([a[@"Before"] unsignedLongLongValue], [a[@"After"] unsignedLongLongValue]);
        unsigned long long right = MAX([b[@"Before"] unsignedLongLongValue], [b[@"After"] unsignedLongLongValue]);
        if (left != right) {
            return left > right ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a[@"Path"] compare:b[@"Path"]];
    }];
    self.fileRows = files;
    [self.tableView reloadData];
    [self updateHeader];
}

- (void)updateHeader
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSString *changeLine = nil;
    if (self.comparison) {
        long long delta = [self.comparison[@"TotalDelta"] longLongValue];
        NSString *change = delta == 0 ? @"0 B" : [NSString stringWithFormat:@"%@%@",
            delta < 0 ? @"−" : @"+", WQMFormatBytes((unsigned long long)llabs(delta))];
        NSString *format = [self.comparison[@"DirectoriesComplete"] boolValue]
            ? WQML(@"DIR_TOTAL_SUMMARY", @"合计 %@ → %@ · %@ · %lu 个目录变化")
            : WQML(@"DIR_TOTAL_PARTIAL_SUMMARY", @"合计 %@ → %@ · %@ · 已确认 %lu 个目录有变化");
        changeLine = [NSString stringWithFormat:format,
                      WQMFormatBytes([self.comparison[@"TotalBefore"] unsignedLongLongValue]),
                      WQMFormatBytes([self.comparison[@"TotalAfter"] unsignedLongLongValue]),
                      change,
                      (unsigned long)[self.comparison[@"DirectoryChangeCount"] unsignedIntegerValue]];
    }
    NSString *usageLine = nil;
    if (self.usageLoaded) {
        NSString *total = self.usageTotalPartial
            ? [NSString stringWithFormat:WQML(@"APP_TOTAL_PARTIAL_FORMAT", @"≥ %@"),
                                          WQMFormatBytes(self.usageTotalBytes)]
            : WQMFormatBytes(self.usageTotalBytes);
        usageLine = [NSString stringWithFormat:WQML(@"DIR_USAGE_SUMMARY", @"当前合计 %@"), total];
    }
    NSString *nextStep = nil;
    if (self.comparison) {
        // Change first: the comparison is the reason this page was opened.
        [lines addObject:changeLine];
        if (usageLine) [lines addObject:usageLine];
    } else if (self.snapshots == nil) {
        nextStep = WQML(@"DIR_SNAPSHOT_LOADING", @"正在读取历史记录…");
    } else if ([self currentContainerRecordCount] == 0 && self.snapshots.count) {
        nextStep = WQML(@"DIR_NO_RESULT", @"历史记录来自旧容器。在当前容器记录两次后即可对比。");
    } else if ([self currentContainerRecordCount] == 1) {
        nextStep = WQML(@"DIR_SNAPSHOT_SINGLE", @"当前容器已有 1 次记录，再记录一次即可对比。");
    } else if ([self currentContainerRecordCount] > 1) {
        // Two records exist yet no comparison: one of them was incomplete, so
        // saying "record once more" would be misleading.
        nextStep = WQML(@"DIR_SNAPSHOT_NEED_COMPLETE", @"已有记录不完整，无法对比。等这次目录读取完整后再记一次。");
    } else {
        nextStep = WQML(@"DIR_NO_SNAPSHOT", @"现在记一次，用一会儿 App 再记一次，就能看出哪些文件夹变大了。");
    }
    if (!self.comparison) {
        if (usageLine) [lines addObject:usageLine];
        if (nextStep) [lines addObject:nextStep];
    }
    NSString *text = [lines componentsJoinedByString:@"\n"];
    CGFloat width = MAX(self.view.bounds.size.width, self.tableView.bounds.size.width) - 32;
    UILabel *label = [[UILabel alloc] init];
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.textColor = WQMTheme.textSecondaryColor;
    label.accessibilityIdentifier = @"directory.snapshot.summary";
    label.text = text;
    CGSize size = [label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    label.frame = CGRectMake(16, 12, width, size.height);
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width + 32, size.height + 24)];
    [header addSubview:label];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.tableView.tableHeaderView = header;
}

- (void)updateCaptureItem
{
    if (self.busy) {
        UIActivityIndicatorView *spinner =
            [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.accessibilityIdentifier = @"directory.snapshot.busy";
        [spinner startAnimating];
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];
        return;
    }
    // Records from a previous container cannot be compared, so they do not
    // count as "one record in hand": the label reflects what this container has.
    NSString *title = [self currentContainerRecordCount]
        ? WQML(@"DIR_SNAPSHOT_ACTION_UPDATE", @"再记一次")
        : WQML(@"DIR_SNAPSHOT_ACTION", @"记录快照");
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:title
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(captureSnapshot)];
    item.accessibilityIdentifier = @"directory.snapshot.capture";
    item.accessibilityHint = WQML(@"DIR_SNAPSHOT_ACTION_NOTE", @"只记录相对路径、大小和修改时间");
    self.navigationItem.rightBarButtonItem = item;
}

- (void)captureSnapshot
{
    if (self.busy) {
        return;
    }
    if (!self.app.identityKnown) {
        [self showMessage:WQML(@"DIR_SNAPSHOT_UNKNOWN", @"容器身份未知，无法保证两次记录来自同一个 App。")
                    title:WQML(@"DIR_ALERT_TITLE", @"目录快照")];
        return;
    }
    if (!self.app.accessAvailable) {
        [self showMessage:WQML(@"DIR_SNAPSHOT_UNAVAILABLE", @"当前无法访问这个 App 的容器。")
                    title:WQML(@"DIR_ALERT_TITLE", @"目录快照")];
        return;
    }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"DIR_SNAPSHOT_BUSY", @"正在读取目录元数据…")
                                                  status:nil
                                            cancelHandler:^{ [cancellation cancel]; }]) {
        [self showMessage:WQML(@"DIR_SNAPSHOT_OPERATION_BUSY", @"有另一个操作正在进行，完成后再记录目录快照。")
                    title:WQML(@"DIR_ALERT_TITLE", @"目录快照")];
        return;
    }
    self.busy = YES;
    [self updateCaptureItem];

    WQMAppModel *app = self.app;
    self.cancellation = cancellation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int access = WQMOpenAppContainer(app);
        WQMDirectorySnapshot *snapshot = nil;
        if (access >= 0) {
            close(access);
            snapshot = [WQMDirectorySnapshot captureRoot:app.containerPath
                                        bundleIdentifier:app.bundleIdentifier
                                         containerDevice:app.containerDevice
                                          containerInode:app.containerInode
                                            cancellation:cancellation];
            wq_drop_grant(app.containerPath);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancellation != cancellation) {
                return;
            }
            self.busy = NO;
            self.cancellation = nil;
            [self finishCaptureWithSnapshot:snapshot cancelled:cancellation.isCancelled];
        });
    });
}

- (void)finishCaptureWithSnapshot:(WQMDirectorySnapshot *)snapshot cancelled:(BOOL)cancelled
{
    [WQMLongOperationBanner.shared hide];
    if (cancelled) {
        [self updateCaptureItem];
        return;
    }
    if (snapshot == nil || !snapshot.isComplete) {
        [self updateCaptureItem];
        [self showMessage:WQML(@"DIR_SNAPSHOT_INCOMPLETE", @"目录读取不完整（权限缺失、读取中断或条目超限），这次不保存。重新打开 App 后再试。")
                    title:WQML(@"DIR_ALERT_TITLE", @"目录快照")];
        return;
    }
    self.busy = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL saved = [WQMDirectorySnapshotStore saveSnapshot:snapshot];
        NSArray *stored = saved ? [[WQMDirectorySnapshotStore snapshotsForBundleIdentifier:snapshot.bundleIdentifier]
            reverseObjectEnumerator].allObjects : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishSavingSnapshots:stored]; });
    });
}

- (void)finishSavingSnapshots:(NSArray<WQMDirectorySnapshot *> *)snapshots
{
    self.busy = NO;
    if (!snapshots) {
        [self updateCaptureItem];
        [self showMessage:WQML(@"DIR_SNAPSHOT_FAILED", @"目录快照保存失败，请检查可用空间后重试。")
                    title:WQML(@"DIR_ALERT_TITLE", @"目录快照")];
        return;
    }
    [self showSnapshots:snapshots];
    [self measureUsage];
#if DEBUG
    [self mutateFixtureForUITestingIfRequested];
#endif
}

#if DEBUG
/// UI-test only: grow one fixture cache file after each record so a later
/// capture has a real folder delta to open in the file browser.
- (void)mutateFixtureForUITestingIfRequested
{
    NSDictionary<NSString *, NSString *> *environment = NSProcessInfo.processInfo.environment;
    NSString *fixtureRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainerFixture"];
    if (![environment[@"WQM_UI_FIXTURES"] boolValue] || ![environment[@"WQM_UI_DIRECTORY_MUTATE"] boolValue] ||
        ![self.app.containerPath isEqualToString:fixtureRoot]) {
        return;
    }
    NSString *path = [self.app.containerPath stringByAppendingPathComponent:@"Library/Caches/fixture-cache.bin"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (handle == nil) {
        return;
    }
    @try {
        [handle seekToEndOfFile];
        [handle writeData:[NSMutableData dataWithLength:4096]];
    } @catch (__unused NSException *exception) {
    } @finally {
        [handle closeFile];
    }
}
#endif

- (void)showMessage:(NSString *)message title:(NSString *)title
{
    if (!self.viewIfLoaded.window || self.navigationController.topViewController != self) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Table

/// Section map: 0 current usage, then (only with a comparison) folder changes
/// and file changes, then history. Actions live in the navigation bar only, so
/// no row ever duplicates the "record" button.
- (NSInteger)historySection
{
    return self.comparison ? 3 : 1;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    NSInteger sections = 1;
    if (self.comparison) sections += 2;
    if (self.snapshots.count) sections += 1;
    return sections;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) {
        return MAX((NSInteger)1, (NSInteger)self.usageRows.count);
    }
    if (section == self.historySection) {
        return (NSInteger)self.snapshots.count;
    }
    if (section == 1) {
        return MAX((NSInteger)1, (NSInteger)self.directoryRows.count);
    }
    return MAX((NSInteger)1, (NSInteger)self.fileRows.count);
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    if (section == 0) {
        return WQMCardSectionHeaderView(WQML(@"DIR_USAGE_SECTION", @"当前占用 · 按大小排序"));
    }
    if (section == self.historySection) {
        return WQMCardSectionHeaderView(WQML(@"DIR_SNAPSHOT_SECTION", @"历史记录"));
    }
    if (section == 1) {
        return WQMCardSectionHeaderView(WQML(@"DIR_SECTION_TITLE", @"目录变化 · 按体积差排序"));
    }
    return WQMCardSectionHeaderView(WQML(@"DIR_FILES_SECTION", @"文件增减"));
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    if (section == 0) {
        NSMutableArray<NSString *> *notes = [NSMutableArray array];
        if (self.usageRows.count && self.usageLoaded) {
            [notes addObject:WQML(@"DIR_USAGE_NOTE", @"文件夹体积是其中文件大小的合计。点一行进入文件浏览；它只说明空间去向，不代表可以清理。")];
        }
        if (self.usageRows.count >= kWQMUsageRowLimit) {
            [notes addObject:WQML(@"DIR_USAGE_CAPPED", @"只列出最大的 8 个文件夹，其余请进入文件浏览查看。")];
        }
        if (self.usageTotalPartial) {
            [notes addObject:WQML(@"DIR_USAGE_PARTIAL", @"部分文件夹读取不完整或测量超时，显示的大小可能偏小。")];
        }
        return WQMCardSectionFooterView(notes.count ? [notes componentsJoinedByString:@"\n"] : nil);
    }
    if (section == self.historySection) {
        return WQMCardSectionFooterView(WQML(@"DIR_SNAPSHOT_FOOTER", @"每个 App 保留最近 6 次手动记录。点一份旧记录，可设为对比基准。快照只保存相对路径、大小和修改时间。"));
    }
    if (section == 1) {
        NSString *note = WQML(@"DIR_COMPARE_NOTE", @"目录体积是目录下文件大小的合计。变化只说明空间去向，不是清理建议，也不等于可清理空间。");
        if (![self.comparison[@"DirectoriesComplete"] boolValue]) {
            return WQMCardSectionFooterView([NSString stringWithFormat:@"%@\n%@", WQML(@"DIR_DIRECTORIES_TRUNCATED", @"目录索引超出上限，仅显示前后数据都能确认的目录。合计仍涵盖完整扫描。"), note]);
        }
        return WQMCardSectionFooterView(note);
    }
    if (![self.comparison[@"FilesComplete"] boolValue]) {
        return WQMCardSectionFooterView(WQML(@"DIR_FILES_TRUNCATED", @"文件索引超出上限。仍可查看目录变化，无法逐项比较文件。"));
    }
    return WQMCardSectionFooterView([NSString stringWithFormat:WQML(@"DIR_FILE_COUNTS", @"新增 %lu · 移除 %lu · 调整 %lu"),
            (unsigned long)[self.comparison[@"AddedCount"] unsignedIntegerValue],
            (unsigned long)[self.comparison[@"RemovedCount"] unsignedIntegerValue],
            (unsigned long)[self.comparison[@"ResizedCount"] unsignedIntegerValue]]);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMCardListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"directory" forIndexPath:indexPath];
    // Long paths wrap in full instead of truncating; rows grow with them.
    NSString *title = nil, *subtitle = nil, *accessory = nil;
    UIImage *image = nil;
    UIView *trailing = nil;
    BOOL titleSecondary = NO;

    if (indexPath.section == 0) {
        if (!self.usageLoaded) {
            title = WQML(@"DIR_USAGE_LOADING", @"正在测量文件夹…");
            cell.accessibilityIdentifier = @"directory.usage.loading";
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            trailing = spinner;
        } else if (self.usageRows.count == 0) {
            if (self.app.containerPath.length == 0 || self.usageResult == WQMeasureResultMissing) {
                title = WQML(@"DIR_USAGE_UNAVAILABLE", @"当前无法访问这个 App 的容器，无法测量文件夹大小。");
            } else {
                title = WQML(@"DIR_USAGE_EMPTY", @"容器内没有可统计的文件夹。");
            }
            cell.accessibilityIdentifier = @"directory.usage.empty";
        } else {
            NSDictionary *row = self.usageRows[indexPath.row];
            BOOL noAccess = [row[@"NoAccess"] boolValue];
            title = row[@"Path"];
            NSString *size = WQMFormatBytes([row[@"Bytes"] unsignedLongLongValue]);
            subtitle = WQMSubtitleWithNoAccess([row[@"Limited"] boolValue]
                ? [NSString stringWithFormat:@"%@ · %@", size, WQML(@"DIR_USAGE_LIMITED", @"部分内容读取不完整")]
                : size, noAccess);
            if (noAccess) {
                image = WQMNoAccessLockImage();
                titleSecondary = YES;
            }
            accessory = @"chevron.right";
            cell.accessibilityIdentifier = [NSString stringWithFormat:@"directory.usage.row.%ld", (long)indexPath.row];
        }
    } else if (indexPath.section == self.historySection) {
        // The history section only exists when there is at least one record, so
        // no empty state is needed here.
        {
            WQMDirectorySnapshot *snapshot = self.snapshots[indexPath.row];
            title = WQMFormatDate(snapshot.capturedAt, NSDateFormatterMediumStyle, NSDateFormatterMediumStyle);
            subtitle = [NSString stringWithFormat:
                WQML(@"DIR_SNAPSHOT_ROW", @"%@ · %lu 个目录 · %lu 个文件"),
                WQMFormatBytes(snapshot.totalBytes),
                (unsigned long)snapshot.directoryCount,
                (unsigned long)snapshot.fileCount];
            NSString *role = nil;
            if (![self matchesCurrentContainer:snapshot]) {
                role = WQML(@"DIR_SNAPSHOT_OTHER_CONTAINER", @"旧容器");
            } else if (indexPath.row == 0) {
                role = WQML(@"DIR_SNAPSHOT_LATEST", @"最新记录");
            } else if ([self canUseBaseline:snapshot]) {
                if (snapshot == self.baseline) {
                    accessory = @"checkmark";
                    role = WQML(@"DIR_SNAPSHOT_BASELINE", @"对比基准");
                    cell.accessibilityTraits |= UIAccessibilityTraitSelected;
                }
            }
            if (role) subtitle = [NSString stringWithFormat:@"%@ · %@", role, subtitle];
            cell.accessibilityIdentifier = indexPath.row == 0 ? @"directory.snapshot.latest" :
                [NSString stringWithFormat:@"directory.snapshot.older.%ld", (long)indexPath.row];
        }
    } else if (indexPath.section == 1) {
        if (self.directoryRows.count == 0) {
            title = [self.comparison[@"DirectoriesComplete"] boolValue]
                ? WQML(@"DIR_EMPTY_CHANGES", @"两次记录之间没有目录体积或文件数变化")
                : WQML(@"DIR_PARTIAL_EMPTY", @"可比较的目录未发现变化");
        } else {
            NSDictionary *row = self.directoryRows[indexPath.row];
            NSString *path = row[@"Path"];
            title = path.length ? path : WQML(@"DIR_ROOT", @"全部目录");
            subtitle = [NSString stringWithFormat:
                WQML(@"DIR_DIRECTORY_DETAIL", @"%@ → %@（%@）· %lu → %lu 个文件"),
                WQMFormatBytes([row[@"Before"] unsignedLongLongValue]),
                WQMFormatBytes([row[@"After"] unsignedLongLongValue]),
                [self signedBytes:[row[@"Delta"] longLongValue]],
                (unsigned long)[row[@"FilesBefore"] unsignedIntegerValue],
                (unsigned long)[row[@"FilesAfter"] unsignedIntegerValue]];
            if ([row[@"ExistsAfter"] boolValue]) {
                accessory = @"chevron.right";
            }
        }
    } else {
        if (self.fileRows.count == 0) {
            title = [self.comparison[@"FilesComplete"] boolValue]
                ? WQML(@"DIR_FILES_EMPTY", @"没有文件增减")
                : WQML(@"DIR_FILES_TRUNCATED", @"文件索引超出上限。仍可查看目录变化，无法逐项比较文件。");
        } else {
            NSDictionary *row = self.fileRows[indexPath.row];
            title = row[@"Path"];
            NSString *kind = row[@"Kind"];
            if ([kind isEqual:@"Added"]) {
                subtitle = [NSString stringWithFormat:WQML(@"DIR_FILE_ADDED", @"新增 · %@"),
                                         WQMFormatBytes([row[@"After"] unsignedLongLongValue])];
            } else if ([kind isEqual:@"Removed"]) {
                subtitle = [NSString stringWithFormat:WQML(@"DIR_FILE_REMOVED", @"移除 · %@"),
                                         WQMFormatBytes([row[@"Before"] unsignedLongLongValue])];
            } else {
                unsigned long long before = [row[@"Before"] unsignedLongLongValue];
                unsigned long long after = [row[@"After"] unsignedLongLongValue];
                long long delta = after >= before ? (long long)(after - before) : -(long long)(before - after);
                subtitle = [NSString stringWithFormat:
                    WQML(@"DIR_FILE_RESIZED", @"%@ → %@（%@）"),
                    WQMFormatBytes(before), WQMFormatBytes(after), [self signedBytes:delta]];
            }
            accessory = @"chevron.right";
        }
    }
    [cell configureTitle:title subtitle:subtitle image:image];
    if (accessory) [cell setAccessorySymbol:accessory];
    if (trailing) [cell setTrailingView:trailing];
    if (titleSecondary) cell.titleLabel.textColor = WQMTheme.textSecondaryColor;
    cell.iconView.tintColor = WQMTheme.textSecondaryColor;
    return cell;
}

- (NSString *)signedBytes:(long long)bytes
{
    if (bytes == 0) {
        return @"0 B";
    }
    return [NSString stringWithFormat:@"%@%@", bytes < 0 ? @"−" : @"+",
            WQMFormatBytes((unsigned long long)llabs(bytes))];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (!self.usageLoaded || self.usageRows.count == 0) return;
        NSString *relative = self.usageRows[indexPath.row][@"Path"];
        WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc] initWithApp:self.app
                                                                              relativePath:relative];
        [self.navigationController pushViewController:lens animated:YES];
        return;
    }
    if (indexPath.section == self.historySection) {
        if (self.busy || self.snapshots.count == 0 || indexPath.row == 0) return;
        WQMDirectorySnapshot *snapshot = self.snapshots[indexPath.row];
        if ([self canUseBaseline:snapshot]) {
            self.baselineDate = snapshot.capturedAt;
            [self updateComparison];
        }
        return;
    }
    NSString *path = nil;
    if (indexPath.section == 1) {
        if (self.directoryRows.count == 0) {
            return;
        }
        NSDictionary *row = self.directoryRows[indexPath.row];
        if (![row[@"ExistsAfter"] boolValue]) return;
        path = row[@"Path"];
    } else {
        if (self.fileRows.count == 0) {
            return;
        }
        path = [self.fileRows[indexPath.row][@"Path"] stringByDeletingLastPathComponent];
    }
    WQMSpaceLensViewController *lens = path.length
        ? [[WQMSpaceLensViewController alloc] initWithApp:self.app relativePath:path]
        : [[WQMSpaceLensViewController alloc] initWithApp:self.app];
    [self.navigationController pushViewController:lens animated:YES];
}
@end
