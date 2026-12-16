#import <Foundation/Foundation.h>
@class WQMFileCatalogCancellation;
NS_ASSUME_NONNULL_BEGIN

/// Metadata-only record of one app container at one moment. Directory sizes are
/// the sum of the regular files below them; nothing about file contents is kept.
@interface WQMDirectorySnapshot : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, strong) NSDate *capturedAt;
@property (nonatomic) unsigned long long containerDevice;
@property (nonatomic) unsigned long long containerInode;
@property (nonatomic) unsigned long long totalBytes;
@property (nonatomic) NSUInteger fileCount;
@property (nonatomic) NSUInteger directoryCount;
/// NO when the catalog could not read every entry; comparisons are then refused.
@property (nonatomic, getter=isComplete) BOOL complete;
@property (nonatomic) BOOL truncatedFiles;
@property (nonatomic) BOOL truncatedDirectories;
/// Rows of @[relativePath, bytes, fileCount], largest directories first, bounded.
@property (nonatomic, copy) NSArray<NSArray *> *directories;
/// Rows of @[relativePath, bytes, modifiedAt], largest files first, bounded.
@property (nonatomic, copy) NSArray<NSArray *> *files;

/// Returns nil when cancelled before the walk finished.
+ (nullable instancetype)captureRoot:(NSString *)root
                     bundleIdentifier:(NSString *)bundleIdentifier
                     containerDevice:(unsigned long long)device
                      containerInode:(unsigned long long)inode
                        cancellation:(WQMFileCatalogCancellation *)cancellation;

/// Both scans must be complete and share the same non-zero container identity.
/// A capped index still allows totals and comparisons where both sizes are known.
+ (nullable NSDictionary<NSString *, id> *)compareOlder:(WQMDirectorySnapshot *)older
                                                   newer:(WQMDirectorySnapshot *)newer;

/// Test hooks: lower the entry caps so truncation paths can be exercised.
+ (void)setEntryLimitsForTesting:(NSUInteger)files directories:(NSUInteger)directories;
+ (void)resetEntryLimits;
@end

/// One plist per app under Application Support/WQManager/DirectorySnapshots.
/// The newest six snapshots per app are kept; at most ten apps are retained.
@interface WQMDirectorySnapshotStore : NSObject
+ (BOOL)saveSnapshot:(WQMDirectorySnapshot *)snapshot;
+ (NSArray<WQMDirectorySnapshot *> *)snapshotsForBundleIdentifier:(NSString *)bundleIdentifier;
+ (nullable WQMDirectorySnapshot *)latestForBundleIdentifier:(NSString *)bundleIdentifier;
+ (void)removeSnapshotsForBundleIdentifier:(NSString *)bundleIdentifier;
+ (void)setStorageDirectoryForTesting:(nullable NSString *)directory;
+ (void)setLimitsForTesting:(NSUInteger)snapshotsPerApp maxApps:(NSUInteger)maxApps;
+ (void)resetLimits;
@end
NS_ASSUME_NONNULL_END
