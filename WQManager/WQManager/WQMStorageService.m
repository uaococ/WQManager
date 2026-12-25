#import "WQMStorageService.h"
#import "WQMBackupStore.h"
#import "WQAppsSupport.h"
#import "WQMSharedInbox.h"
#import "WQMBackupStorage.h"

BOOL WQMStorageReasonIsSafetyBackup(NSString *reason)
{
    return [reason isEqualToString:@"恢复前自动安全备份"] ||
           [reason isEqualToString:@"Automatic safety backup before restore"];
}

@implementation WQMStorageBreakdown
@end

@implementation WQMStorageService


+ (NSString *)backupRoot
{
    return WQMBackupStore.backupRoot;
}

/// Copies of interrupted backups. Since 0.7.1 they are made here rather than
/// next to the published backups.
+ (NSArray<NSString *> *)stagingLeftovers
{
    NSString *staging = WQMBackupStorage.stagingPath;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:staging error:nil] ?: @[]) {
        // @"Encrypt-" is a legacy staging prefix from older versions: its
        // leftovers are still counted and cleaned up as incomplete.
        if (([name hasPrefix:@"."] || [name hasPrefix:@"Encrypt-"]) && ![name isEqualToString:@".DS_Store"]) {
            [paths addObject:[staging stringByAppendingPathComponent:name]];
        }
    }
    return paths;
}

+ (NSString *)temporaryRoot
{
    return NSTemporaryDirectory();
}

+ (NSString *)cacheRoot
{
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory,
                                                                     NSUserDomainMask, YES);
    return paths.firstObject;
}

+ (BOOL)isTemporaryDirectoryName:(NSString *)name
{
    return [name hasPrefix:@"WQMImport-"] || [name hasPrefix:@"WQMExport-"] ||
           [name hasPrefix:@"WQMSharedImport-"];
}

+ (WQMStorageBreakdown *)breakdown
{
    WQMStorageBreakdown *breakdown = [WQMStorageBreakdown new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [self backupRoot];

    NSArray<NSString *> *bundleNames = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    for (NSString *bundleName in bundleNames) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;

        NSArray<NSString *> *children = [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[];
        for (NSString *child in children) {
            NSString *path = [bundlePath stringByAppendingPathComponent:child];
            unsigned long long bytes = WQMAppsSupportAllocatedBytes(path);
            if ([child hasPrefix:@"."]) {
                breakdown.incompleteBytes += bytes;
                breakdown.incompleteCount += 1;
                continue;
            }
            WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
            if (!record) {
                breakdown.invalidBytes += bytes;
                breakdown.invalidCount += 1;
                continue;
            }
            breakdown.backupBytes += bytes;
            breakdown.backupCount += 1;
            // The registry says which are safety backups, not the manifest's wording.
            if (record.origin == WQMBackupOriginSafety) {
                breakdown.safetyBytes += bytes;
                breakdown.safetyCount += 1;
            }
        }
    }

    for (NSString *path in [self stagingLeftovers]) {
        breakdown.incompleteBytes += WQMAppsSupportAllocatedBytes(path);
        breakdown.incompleteCount += 1;
    }
    NSString *temporaryRoot = [self temporaryRoot];
    NSArray<NSString *> *temporaryNames = [fm contentsOfDirectoryAtPath:temporaryRoot error:nil] ?: @[];
    for (NSString *name in temporaryNames) {
        if (![self isTemporaryDirectoryName:name]) continue;
        NSString *path = [temporaryRoot stringByAppendingPathComponent:name];
        breakdown.temporaryBytes += WQMAppsSupportAllocatedBytes(path);
        breakdown.temporaryCount += 1;
    }

    NSString *inbox = [WQMSharedInbox inboxPath];
    if (inbox.length) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:inbox error:nil] ?: @[]) {
            BOOL isBackup = [name.pathExtension caseInsensitiveCompare:@"wqbackup"] == NSOrderedSame;
            BOOL isIncoming = [name hasPrefix:@"."] && [name hasSuffix:@".incoming"];
            if (!isBackup && !isIncoming) continue;
            breakdown.temporaryBytes += WQMAppsSupportAllocatedBytes(
                [inbox stringByAppendingPathComponent:name]);
            breakdown.temporaryCount += 1;
        }
    }

    NSString *cacheRoot = [self cacheRoot];
    if (cacheRoot.length) breakdown.cacheBytes = WQMAppsSupportAllocatedBytes(cacheRoot);
    return breakdown;
}

+ (BOOL)cleanupWithOptions:(WQMStorageCleanupOptions)options
                   excluding:(NSSet<NSString *> *)protectedPaths
                  freedBytes:(unsigned long long *)freedBytes
                       error:(NSError **)error
{
    NSFileManager *fm = NSFileManager.defaultManager;
    __block NSError *firstError = nil;
    __block unsigned long long freedTotal = 0;
    BOOL (^removePath)(NSString *) = ^BOOL(NSString *path) {
        unsigned long long size = WQMAppsSupportAllocatedBytes(path);
        NSError *removeError = nil;
        if ([fm removeItemAtPath:path error:&removeError]) {
            freedTotal += size;
            return YES;
        }
        if (!firstError) firstError = removeError;
        return NO;
    };
    NSMutableSet<NSString *> *protected = [NSMutableSet set];
    for (NSString *path in protectedPaths) {
        if ([path isKindOfClass:NSString.class] && path.length) {
            [protected addObject:path.stringByStandardizingPath];
        }
    }

    unsigned long long freed = 0;
    NSString *root = [self backupRoot];
    NSError *rootError = nil;
    NSArray<NSString *> *bundleNames = [fm contentsOfDirectoryAtPath:root error:&rootError];
    if (!bundleNames) {
        // A missing root is simply empty; any other failure means the
        // contents are unknown, so nothing under it may be judged or deleted.
        if (rootError.code != NSFileReadNoSuchFileError && !firstError) firstError = rootError;
        bundleNames = @[];
    }
    for (NSString *bundleName in bundleNames) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;

        NSError *childrenError = nil;
        NSArray<NSString *> *children = [fm contentsOfDirectoryAtPath:bundlePath error:&childrenError];
        if (!children) {
            // Unreadable is not empty: leave this bundle entirely alone.
            if (!firstError) firstError = childrenError;
            continue;
        }
        for (NSString *child in children) {
            NSString *path = [bundlePath stringByAppendingPathComponent:child];
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            BOOL remove = NO;
            if ([child hasPrefix:@"."]) {
                remove = (options & WQMStorageCleanupIncomplete) != 0;
            } else if (![WQMBackupRecord recordAtPath:path error:nil]) {
                remove = (options & WQMStorageCleanupInvalid) != 0;
            }
            if (!remove) continue;
            removePath(path);
        }
        if (options != 0) {
            NSError *remainingError = nil;
            NSArray<NSString *> *remaining =
                [fm contentsOfDirectoryAtPath:bundlePath error:&remainingError];
            // Only a listing that succeeded and is empty proves the folder
            // is empty; a failed listing must never trigger the delete.
            if (remaining && remaining.count == 0) {
                [fm removeItemAtPath:bundlePath error:nil];
            }
        }
    }

    if (options & WQMStorageCleanupIncomplete) {
        for (NSString *path in [self stagingLeftovers]) {
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            removePath(path);
        }
    }

    NSString *temporaryRoot = [self temporaryRoot];
    if (temporaryRoot.length && (options & WQMStorageCleanupTemporary)) {
        NSArray<NSString *> *temporaryNames = [fm contentsOfDirectoryAtPath:temporaryRoot error:nil] ?: @[];
        for (NSString *name in temporaryNames) {
            if (![self isTemporaryDirectoryName:name]) continue;
            NSString *path = [temporaryRoot stringByAppendingPathComponent:name];
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            if ([name hasPrefix:@"WQMSharedImport-"]) {
                NSDate *modified = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
                if (![modified isKindOfClass:NSDate.class] ||
                    -modified.timeIntervalSinceNow < 300) {
                    continue;
                }
            }
            removePath(path);
        }
        unsigned long long inboxFreed = 0;
        [WQMSharedInbox purgeStaleItemsOlderThan:3600 freedBytes:&inboxFreed];
        freed += inboxFreed;
    }

    freed += freedTotal;
    if (freedBytes) *freedBytes = freed;
    if (firstError) {
        if (error) *error = firstError;
        return NO;
    }
    return YES;
}

+ (NSArray<WQMBackupRecord *> *)recordsInBackupRoot
{
    NSMutableArray<WQMBackupRecord *> *records = [NSMutableArray new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [self backupRoot];
    for (NSString *bundleName in [fm contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;
        for (NSString *child in [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[]) {
            if ([child hasPrefix:@"."]) continue;
            WQMBackupRecord *record = [WQMBackupRecord
                recordAtPath:[bundlePath stringByAppendingPathComponent:child] error:nil];
            if (record) [records addObject:record];
        }
    }
    // Old-format backups are not listed here: pruning safety backups must
    // never delete one on its own.
    return records;
}

+ (NSUInteger)pruneSafetyBackupsKeeping:(NSUInteger)keep
                              excluding:(NSSet<NSString *> *)protectedPaths
                            deletedBytes:(unsigned long long *)deletedBytes
{
    @synchronized(WQMBackupStore.class) {
        NSMutableSet<NSString *> *protected = [NSMutableSet set];
        for (NSString *path in protectedPaths) {
            if ([path isKindOfClass:NSString.class] && path.length) {
                [protected addObject:path.stringByStandardizingPath];
            }
        }

        NSMutableDictionary<NSString *, NSMutableArray<WQMBackupRecord *> *> *groups = [NSMutableDictionary new];
        for (WQMBackupRecord *record in [self recordsInBackupRoot]) {
            // Only what the registry holds as this device's safety backups: an imported backup
            // carrying the same wording (and a future date) neither counts nor pushes one out.
            if (record.origin != WQMBackupOriginSafety || record.protectedBackup) continue;
            NSMutableArray *group = groups[record.bundleIdentifier];
            if (!group) {
                group = [NSMutableArray new];
                groups[record.bundleIdentifier] = group;
            }
            [group addObject:record];
        }

        NSUInteger removed = 0;
        unsigned long long freed = 0;
        for (NSMutableArray<WQMBackupRecord *> *group in groups.allValues) {
            [group sortUsingComparator:^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
                return [b.createdAt compare:a.createdAt];
            }];
            for (NSUInteger index = keep; index < group.count; index++) {
                WQMBackupRecord *record = group[index];
                if ([protected containsObject:record.path.stringByStandardizingPath]) continue;
                freed += WQMAppsSupportAllocatedBytes(record.path);
                if ([WQMBackupStore removeBackupAtPath:record.path error:nil]) removed += 1;
            }
        }
        if (deletedBytes) *deletedBytes = freed;
        return removed;
    }
}


@end
