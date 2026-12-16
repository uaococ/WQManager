#import <Foundation/Foundation.h>
#import "WQMBackupRegistry.h"

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMBackupStoreDidChangeNotification;

@interface WQMBackupRecord : NSObject

@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *scopeName;
@property (nonatomic, copy) NSString *scopeCode;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL protectedBackup;
@property (nonatomic) NSUInteger formatVersion;
@property (nonatomic, copy) NSArray<NSString *> *requestedParts;
@property (nonatomic, copy) NSArray<NSString *> *parts;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *partHashes;
@property (nonatomic, copy) NSString *systemVersion;
@property (nonatomic, strong) NSDate *createdAt;
@property (nonatomic) unsigned long long totalBytes;
// Size/mtime/inode/digest of the manifest captured when this record was loaded.
// Restore compares it against a fresh load to reuse the safety backup's hashes
// without re-reading every part.
@property (nonatomic, copy, nullable) NSString *manifestFingerprint;
/// A backup in the old format this version no longer opens (kept under the legacy
/// _encrypted/<BackupID> folder): the fields above come from the registry, not from
/// a manifest. It is listed so it can be deleted, and nothing else can be done with it.
@property (nonatomic) BOOL unsupportedFormat;
/// Checked against the registry each time the record is loaded.
@property (nonatomic) WQMBackupOrigin origin;
/// The RestoreID a safety backup was made for (manifest "SafetyFor"); nil otherwise.
/// Never trusted alone: a rollback also checks the registry (§9.3).
@property (nonatomic, copy, nullable) NSString *safetyFor;
/// The app container the backup was read from (manifest SourceDevice and SourceInode);
/// 0 when the manifest does not say.
@property (nonatomic) long long sourceDevice;
@property (nonatomic) unsigned long long sourceInode;
/// What the backup left out on purpose (manifest ExcludedPaths), such as a quick backup's
/// "Library/Caches": comparisons with the app's current data skip the same folders.
@property (nonatomic, copy) NSArray<NSString *> *excludedPaths;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
+ (nullable instancetype)recordAtPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;
/// A record from a manifest dictionary (a backup's manifest.plist), with the same
/// checks. `checkPayload` also checks the part folders on disk. Fingerprint and
/// origin are left to the caller.
+ (nullable instancetype)recordFromManifest:(NSDictionary *)manifest path:(NSString *)path
                               checkPayload:(BOOL)checkPayload error:(NSString *_Nullable *_Nullable)error;
/// An old-format backup as the list shows it, from the registry; a placeholder
/// when it is not registered. Nil when `path` is not one.
+ (nullable instancetype)unsupportedRecordAtPath:(NSString *)path;

@end

/// Every backup of one app, newest first. The backup screen lists one section
/// per group so several backups of the same app stay together.
@interface WQMBackupGroup : NSObject

@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSArray<WQMBackupRecord *> *backups;
@property (nonatomic, readonly) unsigned long long totalBytes;
@property (nonatomic, readonly) NSDate *latestAt;

@end

@interface WQMBackupStore : NSObject

+ (NSString *)backupRoot;
+ (NSArray<WQMBackupRecord *> *)allBackups;
/// Whether `path` is a backup in the old, unsupported format (the legacy
/// header.plist with Container = 1). Only used to list it for deletion.
+ (BOOL)isUnsupportedBackupAtPath:(NSString *)path;
/// SHA-256 (hex) of the legacy header.plist ‖ summary.enc: an old-format
/// backup's fingerprint, so the registry row can be matched to it.
+ (nullable NSString *)unsupportedFingerprintAtPath:(NSString *)path;
/// Registers a backup this app just wrote.
/// NO when it could not be recorded on disk.
+ (BOOL)registerBackup:(WQMBackupRecord *)record origin:(WQMBackupOrigin)origin safetyFor:(nullable NSString *)safetyFor;
/// Deletes a backup in the library: first out of it in one rename (into staging, which launch
/// housekeeping empties), then its registry row, then its files. An interruption leaves it
/// either whole and listed or out of the library, never half deleted in it.
+ (BOOL)removeBackupAtPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;
/// Backups moved in from 0.7.0 (library-relative "bundle/name") not yet registered
/// are registered as legacy (decision 28).
+ (void)adoptLegacyBackups:(NSArray<NSString *> *)relativePaths;
+ (BOOL)updateBackup:(WQMBackupRecord *)backup note:(NSString *)note
          protected:(BOOL)protectedBackup error:(NSError *_Nullable *_Nullable)error;
+ (void)setBackupRootForTesting:(nullable NSString *)root;

/// Groups records by Bundle ID, keeping each group's records newest first and
/// ordering the groups by their most recent backup.
+ (NSArray<WQMBackupGroup *> *)groupsForRecords:(NSArray<WQMBackupRecord *> *)records;

/// 内容校验时间。校验只读地比对清单与内容，不改备份；结果写在备份目录之外的
/// sidecar（backupRoot/.verification/<bundle>/<备份目录>.plist），这样
/// WQMBackupSelection 的「不允许未登记内容」检查仍然成立，manifest 也不会变。
+ (nullable NSDate *)contentVerifiedAtForPath:(NSString *)path;
+ (BOOL)recordContentVerifiedForPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;
/// 最近一次检查失败时不再返回旧的通过状态；上次通过时间仍留在 sidecar 中。
+ (nullable NSDate *)contentVerificationFailedAtForPath:(NSString *)path;
+ (BOOL)recordContentVerificationFailedForPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;

/// 列出 backupRoot 下无法通过 WQMBackupRecord 清单检查的备份目录。
/// 每项包含 path / name / reason；目录读不出来时返回空数组，不抛异常。
/// allBackups 的返回值不受影响。
+ (NSArray<NSDictionary<NSString *, id> *> *)anomalousBackups;

@end

NS_ASSUME_NONNULL_END

