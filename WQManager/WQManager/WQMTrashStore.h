//
//  WQMTrashStore.h
//  WQManager
//
//  The recycle bin. Deletions move items here instead of unlinking
//  them, so a mis-tap is recoverable until the user empties the bin.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTrashItem : NSObject

@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic) BOOL directory;
/// Where the item used to live. Nil for sessions recorded before manifests.
@property (nonatomic, copy, nullable) NSString *originalPath;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *containerPath;
@property (nonatomic) dev_t containerDevice;
@property (nonatomic) ino_t containerInode;
/// Apps that must be closed before the item goes back. Nil for records written
/// before this was stored; empty when no app is known to use the container.
@property (nonatomic, copy, nullable) NSArray<NSString *> *owners;
/// A whole backup moved here from the library: where it sat in the library
/// ("bundle/name", or "_encrypted/<BackupID>" for an old-format backup), so it
/// goes back into the library as it is now, wherever that is. Nil for
/// ordinary files.
@property (nonatomic, copy, nullable) NSString *backupRelativePath;
/// The backup is in the old, unsupported format (legacy manifest key
/// @"BackupEncrypted").
@property (nonatomic) BOOL backupUnsupportedFormat;
/// The backup's registry row as it was when it was moved here, put back on
/// restore once the fingerprint still matches. Nil when it had no row.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *backupRegistryEntry;
@property (nonatomic, readonly) BOOL isBackup;

@end

@interface WQMTrashSession : NSObject

@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *path;
/// Container directory the items were removed from, when the manifest is known.
@property (nonatomic, copy, nullable) NSString *sourcePath;
@property (nonatomic, strong) NSDate *createdAt;
@property (nonatomic, copy) NSArray<WQMTrashItem *> *items;
@property (nonatomic) unsigned long long totalBytes;

@end

/// Manifest keys of a backup item, written by WQMBackupArchiveService when a
/// backup is moved here and read back by +sessions.
extern NSString *const WQMTrashItemKindKey;
extern NSString *const WQMTrashItemKindBackup;
extern NSString *const WQMTrashItemBackupRelativePathKey;
extern NSString *const WQMTrashItemBackupUnsupportedFormatKey;
extern NSString *const WQMTrashItemBackupRegistryEntryKey;

/// Error codes of +restoreItem:error: (domain WQMTrashStoreErrorDomain).
extern NSString *const WQMTrashStoreErrorDomain;
typedef NS_ENUM(NSInteger, WQMTrashRestoreError) {
    WQMTrashRestoreErrorUnknownDestination = 1,
    WQMTrashRestoreErrorDestinationExists = 2,
    /// The recorded container is gone or is no longer the same directory.
    WQMTrashRestoreErrorContainerChanged = 3,
    /// The original folder is missing, outside the container, or reached through a link.
    WQMTrashRestoreErrorDestinationFolderUnavailable = 4,
    WQMTrashRestoreErrorItemMissing = 5,
    WQMTrashRestoreErrorCrossDevice = 6,
    WQMTrashRestoreErrorFailed = 7,
};

@interface WQMTrashStore : NSObject

+ (NSString *)rootPath;
+ (NSArray<WQMTrashSession *> *)sessions;
+ (unsigned long long)totalBytes;

/// Creates (and returns) a fresh session directory for a deletion from `level`.
+ (nullable NSString *)createSessionForLevel:(nullable NSString *)level;
/// Writes the recovery manifest atomically.
/// Each entry needs Name, Bytes and Directory keys.
+ (BOOL)recordSession:(NSString *)sessionPath
               source:(nullable NSString *)sourcePath
                items:(NSArray<NSDictionary<NSString *, id> *> *)items;

/// Writes all planned entries before moving anything. Listing the bin includes
/// only entries whose files actually reached the session.
+ (nullable NSString *)prepareSessionForLevel:(nullable NSString *)level
                                       source:(nullable NSString *)sourcePath
                                        items:(NSArray<NSDictionary<NSString *, id> *> *)items;
+ (void)discardEmptySessionAtPath:(NSString *)sessionPath;
/// Moves an item back. With a recorded container, the container must still be
/// the same directory (device and inode) and the destination folder is opened
/// below it without following links. Missing folders are never recreated, and an
/// existing item at the destination is never replaced. Checking the container's
/// identifier and that its apps are closed is the caller's job.
+ (BOOL)restoreItem:(WQMTrashItem *)item error:(NSError *_Nullable *_Nullable)error;
/// NO when the item is still in the bin afterwards (for example a folder whose
/// permissions do not let it be removed).
+ (BOOL)removeItem:(WQMTrashItem *)item;
/// NO when anything is left in the bin afterwards.
+ (BOOL)emptyAll;

@end

NS_ASSUME_NONNULL_END
