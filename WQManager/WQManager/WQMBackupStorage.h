#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Where WQManager keeps backups and everything that belongs to them. Every
/// other part of the app asks here instead of building paths of its own.
///
/// - The backup library is hidden in Application Support and excluded from
///   iCloud and computer backups.
/// - Restore journals, staging, the registry and the recycle bin stay hidden
///   and out of system backups too.
/// - Paths saved to disk (journals, operation records) go through
///   +storedPathForPath: so they survive a library move and a new container path.
@interface WQMBackupStorage : NSObject

/// Library/Application Support/WQManager.
@property (class, nonatomic, readonly) NSString *supportRoot;
@property (class, nonatomic, readonly) NSString *libraryPath;
@property (class, nonatomic, readonly) NSString *recoveryPath;
@property (class, nonatomic, readonly) NSString *stagingPath;
@property (class, nonatomic, readonly) NSString *registryPath;
@property (class, nonatomic, readonly) NSString *trashPath;

/// Where 0.7.0 kept backups and restore journals (Documents/AppBackups and
/// Documents/RestoreRecovery). Only the upgrade reads them.
@property (class, nonatomic, readonly) NSString *legacyLibraryPath;
@property (class, nonatomic, readonly) NSString *legacyRecoveryPath;

/// Every folder the file browser must not write into.
@property (class, nonatomic, readonly) NSArray<NSString *> *protectedRoots;

/// Creates the fixed folders and gives each its protection class and backup
/// exclusion. Cheap; safe to call on every launch.
+ (void)prepareDirectories;

/// A path to save: "backups:<relative>", "recovery:…", "staging:…" or "trash:…"
/// for anything inside those places; any other path unchanged.
+ (NSString *)storedPathForPath:(NSString *)path;
/// The current absolute path of a saved one. Also reads the absolute paths
/// 0.7.0 saved under Documents/AppBackups, Documents/RestoreRecovery and the
/// recycle bin's old SpaceLensTrash folder.
+ (NSString *)resolvedPathForStoredPath:(NSString *)stored;

/// Tests: a folder standing in for the app's home (holding Documents and
/// Library). The environment variable WQM_STORAGE_HOME does the same.
+ (void)setHomeForTesting:(nullable NSString *)home;

@end

NS_ASSUME_NONNULL_END
