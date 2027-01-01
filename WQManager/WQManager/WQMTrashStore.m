//
//  WQMTrashStore.m
//  WQManager
//

#import "WQMTrashStore.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMBackupStorage.h"
#import "WQMFileCopy.h"
#import "WQAccess.h"
#include <sys/stat.h>
#include <stdio.h>
#include <unistd.h>

NSString *const WQMTrashStoreErrorDomain = @"WQMTrash";

static NSString *const kWQMTrashManifest = @"manifest.plist";
static NSString *const kWQMTrashManifestSource = @"Source";
static NSString *const kWQMTrashManifestCreated = @"Created";
static NSString *const kWQMTrashManifestItems = @"Items";
static NSString *const kWQMTrashItemName = @"Name";
static NSString *const kWQMTrashItemDisplayName = @"DisplayName";
static NSString *const kWQMTrashItemOriginalPath = @"OriginalPath";
static NSString *const kWQMTrashItemBundleIdentifier = @"BundleID";
static NSString *const kWQMTrashItemContainerPath = @"Container";
static NSString *const kWQMTrashItemContainerDevice = @"ContainerDevice";
static NSString *const kWQMTrashItemContainerInode = @"ContainerInode";
static NSString *const kWQMTrashItemBytes = @"Bytes";
static NSString *const kWQMTrashItemDirectory = @"Directory";
static NSString *const kWQMTrashItemOwners = @"Owners";
NSString *const WQMTrashItemKindKey = @"Kind";
NSString *const WQMTrashItemKindBackup = @"backup";
NSString *const WQMTrashItemBackupRelativePathKey = @"BackupRelativePath";
NSString *const WQMTrashItemBackupRegistryEntryKey = @"BackupRegistryEntry";

/// One name inside a folder: never a path, so it cannot lead out of the folder.
static BOOL WQMTrashLeafValid(NSString *leaf)
{
    return leaf.length && ![leaf isEqualToString:@"."] && ![leaf isEqualToString:@".."] &&
        [leaf rangeOfString:@"/"].location == NSNotFound && [leaf rangeOfString:@"\0"].location == NSNotFound;
}

/// Manifest values are untrusted plist data: only NSNumber may answer
/// numeric questions. A string/array/dictionary in a numeric field is
/// treated as absent instead of crashing on an unrecognised selector.
static NSNumber *WQMTrashNumber(id value)
{
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static NSString *WQMTrashCanonical(NSString *path)
{
    NSString *canonical = WQCanonicalVarPath(path.stringByStandardizingPath);
    while (canonical.length > 1 && [canonical hasSuffix:@"/"]) {
        canonical = [canonical substringToIndex:canonical.length - 1];
    }
    return canonical;
}

/// The two components below the trash root for a stored item
/// ("<session>/<leaf>"), or nil when the path is anywhere else. A crafted
/// manifest or item must never make delete/restore act outside the bin.
static NSArray<NSString *> *WQMTrashStoredComponents(NSString *path, NSString *rootPath)
{
    if (!path.length || !rootPath.length) return nil;
    NSString *relative = WQRelativePathInside(WQMTrashCanonical(rootPath),
                                              WQMTrashCanonical(path));
    NSArray<NSString *> *parts = relative.pathComponents;
    if (parts.count != 2 || !WQMTrashLeafValid(parts[0]) ||
        !WQMTrashLeafValid(parts[1]) ||
        [parts[1] isEqualToString:kWQMTrashManifest]) return nil;
    return parts;
}

static BOOL WQMTrashSessionIsRealDirectory(NSString *sessionPath)
{
    struct stat st;
    return lstat(sessionPath.fileSystemRepresentation, &st) == 0 &&
        S_ISDIR(st.st_mode);
}

@implementation WQMTrashItem

- (BOOL)isBackup
{
    return self.backupRelativePath.length > 0;
}

@end

@implementation WQMTrashSession
@end

@implementation WQMTrashStore

+ (NSString *)rootPath
{
    // In the app's own sandbox since 0.7.1: other apps signed with the same
    // certificate can open the App Group.
    return WQMBackupStorage.trashPath;
}

+ (nullable NSString *)createSessionForLevel:(nullable NSString *)level
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    [manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];

    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *leaf = level.lastPathComponent.length ? level.lastPathComponent : @"container";
    NSString *name = [NSString stringWithFormat:@"%@-%@", [stamp stringFromDate:NSDate.date], leaf];
    NSString *path = [root stringByAppendingPathComponent:name];
    NSInteger suffix = 2;
    while ([manager fileExistsAtPath:path]) {
        path = [root stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-%ld", name, (long)suffix]];
        suffix += 1;
    }
    if (![manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return nil;
    }
    return path;
}

+ (BOOL)recordSession:(NSString *)sessionPath
               source:(nullable NSString *)sourcePath
                items:(NSArray<NSDictionary<NSString *, id> *> *)items
{
    if (!sessionPath.length) return NO;
    NSDictionary *manifest = @{
        kWQMTrashManifestSource: sourcePath ?: @"",
        kWQMTrashManifestCreated: [NSDate date],
        kWQMTrashManifestItems: items ?: @[],
    };
    return [manifest writeToFile:[sessionPath stringByAppendingPathComponent:kWQMTrashManifest]
                       atomically:YES];
}

+ (nullable NSString *)prepareSessionForLevel:(nullable NSString *)level
                                       source:(nullable NSString *)sourcePath
                                        items:(NSArray<NSDictionary<NSString *, id> *> *)items
{
    if (!items.count) return nil;
    NSString *session = [self createSessionForLevel:level];
    if (!session) return nil;
    if (![self recordSession:session source:sourcePath items:items]) {
        [self discardEmptySessionAtPath:session];
        return nil;
    }
    return session;
}

+ (void)discardEmptySessionAtPath:(NSString *)sessionPath
{
    NSString *relative = WQRelativePathInside(WQMTrashCanonical([self rootPath]),
                                              WQMTrashCanonical(sessionPath ?: @""));
    if (!relative || relative.pathComponents.count != 1 ||
        !WQMTrashLeafValid(relative) ||
        !WQMTrashSessionIsRealDirectory(sessionPath)) return;
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:sessionPath error:NULL];
    if (!entries) return;
    if ([entries isEqualToArray:@[kWQMTrashManifest]]) {
        NSString *manifest = [sessionPath stringByAppendingPathComponent:kWQMTrashManifest];
        struct stat st;
        if (lstat(manifest.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return;
        if (unlink(manifest.fileSystemRepresentation) != 0) return;
    } else if (entries.count) {
        return;
    }
    (void)rmdir(sessionPath.fileSystemRepresentation);
}

+ (NSArray<WQMTrashSession *> *)sessions
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:root error:NULL] ?: @[];
    NSMutableArray<WQMTrashSession *> *sessions = [NSMutableArray new];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        if (!WQMTrashLeafValid(name)) continue;
        NSString *path = [root stringByAppendingPathComponent:name];
        // lstat, not fileExists: a symlinked session would list (and later
        // delete/restore) files outside the bin.
        if (!WQMTrashSessionIsRealDirectory(path)) continue;

        WQMTrashSession *session = [WQMTrashSession new];
        session.name = name;
        session.path = path;
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        id created = attributes[NSFileCreationDate];
        id modified = attributes[NSFileModificationDate];
        session.createdAt = [created isKindOfClass:NSDate.class] ? created
            : [modified isKindOfClass:NSDate.class] ? modified : NSDate.date;

        id manifestObject = [NSDictionary dictionaryWithContentsOfFile:
                             [path stringByAppendingPathComponent:kWQMTrashManifest]];
        NSDictionary *manifest = [manifestObject isKindOfClass:NSDictionary.class]
            ? manifestObject : nil;
        NSString *source = manifest[kWQMTrashManifestSource];
        session.sourcePath = [source isKindOfClass:NSString.class] && [source length] ? source : nil;
        NSArray *entries = [manifest[kWQMTrashManifestItems] isKindOfClass:NSArray.class]
            ? manifest[kWQMTrashManifestItems] : nil;

        NSMutableArray<WQMTrashItem *> *items = [NSMutableArray new];
        unsigned long long total = 0;
        if (entries) {
            for (id entry in entries) {
                if (![entry isKindOfClass:NSDictionary.class]) continue;
                NSString *itemName = entry[kWQMTrashItemName];
                // The manifest sits in a container the share extension can also
                // write to. A name that is a path could point outside the bin.
                if (![itemName isKindOfClass:NSString.class] || !WQMTrashLeafValid(itemName)) continue;
                WQMTrashItem *item = [WQMTrashItem new];
                NSString *displayName = entry[kWQMTrashItemDisplayName];
                item.name = [displayName isKindOfClass:NSString.class] && displayName.length ? displayName : itemName;
                item.path = [path stringByAppendingPathComponent:itemName];
                item.directory = WQMTrashNumber(entry[kWQMTrashItemDirectory]).boolValue;
                item.bytes = WQMTrashNumber(entry[kWQMTrashItemBytes]).unsignedLongLongValue;
                NSString *original = entry[kWQMTrashItemOriginalPath];
                item.originalPath = [original isKindOfClass:NSString.class] && original.length
                    ? original
                    : session.sourcePath ? [session.sourcePath stringByAppendingPathComponent:itemName] : nil;
                NSString *bundleIdentifier = entry[kWQMTrashItemBundleIdentifier];
                NSString *container = entry[kWQMTrashItemContainerPath];
                item.bundleIdentifier = [bundleIdentifier isKindOfClass:NSString.class] ? bundleIdentifier : nil;
                item.containerPath = [container isKindOfClass:NSString.class] && container.isAbsolutePath ? container : nil;
                item.containerDevice = (dev_t)WQMTrashNumber(entry[kWQMTrashItemContainerDevice]).unsignedLongLongValue;
                item.containerInode = (ino_t)WQMTrashNumber(entry[kWQMTrashItemContainerInode]).unsignedLongLongValue;
                if ([entry[WQMTrashItemKindKey] isEqual:WQMTrashItemKindBackup]) {
                    NSString *relative = entry[WQMTrashItemBackupRelativePathKey];
                    // Two leaves inside the library ("bundle/name"), never a path out of it.
                    NSArray<NSString *> *parts = [relative isKindOfClass:NSString.class]
                        ? relative.pathComponents : @[];
                    if (parts.count == 2 && WQMTrashLeafValid(parts[0]) && WQMTrashLeafValid(parts[1])) {
                        item.backupRelativePath = relative;
                        NSDictionary *row = entry[WQMTrashItemBackupRegistryEntryKey];
                        item.backupRegistryEntry = [row isKindOfClass:NSDictionary.class] ? row : nil;
                    }
                }
                id ownerList = entry[kWQMTrashItemOwners];
                if ([ownerList isKindOfClass:NSArray.class]) {
                    NSMutableArray<NSString *> *owners = [NSMutableArray new];
                    for (id owner in ownerList) {
                        if ([owner isKindOfClass:NSString.class] && [owner length]) [owners addObject:owner];
                    }
                    item.owners = owners;
                }
                if (![manager fileExistsAtPath:item.path]) continue;
                total += item.bytes;
                [items addObject:item];
            }
        } else {
            // Session recorded before manifests existed: list whatever is there
            // and let the user delete it, but do not guess where it came from.
            NSArray<NSString *> *children = [manager contentsOfDirectoryAtPath:path error:NULL] ?: @[];
            for (NSString *child in children) {
                if ([child isEqualToString:kWQMTrashManifest] || [child hasPrefix:@"."]) continue;
                WQMTrashItem *item = [WQMTrashItem new];
                item.name = child;
                item.path = [path stringByAppendingPathComponent:child];
                BOOL childDirectory = NO;
                if (![manager fileExistsAtPath:item.path isDirectory:&childDirectory]) continue;
                item.directory = childDirectory;
                item.bytes = childDirectory
                    ? WQMAppsSupportAllocatedBytes(item.path)
                    : WQMAppsSupportAllocatedBytes(item.path);
                total += item.bytes;
                [items addObject:item];
            }
        }
        if (!items.count) continue;
        session.items = items;
        session.totalBytes = total;
        [sessions addObject:session];
    }
    [sessions sortUsingComparator:^NSComparisonResult(WQMTrashSession *a, WQMTrashSession *b) {
        return [b.createdAt compare:a.createdAt];
    }];
    return sessions;
}


+ (unsigned long long)totalBytes
{
    unsigned long long total = 0;
    for (WQMTrashSession *session in [self sessions]) total += session.totalBytes;
    return total;
}

static BOOL WQMTrashFail(NSError *_Nullable *_Nullable error, WQMTrashRestoreError code, NSString *reason)
{
    if (error) {
        *error = [NSError errorWithDomain:WQMTrashStoreErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: reason}];
    }
    return NO;
}

/// Cross-volume leg of a restore: the bin and the original folder sit on
/// different volumes, so no rename can carry the item back. It is copied
/// into the destination folder under a staging name and verified entry by
/// entry, renamed onto its original name inside that folder, and the bin
/// copy is removed last. Every failure keeps the bin copy and leaves no
/// staging copy behind; if removing the bin copy fails after the item has
/// landed, the landed copy is removed again rather than leaving two.
/// Returns 0 on success, otherwise the restore error to report. The caller
/// owns both directory descriptors.
+ (WQMTrashRestoreError)restoreCrossVolumeItemWithFolderGrantHeld:(WQMTrashItem *)item
                                   fromSession:(int)session
                                    storedLeaf:(NSString *)storedLeaf
                                      toParent:(int)parent
                                        folder:(NSString *)folder
                                          leaf:(NSString *)leaf
{
    struct stat stored;
    if (fstatat(session, storedLeaf.fileSystemRepresentation, &stored, AT_SYMLINK_NOFOLLOW) != 0) {
        return errno == ENOENT ? WQMTrashRestoreErrorItemMissing : WQMTrashRestoreErrorFailed;
    }
    NSString *stageLeaf = [@".wqm-restore-stage-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *stagePath = [folder stringByAppendingPathComponent:stageLeaf];
    int copyError = 0;
    if (!WQMCopyItemVerified(item.path, stagePath, &copyError)) {
        return WQMTrashRestoreErrorFailed;
    }
    // The staging copy must be the one inside the opened destination
    // folder, not something a swapped path above it redirected elsewhere,
    // and the bin item must still be the one that was copied.
    struct stat staged;
    struct stat stagedByPath;
    struct stat storedNow;
    if (fstatat(parent, stageLeaf.fileSystemRepresentation, &staged, AT_SYMLINK_NOFOLLOW) != 0 ||
        lstat(WQMExactPath(stagePath), &stagedByPath) != 0 ||
        !WQSameObject(&staged, &stagedByPath) ||
        fstatat(session, storedLeaf.fileSystemRepresentation, &storedNow, AT_SYMLINK_NOFOLLOW) != 0 ||
        !WQSameObject(&stored, &storedNow)) {
        WQMRemoveItemAtPath(stagePath);
        return WQMTrashRestoreErrorFailed;
    }
    // RENAME_EXCL: an item that appeared at the destination meanwhile is
    // never replaced.
    if (renameatx_np(parent, stageLeaf.fileSystemRepresentation,
                     parent, leaf.fileSystemRepresentation, RENAME_EXCL) != 0) {
        int err = errno;
        WQMRemoveItemAtPath(stagePath);
        return err == EEXIST ? WQMTrashRestoreErrorDestinationExists
                             : WQMTrashRestoreErrorFailed;
    }
    if (!WQMRemoveItemAtPath(item.path)) {
        WQMRemoveItemAtPath([folder stringByAppendingPathComponent:leaf]);
        return WQMTrashRestoreErrorFailed;
    }
    WQSyncDirectory(parent);
    WQSyncDirectory(session);
    return 0;
}

/// The copy writes into the destination folder and may have to remove the
/// landed copy again: borrow that folder's grant for the whole leg, as
/// writes ask for the file's own folder first (a container-root grant alone
/// need not reach a folder levels below it). A failed borrow does not stop
/// the leg; the copy itself reports the real failure.
+ (WQMTrashRestoreError)restoreCrossVolumeItem:(WQMTrashItem *)item
                                   fromSession:(int)session
                                    storedLeaf:(NSString *)storedLeaf
                                      toParent:(int)parent
                                        folder:(NSString *)folder
                                          leaf:(NSString *)leaf
{
    BOOL borrowed = folder.length && wq_grant_acquire(folder);
    WQMTrashRestoreError failure =
        [self restoreCrossVolumeItemWithFolderGrantHeld:item
                                             fromSession:session
                                              storedLeaf:storedLeaf
                                                toParent:parent
                                                  folder:folder
                                                    leaf:leaf];
    if (borrowed) wq_grant_release(folder);
    return failure;
}

+ (BOOL)restoreItemWithFolderGrantHeld:(WQMTrashItem *)item error:(NSError *_Nullable *_Nullable)error
{
    if (!item.originalPath.length || !item.originalPath.isAbsolutePath) {
        return WQMTrashFail(error, WQMTrashRestoreErrorUnknownDestination, @"unknown destination");
    }
    NSString *leaf = item.originalPath.lastPathComponent;
    NSString *storedLeaf = item.path.lastPathComponent;
    if (!WQMTrashLeafValid(leaf) || !WQMTrashLeafValid(storedLeaf)) {
        return WQMTrashFail(error, WQMTrashRestoreErrorUnknownDestination, @"unknown destination");
    }
    NSString *folder = item.originalPath.stringByDeletingLastPathComponent;
    // The stored item must be exactly one leaf inside one session inside
    // the bin, and the destination must not be the bin itself or backup
    // storage. This applies with or without a recorded container
    // identity: an old record is not a licence to plant a file there.
    NSArray<NSString *> *stored = WQMTrashStoredComponents(item.path, [self rootPath]);
    if (!stored ||
        wq_is_backup_storage_path(item.originalPath) ||
        WQRelativePathInside(WQMTrashCanonical([self rootPath]),
                             WQMTrashCanonical(item.originalPath)) != nil) {
        return WQMTrashFail(error, WQMTrashRestoreErrorUnknownDestination, @"unknown destination");
    }

    // The destination folder is opened, never created: a folder that is gone
    // was deleted on purpose, and rebuilding it would put data where no app
    // expects it.
    int parent = -1;
    if (item.containerPath.length) {
        int root = WQOpenDirectoryNoLinks(item.containerPath);
        struct stat st;
        if (root < 0 || fstat(root, &st) != 0 || !S_ISDIR(st.st_mode) ||
            st.st_dev != item.containerDevice || st.st_ino != item.containerInode) {
            if (root >= 0) close(root);
            return WQMTrashFail(error, WQMTrashRestoreErrorContainerChanged, @"container changed");
        }
        NSString *relative = WQRelativePathInside(item.containerPath, folder);
        parent = relative ? WQOpenDirectoryBelow(root, relative) : -1;
        close(root);
    } else {
        parent = WQOpenDirectoryNoLinks(folder);
    }
    if (parent < 0) {
        return WQMTrashFail(error, WQMTrashRestoreErrorDestinationFolderUnavailable, @"destination folder unavailable");
    }
    struct stat existing;
    if (fstatat(parent, leaf.fileSystemRepresentation, &existing, AT_SYMLINK_NOFOLLOW) == 0) {
        close(parent);
        return WQMTrashFail(error, WQMTrashRestoreErrorDestinationExists, @"destination exists");
    }
    int trashRoot = WQOpenDirectoryNoLinks([self rootPath]);
    int session = trashRoot >= 0 ? WQOpenDirectoryBelow(trashRoot, stored[0]) : -1;
    if (trashRoot >= 0) close(trashRoot);
    if (session < 0) {
        close(parent);
        return WQMTrashFail(error, WQMTrashRestoreErrorItemMissing, @"item missing");
    }
    // Same volume: one rename, RENAME_EXCL closing the window between the
    // check above and the move. Another volume (EXDEV — the bin in our own
    // sandbox against a system container): the verified-copy leg above.
    if (renameatx_np(session, storedLeaf.fileSystemRepresentation,
                     parent, leaf.fileSystemRepresentation, RENAME_EXCL) != 0) {
        int err = errno;
        if (err == EXDEV) {
            WQMTrashRestoreError failure = [self restoreCrossVolumeItem:item
                                                            fromSession:session
                                                             storedLeaf:storedLeaf
                                                               toParent:parent
                                                                 folder:folder
                                                                   leaf:leaf];
            close(session);
            close(parent);
            if (failure) return WQMTrashFail(error, failure, @"cross-volume restore failed");
            [self removeEmptySessionDirectoriesForItem:item];
            return YES;
        }
        close(session);
        close(parent);
        if (err == EEXIST) return WQMTrashFail(error, WQMTrashRestoreErrorDestinationExists, @"destination exists");
        if (err == ENOENT) return WQMTrashFail(error, WQMTrashRestoreErrorItemMissing, @"item missing");
        return WQMTrashFail(error, WQMTrashRestoreErrorFailed, [NSString stringWithUTF8String:strerror(err)] ?: @"failed");
    }
    WQSyncDirectory(parent);
    close(session);
    close(parent);
    [self removeEmptySessionDirectoriesForItem:item];
    return YES;
}

/// Opening the destination folder reads inside it: borrow its grant (and
/// the container root's, when recorded) for the whole restore, as delete
/// and export do for their folder. Without this an evicted grant makes
/// the folder unopenable and the restore reports it as gone. A failed
/// borrow does not stop the restore; opening reports the real failure.
+ (BOOL)restoreItem:(WQMTrashItem *)item error:(NSError *_Nullable *_Nullable)error
{
    NSString *folder = item.originalPath.stringByDeletingLastPathComponent;
    if (!folder.length) return [self restoreItemWithFolderGrantHeld:item error:error];
    NSMutableArray<NSString *> *required = [NSMutableArray new];
    if (item.containerPath.length) [required addObject:item.containerPath];
    if (![required containsObject:folder]) [required addObject:folder];
    NSMutableArray<NSString *> *borrowed = [NSMutableArray new];
    for (NSString *path in required) {
        if (!wq_grant_acquire(path)) {
            for (NSString *held in [borrowed reverseObjectEnumerator]) wq_grant_release(held);
            return WQMTrashFail(error, WQMTrashRestoreErrorDestinationFolderUnavailable,
                                @"destination folder unavailable");
        }
        [borrowed addObject:path];
    }
    @try {
        return [self restoreItemWithFolderGrantHeld:item error:error];
    } @finally {
        for (NSString *path in [borrowed reverseObjectEnumerator]) wq_grant_release(path);
    }
}

+ (void)removeEmptySessionDirectoriesForItem:(WQMTrashItem *)item
{
    NSArray<NSString *> *stored = WQMTrashStoredComponents(item.path, [self rootPath]);
    if (!stored) return;
    NSString *directory = [[self rootPath] stringByAppendingPathComponent:stored[0]];
    if (!WQMTrashSessionIsRealDirectory(directory)) return;
    NSError *listError = nil;
    NSArray<NSString *> *left = [NSFileManager.defaultManager
        contentsOfDirectoryAtPath:directory error:&listError];
    if (!left) return;   // unknown contents: delete nothing
    NSMutableArray<NSString *> *real = [NSMutableArray new];
    for (NSString *name in left) {
        if (![name hasPrefix:@"."]) [real addObject:name];
    }
    if (real.count == 1 && [real.firstObject isEqualToString:kWQMTrashManifest]) {
        // Unlink the manifest and rmdir the session: rmdir refuses a
        // non-empty folder, so anything that appeared meanwhile survives
        // instead of being removed recursively.
        NSString *manifest = [directory stringByAppendingPathComponent:kWQMTrashManifest];
        struct stat st;
        if (lstat(manifest.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode) &&
            unlink(manifest.fileSystemRepresentation) == 0) {
            (void)rmdir(directory.fileSystemRepresentation);
        }
    } else if (real.count == 0 && left.count == 0) {
        (void)rmdir(directory.fileSystemRepresentation);
    }
}

+ (BOOL)removeItem:(WQMTrashItem *)item
{
    NSArray<NSString *> *stored = WQMTrashStoredComponents(item.path, [self rootPath]);
    if (!stored) return NO;
    NSString *sessionPath = [[self rootPath] stringByAppendingPathComponent:stored[0]];
    if (!WQMTrashSessionIsRealDirectory(sessionPath)) return NO;
    NSString *path = [sessionPath stringByAppendingPathComponent:stored[1]];
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return errno == ENOENT;
    BOOL removed;
    if (S_ISLNK(st.st_mode)) {
        // Delete the link itself, never what it points at.
        removed = unlink(path.fileSystemRepresentation) == 0;
    } else {
        removed = [NSFileManager.defaultManager removeItemAtPath:path error:NULL] ||
            (lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT);
    }
    if (removed) [self removeEmptySessionDirectoriesForItem:item];
    return removed;
}

+ (BOOL)emptyAll
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    NSError *listError = nil;
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:root error:&listError];
    if (!names) return listError.code == NSFileReadNoSuchFileError;
    BOOL emptied = YES;
    for (NSString *name in names) {
        if (!WQMTrashLeafValid(name)) { emptied = NO; continue; }
        NSString *path = [root stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0) {
            if (errno != ENOENT) emptied = NO;
            continue;
        }
        BOOL removed = S_ISLNK(st.st_mode)
            ? unlink(path.fileSystemRepresentation) == 0
            : [manager removeItemAtPath:path error:NULL];
        if (!removed &&
            !(lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT)) emptied = NO;
    }
    return emptied;
}

@end
