#import "WQMBackupFlowViewController.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMAlertPresenter.h"
#import "WQMAppLocator.h"
#import "WQMAppModel.h"
#import "WQMAppPickerViewController.h"
#import "WQMNextSteps.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQAccess.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMRestoreService.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMTheme.h"
#import "WQMWiFiShareViewController.h"
#import "WQMExportSheet.h"
#import "WQMAppBackupsViewController.h"
#import "WQMBackupTimelineView.h"
#import "WQMSpaceLensViewController.h"

@implementation WQMBackupActionsPresenter {
    __weak UIViewController *_host;
    WQMBackupArchiveService *_archiveService;
    NSProgress *_packingMigration;
    WQMRestoreConfirmationPresenter *_restorePresenter;
    WQScanCancellation *_locateCancellation;
    WQScanCancellation *_menuLocateCancellation;
    NSString *_menuBundleIdentifier;
    WQMAppModel *_menuApp;
    BOOL _menuAppLocated;
    NSMutableSet<NSString *> *_verifyingPaths;
    NSMutableArray<WQMBackupRecord *> *_autoVerifyQueue;
    BOOL _autoVerifying;
}

/// Failures whose state could not be written this session: the list must not
/// keep showing an older pass for them.
static NSMutableDictionary<NSString *, NSDate *> *WQMUnsavedVerificationFailures(void)
{
    static NSMutableDictionary *failures;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ failures = [NSMutableDictionary new]; });
    return failures;
}

NSDictionary<NSString *, NSArray *> *WQMBackupVerificationStates(NSArray<WQMBackupRecord *> *backups)
{
    NSDictionary *unsaved;
    @synchronized (WQMUnsavedVerificationFailures()) { unsaved = [WQMUnsavedVerificationFailures() copy]; }
    NSMutableDictionary<NSString *, NSArray *> *states = [NSMutableDictionary new];
    for (WQMBackupRecord *backup in backups) {
        if (!backup.path.length) continue;
        NSDate *failed = unsaved[backup.path] ?: [WQMBackupStore contentVerificationFailedAtForPath:backup.path];
        NSDate *verified = failed ? nil : [WQMBackupStore contentVerifiedAtForPath:backup.path];
        if (!failed && !verified) continue;
        states[backup.path] = @[verified ?: (id)NSNull.null, failed ?: (id)NSNull.null];
    }
    return states;
}

- (instancetype)initWithHost:(UIViewController *)host
{
    self = [super init];
    if (self) {
        _host = host;
        _archiveService = [WQMBackupArchiveService new];
        _verifyingPaths = [NSMutableSet new];
        _autoVerifyQueue = [NSMutableArray new];
    }
    return self;
}

- (void)dealloc
{
    [_packingMigration cancel];
}

+ (void)presentMigrationScreen:(UIViewController *)screen from:(UIViewController *)host
{
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:screen];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    navigation.preferredContentSize = screen.preferredContentSize;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [host presentViewController:navigation animated:YES completion:nil];
}

- (NSSet<NSString *> *)verifyingBackupPaths
{
    return [_verifyingPaths copy];
}

- (void)notifyChange
{
    if (self.changeHandler) self.changeHandler();
}

- (void)prepareMenuForBundleIdentifier:(NSString *)bundleIdentifier
{
    if (!bundleIdentifier.length || [_menuBundleIdentifier isEqualToString:bundleIdentifier]) return;
    _menuBundleIdentifier = [bundleIdentifier copy];
    _menuApp = nil;
    _menuAppLocated = NO;
    [_menuLocateCancellation cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _menuLocateCancellation = token;
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel *_Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_menuLocateCancellation != token || token.isCancelled) return;
        self->_menuLocateCancellation = nil;
        self->_menuApp = app;
        self->_menuAppLocated = YES;
        [self notifyChange];
    }];
}

static UIAction *WQMMenuAction(NSString *title, NSString *symbol, NSString *_Nullable subtitle,
                               BOOL enabled, void (^handler)(void))
{
    UIAction *action = [UIAction actionWithTitle:title
                                           image:[UIImage systemImageNamed:symbol]
                                      identifier:nil
                                         handler:^(__unused UIAction *a) { if (handler) handler(); }];
    action.subtitle = subtitle;
    if (!enabled) action.attributes = UIMenuElementAttributesDisabled;
    return action;
}

- (UIMenu *)menuForBackup:(WQMBackupRecord *)backup
{
    __weak typeof(self) weakSelf = self;
    NSString *name = backup.displayName.length ? backup.displayName : backup.bundleIdentifier;
    // Restore keeps the detail page's states: still looking for the app, the
    // app not on this device, or a backup that cannot be restored at all.
    NSString *restoreReason = WQMBackupCannotDoReason(backup, WQMBackupActionRestore);
    BOOL locating = !restoreReason && !_menuAppLocated;
    BOOL restorable = !restoreReason && _menuAppLocated && _menuApp != nil;
    NSString *restoreTitle = locating
        ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_LOCATING", @"正在查找%@…"), name]
        : WQML(@"WORKBENCH_RESTORE_TO", @"恢复到这个时间点");
    // No subtitle on a usable item; only why restore is unavailable.
    NSString *restoreLine = restoreReason
        ?: (locating ? WQML(@"BACKUP_DETAIL_LOCATING_NOTE", @"找到后就能恢复")
        : !_menuApp ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_APP_MISSING", @"这台设备上没有找到%@，装回后才能恢复。浏览等不受影响。"), name]
                    : nil);
    UIAction *restore = WQMMenuAction(restoreTitle, @"clock.arrow.circlepath", restoreLine, restorable, ^{
        __strong typeof(weakSelf) self = weakSelf;
        UIViewController *host = self ? self->_host : nil;
        WQMAppModel *app = self ? self->_menuApp : nil;
        if (!host || !app) return;
        __weak WQMBackupActionsPresenter *actions = self;
        [host.navigationController pushViewController:[[WQMRestoreWorkbenchViewController alloc]
            initWithBackup:backup targetApp:app restore:^(WQMBackupRecord *selected) {
                [actions beginRestoreForBackup:selected app:app];
            }] animated:YES];
    });
    UIAction *browse = WQMMenuAction(WQML(@"BACKUP_BROWSE", @"浏览备份内容"), @"folder",
        WQMBackupCannotDoReason(backup, WQMBackupActionBrowse),
        WQMBackupCanDo(backup, WQMBackupActionBrowse), ^{
        __strong typeof(weakSelf) self = weakSelf;
        UIViewController *host = self ? self->_host : nil;
        if (!host) return;
        // 文件浏览模式：路径栏缩写 WQManager/Backups/...，只读受限根目录。
        NSArray<NSString *> *prefix = @[@"WQManager", @"Backups",
            backup.bundleIdentifier ?: @"", backup.path.lastPathComponent ?: @""];
        [host.navigationController pushViewController:
            [[WQMSpaceLensViewController alloc] initWithReadOnlyPath:backup.path
                                                               title:WQML(@"BACKUP_BROWSE", @"浏览备份内容")
                                             displayPrefixSegments:prefix] animated:YES];
    });
    UIAction *exportAction = WQMMenuAction(WQML(@"EXPORT_BACKUP", @"导出备份包"), @"square.and.arrow.up",
        WQMBackupCannotDoReason(backup, WQMBackupActionExport),
        WQMBackupCanDo(backup, WQMBackupActionExport), ^{
        [weakSelf exportBackup:backup];
    });
    UIAction *migrate = WQMMenuAction(WQML(@"BACKUP_DETAIL_MIGRATE", @"Wi‑Fi 迁移"), @"wifi",
        WQMBackupCannotDoReason(backup, WQMBackupActionMigrate),
        WQMBackupCanDo(backup, WQMBackupActionMigrate), ^{
        [weakSelf shareMigrationForBackup:backup];
    });
    UIAction *note = WQMMenuAction(WQML(@"BACKUP_DETAIL_NOTE", @"备注"), @"pencil",
        WQMBackupCannotDoReason(backup, WQMBackupActionEditNote),
        WQMBackupCanDo(backup, WQMBackupActionEditNote), ^{
        [weakSelf editNoteForBackup:backup];
    });
    UIAction *protect = WQMMenuAction(WQML(@"BACKUP_DETAIL_PROTECT", @"重要备份"),
        backup.protectedBackup ? @"star.fill" : @"star",
        WQMBackupCannotDoReason(backup, WQMBackupActionProtect),
        WQMBackupCanDo(backup, WQMBackupActionProtect), ^{
        [weakSelf toggleProtectForBackup:backup];
    });

    // No subtitle even when protected: tapping still runs the protection
    // interception alert, which is where the reason belongs.
    UIAction *remove = WQMMenuAction(WQML(@"DELETE_BACKUP", @"删除备份"), @"trash",
        nil, YES, ^{
        [weakSelf trashBackup:backup];
    });
    remove.attributes = UIMenuElementAttributesDestructive;

    UIMenu * (^group)(NSArray<UIMenuElement *> *) = ^UIMenu *(NSArray<UIMenuElement *> *children) {
        return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                             options:UIMenuOptionsDisplayInline children:children];
    };
    return [UIMenu menuWithChildren:@[
        group(@[restore, browse]),
        group(@[exportAction, migrate]),
        group(@[note, protect]),
        group(@[remove]),
    ]];
}

#pragma mark Restore from the Backups tab

- (void)openWorkbenchForBackups:(NSArray<WQMBackupRecord *> *)versions
{
    WQMBackupRecord *backup = versions.firstObject;
    if (!_host || !backup) return;
    [_locateCancellation cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _locateCancellation = token;
    BOOL bannerShown = [WQMLongOperationBanner
        tryStartOperationWithTitle:WQML(@"RESTORE_LOCATE_TITLE", @"正在查找 App…")
                            status:backup.displayName
                     cancelHandler:^{ [token cancel]; }];
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:backup.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel *_Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_locateCancellation != token || token.isCancelled) return;
        self->_locateCancellation = nil;
        void (^push)(void) = ^{
            UIViewController *host = self->_host;
            if (!host || host.navigationController.topViewController != host || !host.viewIfLoaded.window) return;
            WQMRestoreWorkbenchViewController *workbench = app
                ? [[WQMRestoreWorkbenchViewController alloc] initWithBackups:versions targetApp:app
                                                                    restore:^(WQMBackupRecord *selected) {
                      [weakSelf beginRestoreForBackup:selected app:app];
                  }]
                // No writable app on the device: the contents can still be read, and the page says why it cannot restore.
                : [[WQMRestoreWorkbenchViewController alloc] initWithBackups:versions targetApp:nil restore:nil];
            [host.navigationController pushViewController:workbench animated:YES];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:push];
        else push();
    }];
}

- (void)beginRestoreForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    // The same two confirmations as a restore started from the Apps tab.
    _restorePresenter = [WQMRestoreConfirmationPresenter new];
    __weak typeof(self) weakSelf = self;
    [_restorePresenter beginForBackup:backup app:app completion:^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self notifyChange];
        if (restored) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    }];
}

#pragma mark Content check

- (void)verifyContentForBackup:(WQMBackupRecord *)backup
{
    if (!backup.path.length || [_verifyingPaths containsObject:backup.path]) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_VERIFY_TITLE", @"正在校验备份内容")
                                                  status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                                           cancelHandler:nil]) return;
    [_verifyingPaths addObject:backup.path];
    [self notifyChange];
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    __weak typeof(self) weakSelf = self;
    [WQMRestoreService inspectBackup:backup targetApp:nil
                          completion:^(BOOL verified, __unused NSDictionary<NSString *, NSNumber *> *impacts,
                                       NSString *_Nullable message) {
        // Writing the state touches the file system.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSError *error = nil;
            BOOL saved = verified
                ? [WQMBackupStore recordContentVerifiedForPath:backup.path error:&error]
                : [WQMBackupStore recordContentVerificationFailedForPath:backup.path error:&error];
            @synchronized (WQMUnsavedVerificationFailures()) {
                // A failure that could not be saved must still hide the older pass this session.
                if (!verified && !saved) WQMUnsavedVerificationFailures()[backup.path] = NSDate.date;
                else if (saved) [WQMUnsavedVerificationFailures() removeObjectForKey:backup.path];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [banner hideWithCompletion:^{
                    __strong typeof(weakSelf) self = weakSelf;
                    [self->_verifyingPaths removeObject:backup.path];
                    [self notifyChange];
                    if (!verified) {
                        NSString *failure = message ?: WQML(@"BACKUP_VERIFY_FAILED_MESSAGE",
                                                            @"备份内容与清单不一致，请重新备份或导入。");
                        if (!saved) failure = [failure stringByAppendingFormat:@"\n\n%@",
                            WQML(@"BACKUP_VERIFY_FAILURE_SAVE_FAILED", @"未能保存本次校验失败状态，请勿依据旧的通过时间判断备份有效。")];
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_FAILED_TITLE", @"内容校验未通过")
                                                         message:failure];
                        return;
                    }
                    if (!saved) {
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_SAVE_FAILED", @"校验通过，但没能记下时间")
                                                         message:error.localizedDescription];
                        return;
                    }
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    [WQMAlertPresenter showToast:WQML(@"BACKUP_VERIFY_PASSED_TITLE", @"内容校验通过")];
                }];
            });
        });
    }];
}


/// Entering the app backups page checks every backup again, one at a
/// time in the background. No banner, toast or alert: the capsules show
/// 校验中… then the result, failure included.
- (void)verifyBackupsAutomatically:(NSArray<WQMBackupRecord *> *)backups
{
    for (WQMBackupRecord *backup in backups) {
        if (!backup.path.length || [_verifyingPaths containsObject:backup.path]) continue;
        if (!WQMBackupCanDo(backup, WQMBackupActionVerify)) continue;
        BOOL queued = NO;
        for (WQMBackupRecord *pending in _autoVerifyQueue)
            if ([pending.path isEqualToString:backup.path]) { queued = YES; break; }
        if (!queued) [_autoVerifyQueue addObject:backup];
    }
    [self pumpAutoVerify];
}

- (void)pumpAutoVerify
{
    if (_autoVerifying || !_autoVerifyQueue.count) return;
    WQMBackupRecord *backup = _autoVerifyQueue.firstObject;
    [_autoVerifyQueue removeObjectAtIndex:0];
    if ([_verifyingPaths containsObject:backup.path]) { [self pumpAutoVerify]; return; }
    _autoVerifying = YES;
    [_verifyingPaths addObject:backup.path];
    [self notifyChange];
    __weak typeof(self) weakSelf = self;
    [WQMRestoreService inspectBackup:backup targetApp:nil
                          completion:^(BOOL verified, __unused NSDictionary<NSString *, NSNumber *> *impacts,
                                       __unused NSString *_Nullable message) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSError *error = nil;
            BOOL saved = verified
                ? [WQMBackupStore recordContentVerifiedForPath:backup.path error:&error]
                : [WQMBackupStore recordContentVerificationFailedForPath:backup.path error:&error];
            @synchronized (WQMUnsavedVerificationFailures()) {
                if (!verified && !saved) WQMUnsavedVerificationFailures()[backup.path] = NSDate.date;
                else if (saved) [WQMUnsavedVerificationFailures() removeObjectForKey:backup.path];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                [self->_verifyingPaths removeObject:backup.path];
                self->_autoVerifying = NO;
                [self notifyChange];
                [self pumpAutoVerify];
            });
        });
    }];
}

#pragma mark New backups

- (void)presentNewBackupPicker
{
    UIViewController *host = _host;
    if (!host || host.presentedViewController) return;
    __weak typeof(self) weakSelf = self;
    WQMAppPickerViewController *picker = [[WQMAppPickerViewController alloc]
        initWithCompletion:^(WQMAppModel *_Nullable app) {
            if (app) [weakSelf beginBackupFlowForApp:app];
        }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [host presentViewController:navigation animated:YES completion:nil];
}

- (void)beginBackupFlowForApp:(WQMAppModel *)app
{
    UIViewController *host = _host;
    // Only go on while the host is on top, so a confirmation never appears
    // over another screen. The picker pops itself before calling back.
    if (!host || host.navigationController.topViewController != host) return;
    // Straight to a quick backup (Documents and Library): no scope picker.
    // Custom backup stays on the app panel in the Apps tab.
    WQMBackupScopeDescriptor *descriptor =
        [WQMBackupScopeDescriptor descriptorForScope:WQMBackupScopeQuick];
    if (descriptor) [self confirmBackupForApp:app scope:descriptor];
}

- (void)confirmBackupForApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    if (app.isSelf) {
        [WQMAlertPresenter presentSelfBlockedWithTitle:WQML(@"SELF_BACKUP_BLOCKED_TITLE", @"不能备份 WQManager 自己")
            message:WQML(@"SELF_BACKUP_BLOCKED_MESSAGE", @"备份库就在它自己的数据里，备份自己会越备越大、内容不一致。浏览它的文件不受影响。")];
        return;
    }
    // Closing the app, progress and the result, in one sheet.
    WQMBackupFlowViewController *flow = [[WQMBackupFlowViewController alloc] initWithApp:app scope:scope];
    __weak typeof(self) weakSelf = self;
    flow.finishHandler = ^(WQMBackupRecord *backup) {
        if (backup) [weakSelf notifyChange];
    };
    flow.viewBackupHandler = ^(WQMBackupRecord *backup) {
        __strong typeof(weakSelf) self = weakSelf;
        UIViewController *host = self ? self->_host : nil;
        // Only while the page that started the backup is on top: never over another screen.
        if (!host || host.navigationController.topViewController != host) return;
        [host.navigationController pushViewController:
            [[WQMAppBackupsViewController alloc] initWithBundleIdentifier:backup.bundleIdentifier
                                                               displayName:backup.displayName] animated:YES];
    };
    [WQMAlertPresenter presentViewController:flow animated:YES completion:nil];
}

- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup
{
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [WQMNextSteps
        alertWithTitle:WQML(@"IMPORT_COMPLETE_TITLE", @"导入完成")
               message:[NSString stringWithFormat:@"%@ · %@", backup.displayName, backup.scopeName]
          primaryTitle:WQML(@"RESTORE_ENTER_WORKBENCH", @"进入恢复备份")
        // An import may come from another device: the workbench looks the app up
        // and stays read-only when this device does not have it.
        primaryHandler:^{ [weakSelf openWorkbenchForBackups:@[backup]]; }
      secondaryTitle:WQML(@"EXPORT_BACKUP", @"导出备份包")
    secondaryHandler:^{ [weakSelf exportBackup:backup]; }];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

#pragma mark Wi‑Fi transfer

- (void)shareMigrationForBackup:(WQMBackupRecord *)backup
{
    if (_packingMigration) return;
    __weak typeof(self) weakSelf = self;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"MIGRATION_PACKING", @"正在准备迁移包…")
        status:WQML(@"IMPORT_VERIFYING", @"校验备份包…") cancelHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) [self->_packingMigration cancel];
        }]) return;
    _packingMigration = [_archiveService prepareMigrationForBackup:backup
                                                        completion:^(NSURL *file, NSString *digest, NSError *error) {
        [WQMLongOperationBanner.shared hideWithCompletion:^{
            __strong typeof(weakSelf) self = weakSelf;
            BOOL cancelled = !self || self->_packingMigration.cancelled;
            if (self) self->_packingMigration = nil;
            UIViewController *host = self ? self->_host : nil;
            if (cancelled || !host || host.navigationController.topViewController != host || !host.viewIfLoaded.window ||
                UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
                if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
                return;
            }
            if (!file || !digest) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") message:error.localizedDescription];
                return;
            }
            [WQMBackupActionsPresenter presentMigrationScreen:[[WQMWiFiShareViewController alloc] initWithStagedFile:file migrationDigest:digest]
                                                         from:host];
        }];
    }];
}

#pragma mark Note and protection

- (void)editNoteForBackup:(WQMBackupRecord *)backup
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_EDIT_NOTE", @"编辑备注")
        message:WQML(@"BACKUP_NOTE_LIMIT", @"最多 300 字。备注随备份包导出；保护状态也会保留。")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = backup.note;
        field.placeholder = WQML(@"BACKUP_NOTE_PLACEHOLDER", @"例如：更新前、通关存档");
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"SAVE", @"保存") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf updateMetadataForBackup:backup note:weakAlert.textFields.firstObject.text ?: @"" protected:backup.protectedBackup];
    }]];
    [_host presentViewController:alert animated:YES completion:nil];
}

- (void)toggleProtectForBackup:(WQMBackupRecord *)backup
{
    BOOL protect = !backup.protectedBackup;
    [self updateMetadataForBackup:backup note:backup.note ?: @"" protected:protect completion:^(BOOL saved) {
        if (!saved) return;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:protect ? WQML(@"BACKUP_PROTECT_ON", @"已设为重要备份")
                                             : WQML(@"BACKUP_PROTECT_OFF", @"已取消重要备份")];
    }];
}

- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup
{
    [self updateMetadataForBackup:backup note:note protected:protectedBackup completion:nil];
}

- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note
                      protected:(BOOL)protectedBackup completion:(void (^)(BOOL))completion
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_METADATA_SAVING", @"保存备份信息") status:nil cancelHandler:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL saved = [WQMBackupStore updateBackup:backup note:note protected:protectedBackup error:&error];
        NSString *message = error.localizedDescription;
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (!saved) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_METADATA_FAILED", @"保存失败") message:message];
                [self notifyChange];
                if (completion) completion(saved);
            }];
        });
    });
}

#pragma mark Export

- (void)exportBackup:(WQMBackupRecord *)backup
{
    [WQMExportSheet exportBackup:backup from:_host sourceView:nil];
}

#pragma mark Delete

/// Straight into the recycle bin, no confirmation: it can be restored from
/// there. Protection and an unfinished restore still block it, and say why.
- (void)trashBackup:(WQMBackupRecord *)backup
{
    [self trashBackups:@[backup]];
}

/// Every backup of one app, or one backup: each moves on its own, so the
/// protected or referenced ones stay and are named, the rest still go.
- (void)trashBackups:(NSArray<WQMBackupRecord *> *)backups
{
    if (!backups.count) return;
    NSMutableArray<WQMBackupRecord *> *movable = [NSMutableArray new];
    NSMutableArray<NSString *> *blocked = [NSMutableArray new];
    NSSet<NSString *> *pending = [NSSet setWithArray:
        [[WQMRestoreService pendingRecoveryBackupPaths] valueForKey:@"stringByStandardizingPath"]];
    for (WQMBackupRecord *backup in backups) {
        NSString *label = backup.displayName.length ? backup.displayName : backup.bundleIdentifier;
        // The same rule as the greyed row: protection blocks it unless the backup can no longer be opened.
        NSString *reason = WQMBackupCannotDoReason(backup, WQMBackupActionDelete);
        if (reason) {
            [blocked addObject:[NSString stringWithFormat:@"%@：%@", label, reason]];
            continue;
        }
        if ([pending containsObject:backup.path.stringByStandardizingPath]) {
            [blocked addObject:[NSString stringWithFormat:@"%@：%@", label,
                WQML(@"DELETE_BACKUP_REFERENCED_MESSAGE",
                     @"该备份正被一次未完成的恢复引用，请先完成修复后再删除。")]];
            continue;
        }
        [movable addObject:backup];
    }
    if (!movable.count) {
        // One backup, one reason: the old titles say which block it is.
        BOOL referenced = backups.count == 1 &&
            [pending containsObject:backups.firstObject.path.stringByStandardizingPath];
        [WQMAlertPresenter presentAlertWithTitle:referenced
                ? WQML(@"DELETE_BACKUP_REFERENCED_TITLE", @"无法删除")
                : WQML(@"BACKUP_PROTECTED", @"重要备份已保护")
                                         message:[blocked componentsJoinedByString:@"\n"]];
        return;
    }
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil
                                           cancelHandler:nil]) return;
    [_archiveService trashBackups:movable completion:^(NSUInteger trashed, NSArray<NSString *> *failures) {
        [WQMLongOperationBanner.shared hideWithCompletion:^{
            [self notifyChange];
            NSMutableArray<NSString *> *stayed = [blocked mutableCopy];
            [stayed addObjectsFromArray:failures];
            if (!stayed.count) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESULT_TITLE", @"已移入回收站")];
                return;
            }
            [WQMAlertPresenter presentAlertWithTitle:trashed
                    ? WQML(@"LENS_TRASH_RESULT_PARTIAL_TITLE", @"部分文件已移入回收站")
                    : WQML(@"DELETE_FAILED_TITLE", @"删除失败")
                                             message:[stayed componentsJoinedByString:@"\n"]];
        }];
    }];
}

@end
