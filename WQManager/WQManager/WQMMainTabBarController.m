#import "WQMMainTabBarController.h"
#import "WQMAppModel.h"
#import "WQMAppsViewController.h"
#import "WQMBackupsViewController.h"
#import "WQMCleanerViewController.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreService.h"
#import "WQMSettingsViewController.h"
#import "WQMTheme.h"

@interface WQMMainTabBarController () {
    NSURL *_pendingSharedBackupURL;
    NSString *_pendingMigrationCode;
    BOOL _hasAppeared;
}
@end

@implementation WQMMainTabBarController

- (void)viewDidLoad
{
    [super viewDidLoad];

    WQMAppsViewController *appsRoot = [WQMAppsViewController new];
    UINavigationController *apps = [[UINavigationController alloc] initWithRootViewController:appsRoot];
    apps.navigationBar.prefersLargeTitles = YES;
    apps.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQML(@"TAB_APPS", @"应用")
                                                   image:[self tabImageNamed:@"AppsTab" fallback:@"square.grid.2x2"]
                                                     tag:0];

    WQMBackupsViewController *backupsRoot = [WQMBackupsViewController new];
    __weak WQMAppsViewController *appsForPreview = appsRoot;
    backupsRoot.migrationPreviewProvider = ^UIViewController *(WQMBackupRecord *backup) {
        return [appsForPreview restorePreviewForImportedBackup:backup];
    };
    UINavigationController *backups = [[UINavigationController alloc] initWithRootViewController:backupsRoot];
    backups.navigationBar.prefersLargeTitles = YES;
    backups.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQML(@"TAB_BACKUPS", @"备份")
                                                      image:[UIImage systemImageNamed:@"externaldrive.fill.badge.timemachine"]
                                                        tag:0];

    WQMCleanerViewController *cleanerRoot = [WQMCleanerViewController new];
#if DEBUG
    // UI 冒烟用：直接落到某个 App 的清理页，验证「清理 · 社交」的聚焦形态。
    NSString *fixtureCleanerApp = NSProcessInfo.processInfo.environment[@"WQM_UI_CLEANER_APP"];
    if (fixtureCleanerApp.length) {
        WQMAppModel *fixture = [[WQMAppModel alloc] initWithBundleIdentifier:fixtureCleanerApp
                                                                displayName:fixtureCleanerApp
                                                              containerPath:@""
                                                                   dataSize:0];
        cleanerRoot = [[WQMCleanerViewController alloc] initWithApp:fixture];
    }
#endif
    UINavigationController *cleaner = [[UINavigationController alloc] initWithRootViewController:cleanerRoot];
    cleaner.navigationBar.prefersLargeTitles = YES;
    cleaner.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQML(@"TAB_CLEAN", @"清理")
                                                     image:[self tabImageNamed:@"Broom" fallback:@"trash"]
                                                       tag:0];


    UINavigationController *settings = [self settingsNavigationController];

    self.viewControllers = @[apps, backups, cleaner, settings];
    self.delegate = self;
    // The tab bar always stays expanded; it never shrinks on scroll.
    self.tabBarMinimizeBehavior = UITabBarMinimizeBehaviorNever;
    self.tabBar.tintColor = [WQMTheme highlightColor];
    self.tabBar.unselectedItemTintColor = WQMTheme.textSecondaryColor;
    self.view.backgroundColor = WQMTheme.canvasColor;
    for (UINavigationController *navigation in self.viewControllers) {
        [WQMTheme configureNavigationBar:navigation.navigationBar];
    }
}

// 再次点按当前 tab：回到该 tab 的根页面并滚回顶部。
- (BOOL)tabBarController:(UITabBarController *)tabBarController
shouldSelectViewController:(UIViewController *)viewController
{
    if (viewController != tabBarController.selectedViewController) return YES;
    if (![viewController isKindOfClass:UINavigationController.class]) return NO;
    UINavigationController *navigation = (UINavigationController *)viewController;
    if (navigation.presentedViewController) return NO;

    if (navigation.viewControllers.count > 1) {
        [navigation popToRootViewControllerAnimated:YES];
        return NO;
    }

    UIViewController *root = navigation.viewControllers.firstObject;
    // On the 应用 tab a re-tap first leaves search, like the ✕ does.
    if ([root isKindOfClass:WQMAppsViewController.class] &&
        [(WQMAppsViewController *)root exitSearchIfActive]) {
        return NO;
    }
    if ([root isKindOfClass:UITableViewController.class]) {
        UITableView *tableView = ((UITableViewController *)root).tableView;
        CGFloat top = -tableView.adjustedContentInset.top;
        if (tableView.contentOffset.y < top - 1.0 || tableView.contentOffset.y > top + 1.0) {
            [tableView setContentOffset:CGPointMake(0, top) animated:YES];
        }
    }
    return NO;
}

- (void)tabBarController:(UITabBarController *)tabBarController
 didSelectViewController:(UIViewController *)viewController
{
    for (UIViewController *controller in tabBarController.viewControllers) {
        [controller.view endEditing:YES];
    }
    [self.view endEditing:YES];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    _hasAppeared = YES;
    if (_pendingSharedBackupURL) {
        [self consumePendingSharedBackup];
        return;
    }
    if (_pendingMigrationCode) {
        [self consumePendingMigrationCode];
        return;
    }
    static BOOL checkedRecovery;
    if (checkedRecovery) return;
    checkedRecovery = YES;
#if DEBUG
    NSString *fixtureTab = NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES_TAB"];
    if (fixtureTab.length) {
        NSInteger index = fixtureTab.integerValue;
        if (index >= 0 && index < (NSInteger)self.viewControllers.count) self.selectedIndex = index;
        return;
    }
#endif
    if ([WQMRestoreService activeRecoverySummary]) self.selectedIndex = 1;
}

- (void)openSharedBackupAtURL:(NSURL *)url
{
    if (!url.isFileURL) return;
    _pendingSharedBackupURL = url;
    if (_hasAppeared) [self consumePendingSharedBackup];
}

- (void)consumePendingSharedBackup
{
    NSURL *url = _pendingSharedBackupURL;
    if (!url) return;
    _pendingSharedBackupURL = nil;
    self.selectedIndex = 1;
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *navigation = self.viewControllers[1];
        [navigation popToRootViewControllerAnimated:NO];
        WQMBackupsViewController *backups = navigation.viewControllers.firstObject;
        [backups importBackupAtURL:url];
    });
}

- (void)openMigrationCode:(NSString *)code
{
    if (!code.length) return;
    _pendingMigrationCode = [code copy];
    if (_hasAppeared) [self consumePendingMigrationCode];
}

- (void)consumePendingMigrationCode
{
    NSString *code = _pendingMigrationCode;
    if (!code.length) return;
    _pendingMigrationCode = nil;
    self.selectedIndex = 1;
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *navigation = self.viewControllers[1];
        [navigation popToRootViewControllerAnimated:NO];
        WQMBackupsViewController *backups = navigation.viewControllers.firstObject;
        [backups receiveMigrationWithCode:code];
    });
}

- (void)openImportPicker
{
    self.selectedIndex = 1;
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *navigation = self.viewControllers[1];
        [navigation popToRootViewControllerAnimated:NO];
        WQMBackupsViewController *backups = navigation.viewControllers.firstObject;
        [backups presentImportPicker];
    });
}

- (UINavigationController *)settingsNavigationController
{
    WQMSettingsViewController *root = [WQMSettingsViewController new];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:root];
    navigation.navigationBar.prefersLargeTitles = YES;
    navigation.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQML(@"TAB_SETTINGS", @"设置")
                                                         image:[UIImage systemImageNamed:@"gearshape"]
                                                           tag:0];
    return navigation;
}

- (UIImage *)tabImageNamed:(NSString *)name fallback:(NSString *)symbol
{
    UIImage *image = [UIImage imageNamed:name];
    if (!image) return [UIImage systemImageNamed:symbol];
    CGSize size = CGSizeMake(25, 25);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *scaled = [renderer imageWithActions:^(UIGraphicsImageRendererContext *__unused context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
    return [scaled imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@end
