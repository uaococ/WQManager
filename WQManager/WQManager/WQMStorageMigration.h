#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMStorageMigrationProgress : NSObject
@property (nonatomic) NSUInteger backupsDone, backupsTotal;
@property (nonatomic) NSUInteger journalsDone, journalsTotal;
@property (nonatomic) NSUInteger trashDone, trashTotal;
/// An earlier launch started and did not finish.
@property (nonatomic) BOOL resumed;
/// Items that could not be moved; they stay where they were.
@property (nonatomic, copy) NSArray<NSString *> *failures;
@end

/// The one-time move of 0.7.0's storage:
/// backups from Documents/AppBackups into the library, restore journals from
/// Documents/RestoreRecovery, and the recycle bin out of the App Group.
///
/// Item by item, each a rename on the same volume. An interrupted run is
/// continued on the next launch; what was moved is not touched again. Backups
/// already in the library are kept: a name taken gets a suffix.
@interface WQMStorageMigration : NSObject

/// Something of 0.7.0 is still to be moved, or a run did not finish.
+ (BOOL)isNeeded;
+ (BOOL)isRunning;

/// Runs on a background queue; both blocks are called on the main queue.
+ (void)runWithProgress:(nullable void (^)(WQMStorageMigrationProgress *progress))progress
             completion:(void (^)(WQMStorageMigrationProgress *result))completion;
/// The same on the calling thread; `progress` too is called there.
+ (WQMStorageMigrationProgress *)runSynchronouslyWithProgress:(nullable void (^)(WQMStorageMigrationProgress *progress))progress;

/// The one-time notice after a finished move that had something to move.
+ (BOOL)shouldShowSummary;
+ (void)markSummaryShown;

/// Backups moved from 0.7.0, relative to the library ("bundle/name"). They are
/// registered as legacy, never as made on this device (decision 28).
+ (NSArray<NSString *> *)movedLegacyBackups;

/// Tests: the old recycle bin folders to move from (the App Group's and the
/// app's own Library/SpaceLensTrash in a real run).
+ (void)setLegacyTrashRootsForTesting:(nullable NSArray<NSString *> *)roots;

@end

NS_ASSUME_NONNULL_END
