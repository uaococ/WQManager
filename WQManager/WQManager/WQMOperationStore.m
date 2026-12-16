#import "WQMOperationStore.h"
#import "WQMLanguageManager.h"

NSNotificationName const WQMOperationStoreDidChangeNotification = @"WQMOperationStoreDidChangeNotification";
NSString *const WQMOperationStoreRecordKey = @"record";

BOOL WQMOperationWritesContainer(WQMOperationKind kind)
{
    switch (kind) {
        case WQMOperationKindRestore:
        case WQMOperationKindRollback:
        case WQMOperationKindRecovery:
        case WQMOperationKindCleanCache:
        case WQMOperationKindDeleteFiles:
        case WQMOperationKindRestoreFiles:
            return YES;
        case WQMOperationKindBackup:
        case WQMOperationKindSafetyBackup:
        case WQMOperationKindExport:
        case WQMOperationKindImport:
        case WQMOperationKindDeleteBackup:
            return NO;
    }
    return NO;
}

@implementation WQMOperationRecord

- (id)copyWithZone:(NSZone *)zone
{
    WQMOperationRecord *copy = [[WQMOperationRecord allocWithZone:zone] init];
    copy.identifier = self.identifier;
    copy.kind = self.kind;
    copy.status = self.status;
    copy.appName = self.appName;
    copy.bundleIdentifier = self.bundleIdentifier;
    copy.scope = self.scope;
    copy.reason = self.reason;
    copy.message = self.message;
    copy.errorMessage = self.errorMessage;
    copy.backupPath = self.backupPath;
    copy.safetyBackupPath = self.safetyBackupPath;
    copy.journalPath = self.journalPath;
    copy.bytes = self.bytes;
    copy.startedAt = self.startedAt;
    copy.finishedAt = self.finishedAt;
    return copy;
}

@end

/// 旧版本把操作记录存在 Operations.plist 里；现在不记录了，
/// 每个进程第一次操作时把旧文件删掉。
static void WQMRemoveLegacyOperationsFile(void)
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *root = [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                               NSUserDomainMask, YES).firstObject
                           stringByAppendingPathComponent:@"WQManager"]
                          stringByAppendingPathComponent:@"Operations"];
        [NSFileManager.defaultManager removeItemAtPath:
            [root stringByAppendingPathComponent:@"Operations.plist"] error:nil];
    });
}

static void WQMPostOperationChange(WQMOperationRecord *record)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMOperationStoreDidChangeNotification
                                                            object:nil
                                                          userInfo:@{WQMOperationStoreRecordKey: record}];
    });
}

@implementation WQMOperationStore

+ (WQMOperationRecord *)beginOperation:(WQMOperationKind)kind
                               appName:(NSString *)appName
                      bundleIdentifier:(NSString *)bundleIdentifier
{
    WQMRemoveLegacyOperationsFile();
    WQMOperationRecord *record = [WQMOperationRecord new];
    record.identifier = NSUUID.UUID.UUIDString;
    record.kind = kind;
    record.status = WQMOperationStatusRunning;
    record.appName = appName ?: bundleIdentifier ?: WQML(@"UNKNOWN_APP", @"未知 App");
    record.bundleIdentifier = bundleIdentifier ?: @"";
    record.startedAt = NSDate.date;
    WQMPostOperationChange(record);
    return record;
}

+ (void)updateRecord:(WQMOperationRecord *)record
{
    if (!record.identifier.length) return;
    WQMRemoveLegacyOperationsFile();
    WQMPostOperationChange(record);
}

@end
