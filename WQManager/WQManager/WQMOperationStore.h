#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMOperationStoreDidChangeNotification;

/// `userInfo` key carrying the record that changed. 操作记录不再落盘保存，
/// 只通过通知告诉各页面刷新数据。
extern NSString *const WQMOperationStoreRecordKey;

typedef NS_ENUM(NSInteger, WQMOperationKind) {
    WQMOperationKindBackup = 0,
    WQMOperationKindSafetyBackup,
    WQMOperationKindRestore,
    WQMOperationKindRollback,
    WQMOperationKindRecovery,
    WQMOperationKindExport,
    WQMOperationKindImport,
    WQMOperationKindDeleteBackup,
    WQMOperationKindCleanCache,
    WQMOperationKindDeleteFiles,
    WQMOperationKindRestoreFiles,
    WQMOperationKindClearData,
};

typedef NS_ENUM(NSInteger, WQMOperationStatus) {
    WQMOperationStatusRunning = 0,
    WQMOperationStatusSuccess,
    WQMOperationStatusFailure,
    WQMOperationStatusRolledBack,
    WQMOperationStatusCancelled,
};

/// 一次操作的临时记录，只随通知传递，不写入文件。
@interface WQMOperationRecord : NSObject

@property (nonatomic, copy) NSString *identifier;
@property (nonatomic) WQMOperationKind kind;
@property (nonatomic) WQMOperationStatus status;
@property (nonatomic, copy) NSString *bundleIdentifier;
/// For DeleteFiles, whether the path belongs to an App data container.
@property (nonatomic) BOOL targetsAppDataContainer;

@end

/// Historical name: nothing is stored any more. This only mints a record
/// and posts it as a change notification for other screens to refresh
/// from; there is no history list behind it.
@interface WQMOperationStore : NSObject

+ (WQMOperationRecord *)beginOperation:(WQMOperationKind)kind
                      bundleIdentifier:(NSString *)bundleIdentifier;
+ (void)updateRecord:(WQMOperationRecord *)record;

@end

NS_ASSUME_NONNULL_END
