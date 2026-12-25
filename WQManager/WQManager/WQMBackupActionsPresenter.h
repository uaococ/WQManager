#import <UIKit/UIKit.h>

@class WQMBackupRecord;
@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// The actions on one backup: restore, check, browse, export, Wi‑Fi transfer,
/// note, protection and delete, gathered in the menu a backup card opens.
@interface WQMBackupActionsPresenter : NSObject
- (instancetype)initWithHost:(UIViewController *)host NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// Starts finding the app these backups belong to, so the menu's restore item
/// knows whether it can restore. Finding it (or not) calls `changeHandler`.
- (void)prepareMenuForBundleIdentifier:(NSString *)bundleIdentifier;
/// The menu a backup card opens on long-press.
- (UIMenu *)menuForBackup:(WQMBackupRecord *)backup;
/// Called after a backup's note, protection or existence changed.
@property (nonatomic, copy, nullable) dispatch_block_t changeHandler;
/// A migration screen in its own navigation sheet.
+ (void)presentMigrationScreen:(UIViewController *)screen from:(UIViewController *)host;

/// Opens the restore workbench for these versions of one app. The backup only
/// knows a bundle identifier, so the app is looked up on the device first:
/// found, the workbench can restore into it; not found, it stays read-only and
/// says why.
- (void)openWorkbenchForBackups:(NSArray<WQMBackupRecord *> *)versions;
/// Recomputes every file's hash against the manifest and records the result.
/// Manual: banner while it runs, toast on pass, alert on failure.
- (void)verifyContentForBackup:(WQMBackupRecord *)backup;
/// The same check for every backup, one after another in the background:
/// no banner, toast or alert, only the card capsules update. Runs when
/// the app backups page is entered.
- (void)verifyBackupsAutomatically:(NSArray<WQMBackupRecord *> *)backups;
/// The same two confirmations as a restore started from the Apps tab, into an app found on the device.
- (void)beginRestoreForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app;
/// Packs the backup and shares it through the system share sheet.
- (void)exportBackup:(WQMBackupRecord *)backup;
/// Packs the backup and shows the Wi‑Fi transfer code.
- (void)shareMigrationForBackup:(WQMBackupRecord *)backup;
- (void)editNoteForBackup:(WQMBackupRecord *)backup;
/// Paths being checked right now, for the card capsule's 校验中… state.
@property (nonatomic, readonly, copy) NSSet<NSString *> *verifyingBackupPaths;
/// Flips important-backup protection, with a toast and haptic on success.
- (void)toggleProtectForBackup:(WQMBackupRecord *)backup;
- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup;
/// Straight into the recycle bin, no confirmation; a protected backup (or one
/// an unfinished restore references) stays and says why.
- (void)trashBackup:(WQMBackupRecord *)backup;
/// The same for several backups at once: each moves on its own, the ones that
/// stay are named in one message.
- (void)trashBackups:(NSArray<WQMBackupRecord *> *)backups;
/// A new backup from the Backups tab: pick an app, then quick-back it up.
- (void)presentNewBackupPicker;
/// Quick-backs up the current data of an app that has backups; the app is looked up first.
/// After an import: open it in the workbench, or export it again.
- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup;

@end

/// The content check of each backup, by path: @[verifiedAt or NSNull, failedAt or NSNull].
/// Reads the sidecar files, so call it off the main thread.
FOUNDATION_EXPORT NSDictionary<NSString *, NSArray *> *WQMBackupVerificationStates(NSArray<WQMBackupRecord *> *backups);

NS_ASSUME_NONNULL_END
