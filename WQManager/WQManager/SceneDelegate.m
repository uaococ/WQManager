//
//  SceneDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "SceneDelegate.h"
#import "WQMExportSheet.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBatchBackupSheet.h"
#import "WQMConsentStore.h"
#import "WQMLegalViewController.h"
#import "WQMLanguageManager.h"
#import "WQMMainTabBarController.h"
#import "WQMMigrationTransfer.h"
#import "WQMSharedInbox.h"
#import "WQMTheme.h"
#import "WQMHousekeeping.h"
#import "WQMBackupStorage.h"
#import "WQMBackupFlowViewController.h"
#import "WQMRestoreFlowViewController.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMAppBackupsViewController.h"
#import "WQMAppPickerViewController.h"
#import "WQMBackupDetailViewController.h"
#import "WQMAppModel.h"
#import "WQMStorageViewController.h"
#import "WQMRestoreService.h"
#import "WQMStorageService.h"
#import "WQMBackupStore.h"
#import "WQMLongOperationBanner.h"

@interface SceneDelegate ()

@property (nonatomic, strong) NSURL *pendingImportURL;
@property (nonatomic, copy) NSString *pendingMigrationCode;
@property (nonatomic) BOOL processingSharedInbox;
@property (nonatomic) BOOL pendingManualImportPicker;

@end


@implementation SceneDelegate


- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:UIWindowScene.class]) return;

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window = window;
    [self showLegalGateIfNeeded];
    [window makeKeyAndVisible];
    NSSet<UIOpenURLContext *> *launchURLs = connectionOptions.URLContexts;
    [WQMBackupStorage prepareDirectories];
    {
        [WQMHousekeeping runAtLaunch];
        // Safety backups of finished restores move into the library at launch. It
        // holds the long-operation lock, taken only when there is work, so a launch
        // with nothing to finish never blocks the app scan.
        if (WQMRestoreService.hasCompletedRestoresToFinishAtLaunch
            && [WQMLongOperationBanner tryClaimQuietOperation]) {
            [WQMRestoreService finishCompletedRestoresAtLaunchWithCompletion:^{
                [WQMLongOperationBanner.shared releaseQuietOperation];
            }];
        }
        [self enqueueImportFromURLContexts:launchURLs];
        [self enqueuePendingSharedInbox];
    }
}



- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts
{
    [self enqueueImportFromURLContexts:URLContexts];
}

- (void)enqueueImportFromURLContexts:(NSSet<UIOpenURLContext *> *)contexts
{
    BOOL capturedMigrationCode = NO;
    for (UIOpenURLContext *context in contexts) {
        if ([self classifyOpenURL:context.URL]) {
            capturedMigrationCode = YES;
            break;
        }
    }
    if (capturedMigrationCode) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self processPendingImport]; });
        return;
    }
    if (!self.pendingImportURL && self.pendingManualImportPicker) {
        [self enqueuePendingSharedInbox];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self processPendingImport]; });
}

/// 记录一条外部链接的意图。返回 YES 表示它是迁移码，扫描应立即结束。
- (BOOL)classifyOpenURL:(NSURL *)url
{
    if ([url.scheme caseInsensitiveCompare:@"wqmanager"] == NSOrderedSame) {
        if ([url.host caseInsensitiveCompare:@"receive"] == NSOrderedSame) {
            // 系统相机扫到的迁移码以 deep link 进来；只接受 WQMMigrationCode 能校验通过的，
            // 否则任意链接都能把接收页顶到用户面前。
            if (![WQMMigrationCode parse:url.absoluteString] && ![WQMMigrationCode isLegacyCode:url.absoluteString]) return NO;
            self.pendingMigrationCode = url.absoluteString;
            self.pendingImportURL = nil;
            self.pendingManualImportPicker = NO;
            return YES;
        }
        if ([url.host caseInsensitiveCompare:@"import"] == NSOrderedSame) {
            self.pendingManualImportPicker = YES;
            self.pendingMigrationCode = nil;
            return NO;
        }
        return NO;
    }
    if (!url.isFileURL || [url.pathExtension caseInsensitiveCompare:@"wqbackup"] != NSOrderedSame) return NO;
    self.pendingManualImportPicker = NO;
    self.pendingMigrationCode = nil;
    self.pendingImportURL = url;
    return NO;
}

- (void)enqueuePendingSharedInbox
{
    if (self.pendingImportURL || self.pendingMigrationCode || self.processingSharedInbox) return;
    self.processingSharedInbox = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *url = [WQMSharedInbox takeNextPendingURL:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.processingSharedInbox = NO;
            if (!url) {
                if (self.pendingManualImportPicker || self.pendingMigrationCode) [self processPendingImport];
                return;
            }
            self.pendingManualImportPicker = NO;
            self.pendingImportURL = url;
            [self processPendingImport];
        });
    });
}

- (void)processPendingImport
{
    NSURL *url = self.pendingImportURL;
    NSString *migrationCode = self.pendingMigrationCode;
    BOOL manualPicker = self.pendingManualImportPicker;
    if ((!url && !manualPicker && !migrationCode) || ![WQMConsentStore hasAcceptedCurrentDisclaimer]) return;
    WQMMainTabBarController *main = nil;
    UIViewController *root = self.window.rootViewController;
    if ([root isKindOfClass:WQMMainTabBarController.class]) {
        main = (WQMMainTabBarController *)root;
    } else if ([root isKindOfClass:UINavigationController.class]) {
        UINavigationController *navigation = (UINavigationController *)root;
        if ([navigation.viewControllers.firstObject isKindOfClass:WQMLegalViewController.class]) {
            return;
        }
    }
    if (!main) {
        [self showLegalGateIfNeeded];
        root = self.window.rootViewController;
        if (![root isKindOfClass:WQMMainTabBarController.class]) return;
        main = (WQMMainTabBarController *)root;
    }
    if (migrationCode) {
        self.pendingMigrationCode = nil;
        [self.window makeKeyAndVisible];
        [main openMigrationCode:migrationCode];
        return;
    }
    if (!url && manualPicker) {
        self.pendingManualImportPicker = NO;
        [self.window makeKeyAndVisible];
        [main openImportPicker];
        return;
    }
    self.pendingImportURL = nil;
    [self.window makeKeyAndVisible];
    [main openSharedBackupAtURL:url];
}

- (void)showLegalGateIfNeeded
{
    if ([WQMConsentStore hasAcceptedCurrentDisclaimer]) {
        WQMMainTabBarController *main = [WQMMainTabBarController new];
        self.window.rootViewController = main;
        return;
    }

    WQMLegalViewController *legal = [WQMLegalViewController new];
    __weak typeof(self) weakSelf = self;
    legal.acceptanceHandler = ^{
        weakSelf.window.rootViewController = [WQMMainTabBarController new];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf processPendingImport]; });
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:legal];
    navigation.navigationBar.prefersLargeTitles = YES;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    self.window.rootViewController = navigation;
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    // Called as the scene is being released by the system.
    // This occurs shortly after the scene enters the background, or when its session is discarded.
    // Release any resources associated with this scene that can be re-created the next time the scene connects.
    // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
}


- (void)sceneDidBecomeActive:(UIScene *)scene {
    [self enqueuePendingSharedInbox];
}


- (void)sceneWillResignActive:(UIScene *)scene {
    // Called when the scene will move from an active state to an inactive state.
    // This may occur due to temporary interruptions (ex. an incoming phone call).
}


- (void)sceneWillEnterForeground:(UIScene *)scene {
    // Called as the scene transitions from the background to the foreground.
    // Use this method to undo the changes made on entering the background.
}


- (void)sceneDidEnterBackground:(UIScene *)scene {
    // Called as the scene transitions from the foreground to the background.
    // Use this method to save data, release shared resources, and store enough scene-specific state information
    // to restore the scene back to its current state.
}


@end
