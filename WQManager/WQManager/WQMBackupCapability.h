#import <Foundation/Foundation.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// What can be done with one backup, as the backup detail page lists it.
typedef NS_ENUM(NSInteger, WQMBackupAction) {
    WQMBackupActionRestore,
    WQMBackupActionVerify,
    WQMBackupActionBrowse,
    WQMBackupActionCompare,
    WQMBackupActionExport,
    WQMBackupActionMigrate,
    WQMBackupActionEditNote,
    WQMBackupActionProtect,
    WQMBackupActionDelete,
};

/// Why `action` cannot be done with `backup` now, in a line for the row under it;
/// nil when it can. The one place that decides it. A backup in the old,
/// unsupported format can only be deleted.
FOUNDATION_EXPORT NSString *_Nullable WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action);

/// Whether `action` can be done with `backup` now (no reason against it).
FOUNDATION_EXPORT BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action);

NS_ASSUME_NONNULL_END
