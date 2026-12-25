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

/// Every folder the file browser must not write into.
@property (class, nonatomic, readonly) NSArray<NSString *> *protectedRoots;

/// Creates the fixed folders and gives each its protection class and backup
/// exclusion. Cheap; safe to call on every launch.
+ (void)prepareDirectories;

/// A path to save: "backups:<relative>", "recovery:…", "staging:…" or "trash:…"
/// for anything inside those places; any other path unchanged.
+ (NSString *)storedPathForPath:(NSString *)path;
/// The current absolute path of a saved one.
+ (NSString *)resolvedPathForStoredPath:(NSString *)stored;

@end

NS_ASSUME_NONNULL_END
