#import <Foundation/Foundation.h>
#import "WQMBackupRegistry.h"

@class WQMAppModel;

/// Where a backup is, for a progress display.
typedef NS_ENUM(NSInteger, WQMBackupPhase) {
    /// Cloning into staging and re-reading entries that changed.
    WQMBackupPhaseCopy = 0,
    /// The content signature (PartHashes).
    WQMBackupPhaseCheck,
};
@class WQMBackupRecord;
@class WQMBackupScopeDescriptor;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupService : NSObject

/// How the new backup is registered: Local, or Safety before a restore.
@property (nonatomic) WQMBackupOrigin origin;
/// A safety backup's RestoreID, written into the manifest and the registry.
@property (nonatomic, copy, nullable) NSString *safetyFor;
/// Publish the backup at exactly this path (which must not exist) instead of
/// the library: a restore keeps its safety backup in Staging/Safety-<RestoreID>.
@property (nonatomic, copy, nullable) NSString *destinationPath;
/// Phase and how far it is (0–1), on the main queue. Fractions only grow.
@property (nonatomic, copy, nullable) void (^phaseHandler)(WQMBackupPhase phase, double fraction);

- (void)backupApp:(WQMAppModel *)app
            scope:(NSInteger)scope
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

- (void)backupApp:(WQMAppModel *)app
        selection:(WQMBackupScopeDescriptor *)selection
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

