#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"

NSString *WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action)
{
    if (action == WQMBackupActionDelete && backup.protectedBackup) {
        return WQML(@"BACKUP_DETAIL_DELETE_PROTECTED", @"先关闭「重要备份」才能删除");
    }
    return nil;
}

BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action)
{
    return WQMBackupCannotDoReason(backup, action) == nil;
}
