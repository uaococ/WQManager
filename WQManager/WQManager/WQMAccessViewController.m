#import "WQMAccessViewController.h"
#import "WQMAccessDiagnostics.h"
#import "WQMAlertPresenter.h"
#import "WQMExtraTools.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

@implementation WQMAccessViewController {
    NSDictionary *_environment;
    BOOL _checking;
    NSUInteger _checkGeneration;
    BOOL _transitionFinished;
    NSDictionary *_pendingEnvironment;
    NSUInteger _pendingGeneration;
    BOOL _hasPendingResult;
}
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"ACCESS_TITLE", @"访问能力");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    WQMSettingsApplyTransparentNavigationBarAppearance(self.navigationItem);
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 16);
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
}
- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _transitionFinished = !animated;
    _hasPendingResult = NO;
    _pendingEnvironment = nil;
    // Every entry re-checks all five rows from scratch; never show the
    // previous entry's saved state while checking.
    _environment = nil;
    _checking = YES;
    NSUInteger generation = ++_checkGeneration;
    [self.tableView reloadData];
    BOOL protectedData = UIApplication.sharedApplication.protectedDataAvailable;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *environment = [WQMAccessDiagnostics environmentWithProtectedDataAvailable:protectedData];
        [WQMExtraTools consumeSavedTokens];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_checkGeneration) return;
            if (!self->_transitionFinished) {
                // Keep the result until the push transition ends; reloading
                // mid-transition re-lays-out the table and the card jumps.
                self->_pendingEnvironment = environment;
                self->_pendingGeneration = generation;
                self->_hasPendingResult = YES;
                return;
            }
            self->_environment = environment;
            self->_checking = NO;
            [self.tableView reloadData];
        });
    });
}
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    _transitionFinished = YES;
    if (!_hasPendingResult) return;
    _hasPendingResult = NO;
    if (_pendingGeneration != _checkGeneration) return;
    _environment = _pendingEnvironment;
    _pendingEnvironment = nil;
    _checking = NO;
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 5;
    if (section == 1) return 2;
    if (_checking) return 1;
    NSUInteger roots = [WQMExtraTools tokenCoveredRoots].count;
    return roots ? (NSInteger)roots : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return section == 2 ? WQML(@"SANDBOX_TOKEN_COVERED", @"hotd0g Token 激活路径") : nil;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || _checking) return;
    if (indexPath.row == 0) {
        if ([WQMExtraTools savedTokenCount] > 0) return;
        NSUInteger ok = [WQMExtraTools importTokensFromPasteboard];
        [self.tableView reloadData];
        [WQMAlertPresenter showToast:ok
            ? WQML(@"SANDBOX_TOKEN_IMPORTED", @"已导入 Token")
            : WQML(@"SANDBOX_TOKEN_IMPORT_FAILED", @"导入失败")];
    } else if ([WQMExtraTools savedTokenCount] > 0) {
        [WQMExtraTools clearSavedTokens];
        [self.tableView reloadData];
        [WQMAlertPresenter showToast:WQML(@"SANDBOX_TOKEN_CLEARED", @"已清除 Token")];
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"access"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"access"];
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    WQMSettingsStyleListContent(content);
    WQMSettingsApplyMinimumRowHeight(cell);
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.section == 1) {
        BOOL paste = indexPath.row == 0;
        BOOL enabled = !_checking && (paste ? [WQMExtraTools savedTokenCount] == 0
                             : [WQMExtraTools savedTokenCount] > 0);
        content.text = paste ? WQML(@"SANDBOX_TOKEN_PASTE", @"从剪贴板粘贴 hotd0g Token")
                             : WQML(@"SANDBOX_TOKEN_CLEAR", @"清除已导入的 hotd0g Token");
        content.image = [UIImage systemImageNamed:paste ? @"doc.on.clipboard" : @"trash"];
        UIColor *color = !enabled ? UIColor.systemGrayColor
            : paste ? UIColor.systemBlueColor : WQMTheme.dangerColor;
        content.textProperties.color = color;
        content.imageProperties.tintColor = color;
        cell.selectionStyle = enabled ? UITableViewCellSelectionStyleDefault
                                      : UITableViewCellSelectionStyleNone;
        cell.contentConfiguration = content;
        return cell;
    }
    if (indexPath.section == 2) {
        if (_checking) {
            content.image = [UIImage systemImageNamed:@"circle"];
            content.imageProperties.tintColor = UIColor.secondaryLabelColor;
            content.textProperties.color = WQMTheme.textSecondaryColor;
            content.text = WQML(@"DETECTING", @"检测中");
            cell.contentConfiguration = content;
            return cell;
        }
        NSArray<NSString *> *roots = [WQMExtraTools tokenCoveredRoots];
        NSUInteger saved = [WQMExtraTools savedTokenCount];
        content.textProperties.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
        content.textProperties.color = WQMTheme.textSecondaryColor;
        if (roots.count) {
            content.text = roots[indexPath.row];
        } else if (saved) {
            content.text = [NSString stringWithFormat:
                WQML(@"SANDBOX_TOKEN_STALE", @"已保存 %lu 个 Token，但未激活（可能已失效），可清除后重新粘贴"),
                (unsigned long)saved];
        } else if ([WQMExtraTools tokenPermissionResidual]) {
            content.text = WQML(@"SANDBOX_TOKEN_RESIDUAL",
                @"已清除保存的 Token；本进程已激活的权限需重启 App 后失效");
        } else {
            content.text = WQML(@"SANDBOX_TOKEN_NOT_IMPORTED", @"尚未导入 Token");
        }
        cell.contentConfiguration = content;
        return cell;
    }
    NSInteger row = indexPath.row;
    content.text = @[
        WQML(@"ACCESS_DEVICE", @"设备与系统"), @"App Group",
        WQML(@"ACCESS_SIGNING", @"签名证据"),
        WQML(@"ACCESS_PROTECTION", @"受保护数据"),
        WQML(@"ACCESS_HOTD0G", @"hotd0g 权限"),
    ][row];
    if (!_environment) {
        content.image = [UIImage systemImageNamed:@"circle"];
        content.imageProperties.tintColor = UIColor.secondaryLabelColor;
        content.textProperties.color = WQMTheme.textSecondaryColor;
        content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
        content.secondaryText = WQML(@"DETECTING", @"检测中");
        cell.contentConfiguration = content;
        return cell;
    }
    BOOL ok = NO;
    NSString *detail = nil;
    if (row == 0) {
        ok = ![_environment[@"Simulator"] boolValue];
        detail = [NSString stringWithFormat:@"%@ · iOS %@ (%@)",
            _environment[@"Hardware"] ?: @"—", _environment[@"OSVersion"], _environment[@"OSBuild"] ?: @"—"];
    } else if (row == 1) {
        ok = [_environment[@"UsableAppGroup"] boolValue];
        detail = ok ? WQML(@"ACCESS_OK", @"可用") : WQML(@"ACCESS_UNAVAILABLE", @"不可用");
    } else if (row == 2) {
        ok = [_environment[@"SigningEntitlementsReadable"] boolValue];
        detail = ok ? WQML(@"ACCESS_OK", @"可用") : WQML(@"ACCESS_UNAVAILABLE", @"不可用");
    } else if (row == 3) {
        ok = [_environment[@"ProtectedDataAvailable"] boolValue];
        detail = ok ? WQML(@"ACCESS_OK", @"可用") : WQML(@"ACCESS_LOCKED", @"已锁定");
    } else {
        NSUInteger roots = [WQMExtraTools tokenCoveredRoots].count;
        ok = roots > 0;
        if (ok) {
            detail = [NSString stringWithFormat:
                WQML(@"ACCESS_HOTD0G_COVERAGE", @"激活 %lu 个路径"), (unsigned long)roots];
        } else if ([WQMExtraTools savedTokenCount] > 0) {
            detail = WQML(@"ACCESS_HOTD0G_INACTIVE", @"已导入但未激活");
        } else {
            detail = WQML(@"ACCESS_HOTD0G_NOT_IMPORTED", @"未导入");
        }
    }
    content.image = [UIImage systemImageNamed:ok ? @"checkmark.circle.fill" : @"circle"];
    content.imageProperties.tintColor = ok ? UIColor.systemGreenColor : UIColor.secondaryLabelColor;
    content.textProperties.color = ok ? WQMTheme.textPrimaryColor : WQMTheme.textSecondaryColor;
    content.secondaryTextProperties.color = ok ? WQMTheme.textSecondaryColor : UIColor.tertiaryLabelColor;
    content.secondaryText = detail;
    cell.contentConfiguration = content;
    return cell;
}
@end
