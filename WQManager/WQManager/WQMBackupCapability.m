#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"

NSString *WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action)
{
    // An old-format backup cannot be opened or rewritten; it can only go.
    // Protection does not block deleting it either: there is no way to turn
    // its protection off.
    if (backup.unsupportedFormat) {
        return action == WQMBackupActionDelete ? nil
            : WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。");
    }
    if (action == WQMBackupActionDelete && backup.protectedBackup) {
        return WQML(@"BACKUP_DETAIL_DELETE_PROTECTED", @"先关闭「重要备份」才能删除");
    }
    return nil;
}

BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action)
{
    return WQMBackupCannotDoReason(backup, action) == nil;
}
