#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Where a backup came from.
typedef NS_ENUM(NSInteger, WQMBackupOrigin) {
    /// Not in the registry, or changed since it was registered: treated as imported.
    WQMBackupOriginUnverified = 0,
    /// Made by this app on this device.
    WQMBackupOriginLocal,
    /// Made by this app on this device before a restore; the only kind a rollback uses.
    WQMBackupOriginSafety,
    /// Imported or received from another device.
    WQMBackupOriginImported,
    /// Moved in from 0.7.0's Documents/AppBackups: shown and restorable as usual, but
    /// never a rollback source and never a safety backup (decision 28).
    WQMBackupOriginLegacy,
};

/// What the list shows for a backup without opening it.
@interface WQMBackupRegistryEntry : NSObject
/// Relative to the library: "bundle/name", or "_encrypted/<BackupID>" for a
/// backup in the old, unsupported format.
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic) WQMBackupOrigin origin;
@property (nonatomic, copy, nullable) NSString *safetyFor;
/// SHA-256 (hex) of manifest.plist, or of the legacy header files for an
/// old-format backup.
@property (nonatomic, copy) NSString *fingerprint;
/// A backup in the old format this version no longer opens; listed for deletion.
@property (nonatomic) BOOL unsupportedFormat;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *scopeCode;
@property (nonatomic, copy) NSString *scopeName;
@property (nonatomic, copy) NSArray<NSString *> *requestedParts;
@property (nonatomic, strong) NSDate *createdAt;
@property (nonatomic) unsigned long long totalBytes;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL protectedBackup;
/// The row as stored, for the recycle bin's manifest: a backup moved there
/// carries its row so restoring it puts the row back as it was.
- (NSDictionary<NSString *, id> *)dictionary;
+ (nullable instancetype)entryWithKey:(NSString *)key dictionary:(NSDictionary *)row;
@end

/// The registry of backups this app wrote, in Application Support where neither the
/// Files app, computers nor same-certificate apps can write. Each write goes to a
/// temporary file, is flushed and renamed in, and the previous version is kept.
@interface WQMBackupRegistry : NSObject

/// Both the current and the previous version were unreadable: every backup shows as
/// unverified until something is registered again.
@property (class, nonatomic, readonly) BOOL damaged;
/// What is loaded may lack recent entries: the current version was unreadable and the
/// previous one stood in (it predates the last write), or both were unreadable. A missing
/// entry then proves nothing; a rollback goes by the manifest and its place (decision 27).
@property (class, nonatomic, readonly) BOOL incomplete;
/// The last write reached the disk: what is loaded is what a relaunch will read.
@property (class, nonatomic, readonly) BOOL saved;

+ (nullable WQMBackupRegistryEntry *)entryForPath:(NSString *)path;
/// NO when the new version could not be written (the entry is still in memory).
+ (BOOL)registerEntry:(WQMBackupRegistryEntry *)entry;
+ (void)removeEntryForPath:(NSString *)path;
/// The registered origin when `fingerprint` still matches, else Unverified.
+ (WQMBackupOrigin)originForPath:(NSString *)path fingerprint:(nullable NSString *)fingerprint;

/// The content SHA-256 out of a WQAppsSupportFileFingerprint string.
+ (nullable NSString *)contentDigestOfFingerprint:(nullable NSString *)fingerprint;

/// Tests: the registry file to use.
+ (void)setPathForTesting:(nullable NSString *)path;

@end

NS_ASSUME_NONNULL_END
