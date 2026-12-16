#import <Foundation/Foundation.h>

@class WQMAppModel;
@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMRestorePartImpact) {
    WQMRestorePartImpactUnknown,
    WQMRestorePartImpactUnchanged,
    WQMRestorePartImpactAdd,
    WQMRestorePartImpactReplace,
    WQMRestorePartImpactClear,
    WQMRestorePartImpactEmpty,
};

/// The steps of a restore, as the restore sheet shows them.
typedef NS_ENUM(NSInteger, WQMRestoreStage) {
    /// Saving the app's current data (the safety backup).
    WQMRestoreStageSafety = 0,
    WQMRestoreStageWrite,
    WQMRestoreStageCheck,
};

/// How a restore ended, for the result page.
typedef NS_ENUM(NSInteger, WQMRestoreOutcome) {
    /// Stopped before anything was written: the app's data is as it was.
    WQMRestoreOutcomeNotStarted = 0,
    WQMRestoreOutcomeRestored,
    /// Writing failed and the safety backup put everything back.
    WQMRestoreOutcomeRolledBack,
    /// Writing and putting back both failed: the journal waits for a repair.
    WQMRestoreOutcomeRollbackFailed,
};

@interface WQMRestoreService : NSObject

/// Stage and how far it is (0–1), on the main queue.
@property (nonatomic, copy, nullable) void (^stageHandler)(WQMRestoreStage stage, double fraction);
/// Set before the completion runs.
@property (nonatomic, readonly) WQMRestoreOutcome outcome;
/// One plain sentence on why it did not restore (nil when it did).
@property (nonatomic, readonly, copy, nullable) NSString *reason;
/// The kept safety backup (in the library) after a restore or a rollback.
@property (nonatomic, readonly, strong, nullable) WQMBackupRecord *keptSafety;
/// Why the safety backup is not in the backup list yet, when it is not.
@property (nonatomic, readonly, copy, nullable) NSString *safetyNote;

/// Cancel the returned progress to abandon an inspection. Completion is suppressed when cancelled.
+ (NSProgress *)inspectBackup:(WQMBackupRecord *)backup
             targetApp:(nullable WQMAppModel *)app
            completion:(void (^)(BOOL verified, NSDictionary<NSString *, NSNumber *> *impacts,
                                 NSString *_Nullable message))completion;

/// An app seen running always stops the restore. When the system will not say
/// whether it runs, the restore stops too, unless `targetConfirmedClosed`
/// carries the user's word that the app is closed.
- (void)restoreBackup:(WQMBackupRecord *)backup
                toApp:(WQMAppModel *)app
targetConfirmedClosed:(BOOL)targetConfirmedClosed
             progress:(nullable void (^)(NSString *status))progress
           completion:(void (^)(BOOL success, NSString *message, NSError *_Nullable error))completion;

+ (void)setRecoveryRootForTesting:(nullable NSString *)root;
/// A restore that finished but could not move its safety backup into the library left it in
/// staging with its journal: moved in now (else the next restore or repair does it).
+ (void)finishCompletedRestoresAtLaunch;
/// The same; `completion` (main queue) when it is done or there was nothing to do.
+ (void)finishCompletedRestoresAtLaunchWithCompletion:(nullable void (^)(void))completion;
/// YES when the launch would move a safety backup in now (a finished restore left one),
/// so the caller holds the long-operation lock only when needed.
+ (BOOL)hasCompletedRestoresToFinishAtLaunch;
+ (nullable NSString *)activeRecoverySummary;
+ (NSArray<NSString *> *)pendingRecoveryBackupPaths;
/// Bundle id of the app an interrupted restore was writing to. Nil when no
/// restore is waiting to be repaired.
+ (nullable NSString *)activeRecoveryBundleIdentifier;
/// What a repair would do, for its confirmation: DisplayName, BundleID, Parts
/// (array), and when known SafetyCreated (date) and SafetyBytes (number). Nil when no
/// restore is waiting to be repaired.
+ (nullable NSDictionary<NSString *, id> *)activeRecoveryDetails;
/// `targetConfirmedClosed` as in -restoreBackup:toApp:targetConfirmedClosed:progress:completion:.
+ (void)recoverActiveRecoveryWithTargetConfirmedClosed:(BOOL)targetConfirmedClosed
                                              progress:(nullable void (^)(NSString *status))progress
                                            completion:(void (^)(BOOL success, NSString *message,
                                                                 NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

