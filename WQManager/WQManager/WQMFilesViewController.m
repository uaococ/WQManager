#import "WQMFilesViewController.h"
#import "WQMFileCatalog.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQMLongOperationBanner.h"
#import "WQMCardListCell.h"

@interface WQMFilesViewController () <UISearchResultsUpdating>
@end
@implementation WQMFilesViewController {
    WQMBackupRecord *_backup, *_older;
    WQMFileCatalogCancellation *_cancellation;
    NSArray<NSDictionary *> *_changes, *_visibleChanges;
    NSString *_status;
    BOOL _exact, _loading;
    UISearchController *_search;
    NSUInteger _generation, _queryGeneration;
    dispatch_queue_t _searchQueue;
}
- (instancetype)initComparingOlder:(WQMBackupRecord *)older newer:(WQMBackupRecord *)newer
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _older = older;
        _backup = newer;
    }
    return self;
}
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"BACKUP_COMPARE", @"备份对比");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 80;
    WQMCardListTableConfigure(self.tableView);
    [self.tableView registerClass:WQMCardListCell.class forCellReuseIdentifier:@"file"];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"files.table";
    _searchQueue = dispatch_queue_create("mumu.wqmanager.search", DISPATCH_QUEUE_SERIAL);
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.searchBar.placeholder = WQML(@"FILE_SEARCH_PLACEHOLDER", @"搜索文件名或相对路径");
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQML(@"FILE_COMPARE_EXACT", @"内容校验") style:UIBarButtonItemStylePlain target:self action:@selector(options)];
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(reloadFiles) forControlEvents:UIControlEventValueChanged];
    [self reloadFiles];
}
- (void)dealloc
{
    [_cancellation cancel];
}

- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; if (self.isMovingFromParentViewController) { [_cancellation cancel]; _queryGeneration++; } }
- (void)reloadFiles
{
    if (_loading) { [self.refreshControl endRefreshing]; return; }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"FILE_SCANNING", @"正在读取文件索引…") status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        _status = WQML(@"FILE_OPERATION_BUSY", @"请等待当前操作完成后下拉刷新。");
        [self.refreshControl endRefreshing]; [self.tableView reloadData]; return;
    }
    _cancellation = cancellation;
    NSUInteger generation = ++_generation;
    _loading = YES;
    _status = WQML(@"FILE_SCANNING", @"正在读取文件索引…");
    [self.tableView reloadData];
    WQMBackupRecord *backup = _backup, *older = _older;
    BOOL exact = _exact;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *root = backup.path;
        WQMBackupRecord *fresh = [WQMBackupRecord recordAtPath:root error:nil];
        BOOL valid = fresh && [fresh.manifestFingerprint isEqual:backup.manifestFingerprint];
        WQMFileCatalog *catalog = valid ? [WQMFileCatalog scanRoot:root cancellation:cancellation] : nil;
        NSArray *changes = nil;
        if (catalog) {
            WQMBackupRecord *freshOlder = [WQMBackupRecord recordAtPath:older.path error:nil];
            if (freshOlder && [freshOlder.manifestFingerprint isEqual:older.manifestFingerprint]) {
                WQMFileCatalog *before = [WQMFileCatalog scanRoot:older.path cancellation:cancellation];
                changes = [WQMFileCatalog compareOlder:before newer:catalog exact:exact cancellation:cancellation];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            self->_loading = NO;
            if (cancellation.cancelled) {
                self->_status = WQML(@"FILE_SCAN_CANCELLED", @"已取消，可下拉刷新重试。");
                [self.refreshControl endRefreshing]; [self.tableView reloadData]; return;
            }
            self->_changes = changes;
            self->_status = !catalog ? WQML(@"FILE_SCAN_FAILED", @"目录已变化或访问受限，请刷新应用列表后重试。") :
                !changes ? WQML(@"FILE_COMPARE_INCOMPLETE", @"对比未完成：目录过大、文件变化或读取受限。未生成完整差异结论。") :
                !catalog.complete ? WQML(@"FILE_SCAN_PARTIAL", @"部分结果：达到扫描上限或部分目录读取受限。") :
                exact ? WQML(@"FILE_COMPARE_EXACT_DONE", @"按文件内容比较；新增、删除方向以较新的备份为准。") :
                        WQML(@"FILE_COMPARE_METADATA", @"按路径、大小和修改时间比较；点击内容校验可检查同大小文件。");
            [self applyQuery];
            [self.refreshControl endRefreshing];
        });
    });
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController { [self applyQuery]; }
- (void)applyQuery
{
    NSUInteger generation = ++_queryGeneration;
    NSString *query = [_search.searchBar.text copy] ?: @"";
    NSArray *changes = _changes;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_queryGeneration) return;
        dispatch_async(self->_searchQueue, ^{
            NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *row, NSDictionary *bindings) {
                return !query.length || [row[@"Path"] rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
            }];
            NSArray *rows = [changes filteredArrayUsingPredicate:predicate];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_queryGeneration) return;
                self->_visibleChanges = rows;
                [self.tableView reloadData];
            });
        });
    });
}

- (void)options
{
    if (_loading) return;
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:WQML(@"FILE_COMPARE_EXACT", @"内容校验") message:WQML(@"FILE_COMPARE_EXACT_MESSAGE", @"将读取同大小文件的全部内容进行 SHA-256 对比，大备份可能耗时较长。返回上一页可取消。") preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:WQML(@"CONTINUE", @"继续") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { self->_exact = YES; [self reloadFiles]; }]];
    [self presentViewController:confirm animated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return MAX(1, _visibleChanges.count); }
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    return WQMCardSectionHeaderView([NSString stringWithFormat:@"%@ · %@ → %@", _backup.displayName,
        WQMFormatDate(_older.createdAt, NSDateFormatterShortStyle, NSDateFormatterShortStyle),
        WQMFormatDate(_backup.createdAt, NSDateFormatterShortStyle, NSDateFormatterShortStyle)]);
}
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    return WQMCardSectionFooterView([NSString stringWithFormat:@"%@\n%@", _status ?: @"", WQML(@"FILE_COMPARE_REGULAR_ONLY", @"比较普通文件；不包含空目录、符号链接和特殊文件。")]);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMCardListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"file" forIndexPath:indexPath];
    if (_visibleChanges.count) {
        NSDictionary *row = _visibleChanges[indexPath.row];
        NSString *kind = [row[@"Kind"] isEqual:@"added"] ? WQML(@"FILE_ADDED", @"新增") : [row[@"Kind"] isEqual:@"removed"] ? WQML(@"FILE_REMOVED", @"删除") : WQML(@"FILE_CHANGED", @"变化");
        [cell configureTitle:row[@"Path"]
                    subtitle:[NSString stringWithFormat:@"%@ · %@ → %@", kind, WQMFormatBytes([row[@"Before"] unsignedLongLongValue]), WQMFormatBytes([row[@"After"] unsignedLongLongValue])]
                       image:nil];
    } else {
        [cell configureTitle:_loading ? WQML(@"FILE_SCANNING", @"正在读取文件索引…") : WQML(@"FILE_NO_RESULTS", @"没有匹配的文件或差异")
                    subtitle:nil image:nil];
    }
    cell.titleLabel.textColor = WQMTheme.textPrimaryColor;
    cell.iconView.tintColor = WQMTheme.textSecondaryColor;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}
@end
