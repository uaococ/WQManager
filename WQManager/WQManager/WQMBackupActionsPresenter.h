#import <UIKit/UIKit.h>

@class WQMBackupRecord;
@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// The actions on one backup: restore, check, browse, compare, export, Wi‑Fi transfer,
/// note, protection and delete. The backup detail page lists them; the backup list
/// and one app's backup page open that page.
@interface WQMBackupActionsPresenter : NSObject
- (instancetype)initWithHost:(UIViewController *)host NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// Pushes the backup detail page. `versions` are the backups of the same app, for compare.
- (void)openDetailForBackup:(WQMBackupRecord *)backup versions:(NSArray<WQMBackupRecord *> *)versions;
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
- (void)verifyContentForBackup:(WQMBackupRecord *)backup;
/// The same two confirmations as a restore started from the Apps tab, into an app found on the device.
- (void)beginRestoreForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app;
/// Picks another backup of the same app and scope among `versions` and opens the comparison.
- (void)chooseComparisonForBackup:(WQMBackupRecord *)backup among:(NSArray<WQMBackupRecord *> *)versions;
/// Packs the backup and shares it through the system share sheet.
- (void)exportBackup:(WQMBackupRecord *)backup;
/// Packs the backup and shows the Wi‑Fi transfer code.
- (void)shareMigrationForBackup:(WQMBackupRecord *)backup;
- (void)editNoteForBackup:(WQMBackupRecord *)backup;
- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup;
/// Straight into the recycle bin, no confirmation; a protected backup (or one
/// an unfinished restore references) stays and says why.
- (void)trashBackup:(WQMBackupRecord *)backup;
/// The same for several backups at once: each moves on its own, the ones that
/// stay are named in one message.
- (void)trashBackups:(NSArray<WQMBackupRecord *> *)backups;
/// A new backup from the Backups tab: pick an app, then scope → confirm → back up.
- (void)presentNewBackupPicker;
/// Backs up the current data of an app that has backups; the app is looked up first.
- (void)backupCurrentDataForBundleIdentifier:(NSString *)bundleIdentifier displayName:(nullable NSString *)displayName;
/// After an import: open it in the workbench, or export it again.
- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup;

@end

/// The content check of each backup, by path: @[verifiedAt or NSNull, failedAt or NSNull].
/// Reads the sidecar files, so call it off the main thread.
FOUNDATION_EXPORT NSDictionary<NSString *, NSArray *> *WQMBackupVerificationStates(NSArray<WQMBackupRecord *> *backups);

NS_ASSUME_NONNULL_END
