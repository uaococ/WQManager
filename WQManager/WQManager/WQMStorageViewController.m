#import "WQMStorageViewController.h"
#import "WQMStorageService.h"
#import "WQMTheme.h"
#import "WQMLanguageManager.h"
#import "WQMDataRefresh.h"
#import "WQMOperationStore.h"

static NSString *WQMStorageBytes(unsigned long long bytes)
{
    // The same sizes as everywhere else, in the app's language.
    return WQMFormatBytes(bytes);
}

@interface WQMStorageViewController ()

@property (nonatomic, strong, nullable) WQMStorageBreakdown *breakdown;
@property (nonatomic) BOOL computing;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL transitionFinished;
@property (nonatomic, strong, nullable) WQMStorageBreakdown *pendingBreakdown;
@property (nonatomic) NSUInteger pendingGeneration;
@property (nonatomic) BOOL hasPendingResult;

@end

@implementation WQMStorageViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"STORAGE_TITLE", @"存储占用");
    WQMSettingsApplyTransparentNavigationBarAppearance(self.navigationItem);
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    // First section carries a header; the shared distance is to it.
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 16);
    // 清理缓存、删除文件、恢复都会改变这里的统计数字，页面开着就直接重算。
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    if (!self.viewIfLoaded.window || self.computing) return;
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record]
        : [WQMDataRefreshPlan planForRecord:nil];
    if (!(plan.scope & WQMDataRefreshScopeStorage)) return;
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.transitionFinished = !animated;
    self.hasPendingResult = NO;
    self.pendingBreakdown = nil;
    [self refresh];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    self.transitionFinished = YES;
    if (!self.hasPendingResult) return;
    self.hasPendingResult = NO;
    if (self.pendingGeneration != self.generation) return;
    self.breakdown = self.pendingBreakdown;
    self.pendingBreakdown = nil;
    self.computing = NO;
    [self.tableView reloadData];
}

- (void)refresh
{
    self.generation += 1;
    NSUInteger generation = self.generation;
    self.computing = YES;
    [self.tableView reloadData];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMStorageBreakdown *breakdown = [WQMStorageService breakdown];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.generation != generation) return;
            if (!self.transitionFinished) {
                // Keep the result until the push transition ends; reloading
                // mid-transition re-lays-out the table and the card jumps.
                self.pendingBreakdown = breakdown;
                self.pendingGeneration = generation;
                self.hasPendingResult = YES;
                return;
            }
            self.breakdown = breakdown;
            self.computing = NO;
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return 5;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return WQML(@"STORAGE_SECTION_USAGE", @"当前占用");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return WQML(@"STORAGE_USAGE_FOOTER",
                @"备份列表只显示校验通过的备份；中断或校验失败的目录不会出现在列表里，但仍占用空间。");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *identifier = @"storage";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                             reuseIdentifier:identifier];
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    WQMSettingsStyleListContent(content);
    WQMSettingsApplyMinimumRowHeight(cell);
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.enabled = YES;

    WQMStorageBreakdown *breakdown = self.breakdown;
    NSString *placeholder = self.computing ? WQML(@"STORAGE_COMPUTING", @"正在计算…") : @"—";

    switch (indexPath.row) {
        case 0:
            content.text = WQML(@"STORAGE_BACKUPS", @"备份");
            content.secondaryText = breakdown
                ? [NSString stringWithFormat:@"%lu · %@",
                   (unsigned long)breakdown.backupCount,
                   WQMStorageBytes(breakdown.backupBytes)]
                : placeholder;
            content.image = [UIImage systemImageNamed:@"archivebox"];
            break;
        case 1:
            content.text = WQML(@"STORAGE_SAFETY", @"恢复前自动安全备份");
            content.secondaryText = breakdown
                ? [NSString stringWithFormat:@"%lu · %@",
                   (unsigned long)breakdown.safetyCount,
                   WQMStorageBytes(breakdown.safetyBytes)]
                : placeholder;
            content.image = [UIImage systemImageNamed:@"shield.lefthalf.filled"];
            break;
        case 2:
            content.text = WQML(@"STORAGE_INVALID", @"无效或中断的备份");
            content.secondaryText = breakdown
                ? [NSString stringWithFormat:@"%lu · %@",
                   (unsigned long)(breakdown.invalidCount + breakdown.incompleteCount),
                   WQMStorageBytes(breakdown.invalidBytes + breakdown.incompleteBytes)]
                : placeholder;
            content.image = [UIImage systemImageNamed:@"exclamationmark.triangle"];
            break;
        case 3:
            content.text = WQML(@"STORAGE_TEMP", @"导入/导出临时文件");
            content.secondaryText = breakdown
                ? WQMStorageBytes(breakdown.temporaryBytes) : placeholder;
            content.image = [UIImage systemImageNamed:@"arrow.up.arrow.down"];
            break;
        default:
            content.text = WQML(@"STORAGE_CACHE", @"图标与索引缓存");
            content.secondaryText = breakdown
                ? WQMStorageBytes(breakdown.cacheBytes) : placeholder;
            content.image = [UIImage systemImageNamed:@"square.stack.3d.up"];
            break;
    }
    content.imageProperties.tintColor = WQMTheme.textPrimaryColor;
    cell.contentConfiguration = content;
    return cell;
}

@end
