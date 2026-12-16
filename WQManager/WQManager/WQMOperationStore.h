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
};

typedef NS_ENUM(NSInteger, WQMOperationStatus) {
    WQMOperationStatusRunning = 0,
    WQMOperationStatusSuccess,
    WQMOperationStatusFailure,
    WQMOperationStatusRolledBack,
    WQMOperationStatusInterrupted,
    WQMOperationStatusCancelled,
};

/// 这个操作是否会改写 App 容器里的内容。
/// 首页的体积缓存靠它判断「哪些操作让缓存的体积失效」，
/// 所以新增写入型操作时必须一起更新这里，否则体积会停在旧值。
FOUNDATION_EXPORT BOOL WQMOperationWritesContainer(WQMOperationKind kind);

/// 一次操作的临时记录，只随通知传递，不写入文件。
@interface WQMOperationRecord : NSObject <NSCopying>

@property (nonatomic, copy) NSString *identifier;
@property (nonatomic) WQMOperationKind kind;
@property (nonatomic) WQMOperationStatus status;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *scope;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, copy) NSString *errorMessage;
@property (nonatomic, copy) NSString *backupPath;
@property (nonatomic, copy) NSString *safetyBackupPath;
@property (nonatomic, copy) NSString *journalPath;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic, strong) NSDate *startedAt;
@property (nonatomic, strong, nullable) NSDate *finishedAt;

@end

@interface WQMOperationStore : NSObject

+ (WQMOperationRecord *)beginOperation:(WQMOperationKind)kind
                               appName:(NSString *)appName
                      bundleIdentifier:(NSString *)bundleIdentifier;
+ (void)updateRecord:(WQMOperationRecord *)record;

@end

NS_ASSUME_NONNULL_END
