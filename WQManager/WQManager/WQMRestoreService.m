#import "WQMBackupStorage.h"
#import "WQMRestoreService.h"
#import "WQMAppModel.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQMStorageService.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQMBackupSelection.h"
#import "WQAccessSafety.h"

#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *gWQMRecoveryRoot;
static NSString *const kWQMRestoreFormat = @"WQMRestoreJournal";

static NSString *WQMRestoreDirectory(void)
{
    if (gWQMRecoveryRoot) return gWQMRecoveryRoot;
    return WQMBackupStorage.recoveryPath;
}

/// Journals save backup paths relative to the library (WQMBackupStorage), so a
/// library moved by the Files app setting, or a new container path after an
/// update, still finds them. Readers get absolute paths.
static NSString *const kWQMJournalBackupKeys[] = {@"SourceBackup", @"SafetyBackup"};

static NSArray<NSDictionary *> *WQMRestoreJournals(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = WQMRestoreDirectory();
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray<NSDictionary *> *journals = [NSMutableArray new];
    for (NSString *name in [fm contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
        if (![name.pathExtension isEqualToString:@"plist"]) continue;
        NSString *path = [root stringByAppendingPathComponent:name];
        NSDictionary *journal = [NSDictionary dictionaryWithContentsOfFile:path];
        if (![journal isKindOfClass:NSDictionary.class] ||
            ![journal[@"Format"] isEqualToString:kWQMRestoreFormat]) {
            [journals addObject:@{@"JournalPath": path, @"State": @"Invalid"}];
            continue;
        }
        {
            NSMutableDictionary *copy = [journal mutableCopy];
            copy[@"JournalPath"] = path;
            for (NSUInteger index = 0; index < 2; index++) {
                id value = copy[kWQMJournalBackupKeys[index]];
                if ([value isKindOfClass:NSString.class] && [value length]) {
                    copy[kWQMJournalBackupKeys[index]] = [WQMBackupStorage resolvedPathForStoredPath:value];
                }
            }
            [journals addObject:copy];
        }
    }
    return journals;
}

static BOOL WQMRestoreSyncDirectory(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    BOOL synced = (fsync(fd) == 0);
    close(fd);
    return synced;
}

static BOOL WQMRestoreRemoveJournal(NSString *path)
{
    if (!path.length) return YES;
    if (unlink(path.fileSystemRepresentation) != 0 && errno != ENOENT) return NO;
    return WQMRestoreSyncDirectory(path.stringByDeletingLastPathComponent);
}

static BOOL WQMRestoreWriteJournal(NSDictionary *journal, NSString *path, NSError **error)
{
    if (![NSPropertyListSerialization propertyList:journal isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
        if (error) *error = [NSError errorWithDomain:@"WQMRestoreService" code:20
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                           WQML(@"RESTORE_ERROR_INVALID_JOURNAL",
                                                                @"恢复日志格式无效")}];
        return NO;
    }
    NSError *serializationError = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:journal
                                                               format:NSPropertyListBinaryFormat_v1_0
                                                              options:0
                                                                error:&serializationError];
    if (!data) {
        if (error) *error = serializationError;
        return NO;
    }
    NSString *directory = path.stringByDeletingLastPathComponent;
    NSString *temporary = [directory stringByAppendingPathComponent:
                           [NSString stringWithFormat:@".%@.journal", NSUUID.UUID.UUIDString]];
    int fd = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                           [NSString stringWithFormat:
                                                            WQML(@"RESTORE_ERROR_JOURNAL_WRITE",
                                                                 @"无法写入恢复日志（errno %d）"), errno]}];
        return NO;
    }
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0;
    BOOL written = YES;
    int failureErrno = 0;
    while (offset < data.length) {
        ssize_t count = write(fd, bytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { written = NO; failureErrno = errno; break; }
        offset += (NSUInteger)count;
    }
    // Past the drive's cache too: the journal is what a rollback relies on.
    if (written && fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0) { written = NO; failureErrno = errno; }
    close(fd);
    if (written && rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        written = NO;
        failureErrno = errno;
    }
    if (!written) {
        unlink(temporary.fileSystemRepresentation);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failureErrno
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                           [NSString stringWithFormat:
                                                            WQML(@"RESTORE_ERROR_JOURNAL_WRITE",
                                                                 @"无法写入恢复日志（errno %d）"), failureErrno]}];
        return NO;
    }
    if (!WQMRestoreSyncDirectory(directory)) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                           WQML(@"RESTORE_ERROR_JOURNAL_SYNC",
                                                                @"无法将恢复日志写入磁盘")}];
        return NO;
    }
    return YES;
}

static BOOL WQMRestoreAllowedPart(NSString *part)
{
    return [WQMBackupSelection isAllowedPath:part];
}

/// Names directly under `part` the backup left out on purpose (a quick backup's
/// Library/Caches): the app's current data is compared with the backup without them,
/// or a quick backup would never match the app it came from.
static NSSet<NSString *> *WQMRestoreExcludedNames(NSArray<NSString *> *excludedPaths, NSString *part)
{
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    NSString *prefix = [part stringByAppendingString:@"/"];
    for (NSString *path in excludedPaths) {
        if (![path isKindOfClass:NSString.class] || ![path hasPrefix:prefix]) continue;
        NSString *rest = [path substringFromIndex:prefix.length];
        if (rest.length && ![rest containsString:@"/"]) [names addObject:rest];
    }
    return names;
}


static BOOL WQMRestoreValidateApp(WQMAppModel *app, BOOL readOnly, NSString **reason)
{
    if (!WQAppsSupportBundleIDValid(app.bundleIdentifier) ||
        !app.accessAvailable || !app.identityKnown) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_TARGET_INVALID",
                                   @"目标 App 缺少有效 Bundle ID、访问权限或容器身份");
        return NO;
    }
    struct stat current = {0};
    if (!wq_stat(app.containerPath, &current) || !S_ISDIR(current.st_mode) ||
        current.st_dev != app.containerDevice || current.st_ino != app.containerInode) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_CONTAINER_CHANGED",
                                   @"目标 App 容器在扫描后发生变化");
        return NO;
    }
    NSString *label = wq_container_label(app.containerPath);
    if (![label isEqualToString:app.bundleIdentifier]) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_ID_MISMATCH",
                                   @"目标 App 的容器标识不再匹配");
        return NO;
    }
    if (readOnly) {
        int readable = WQOpenDirectoryNoLinks(app.containerPath);
        if (readable >= 0) {
            close(readable);
            return YES;
        }
    }
    if (!wq_grant(app.containerPath)) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_GRANT_FAILED",
                                   @"无法取得目标 App 的访问权限");
        return NO;
    }
    return YES;
}

/// Checks a backup under `rootPath` (the library, or staging for a safety
/// source or a safety backup) against its manifest, reading every part.
static BOOL WQMRestoreVerifyBackupIn(WQMBackupRecord *record, NSString *rootPath,
                                     NSProgress *inspection, NSString **reason)
{
    NSString *root = rootPath.stringByStandardizingPath;
    NSString *path = record.path.stringByStandardizingPath;
    if (![path hasPrefix:[root stringByAppendingString:@"/"]]) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_BACKUP_OUTSIDE_ROOT",
                                   @"备份不在 WQManager 的备份目录内");
        return NO;
    }
    int directory = WQOpenDirectoryNoLinks(path);
    if (directory < 0) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_BACKUP_CHANGED", @"备份清单已变化或无效");
        return NO;
    }
    close(directory);
    NSString *loadError = nil;
    WQMBackupRecord *fresh = [WQMBackupRecord recordAtPath:path error:&loadError];
    if (!fresh || ![fresh.bundleIdentifier isEqualToString:record.bundleIdentifier] ||
        ![fresh.manifestFingerprint isEqualToString:record.manifestFingerprint] ||
        ![fresh.requestedParts isEqualToArray:record.requestedParts] ||
        ![fresh.parts isEqualToArray:record.parts] || ![fresh.partHashes isEqualToDictionary:record.partHashes]) {
        if (reason) *reason = loadError ?: WQML(@"RESTORE_ERROR_BACKUP_CHANGED",
                                                @"备份清单已变化或无效");
        return NO;
    }
    for (NSString *part in fresh.parts) {
        BOOL exists = NO;
        NSString *partPath = [path stringByAppendingPathComponent:part];
        NSString *hash = WQAppsSupportTreeContentSignatureCancellable(
            partPath, &exists,
            ^(unsigned long long bytes) {
                // The workbench shows how far the check is.
                if (inspection) inspection.completedUnitCount = MIN(inspection.completedUnitCount + (int64_t)bytes,
                                                                    inspection.totalUnitCount - 1);
            }, inspection, reason);
        if (!hash || !exists || ![hash isEqualToString:fresh.partHashes[part]]) {
            if (reason && !*reason) *reason = [NSString stringWithFormat:
                                               WQML(@"RESTORE_ERROR_BACKUP_PART_CHANGED",
                                                    @"备份的 %@ 内容已变化"), part];
            return NO;
        }
    }
    return YES;
}

static BOOL WQMRestoreVerifyBackup(WQMBackupRecord *record,
                                   NSProgress *inspection, NSString **reason)
{
    return WQMRestoreVerifyBackupIn(record, [WQMBackupStore backupRoot], inspection, reason);
}

// The safety backup was hashed by WQMBackupService while it read the staged
// tree back, so its PartHashes are already verified. Re-reading every part here
// would duplicate that work; instead prove the record still describes the files
// on disk by reloading the manifest and comparing its fingerprint, bundle ID,
// parts and hashes.
static BOOL WQMRestoreSafetyBackupIntact(WQMBackupRecord *record, NSString **reason)
{
    // Made in staging, under Safety-<RestoreID>.
    NSString *root = WQMBackupStorage.stagingPath.stringByStandardizingPath;
    NSString *path = record.path.stringByStandardizingPath;
    if (!record.manifestFingerprint ||
        ![path hasPrefix:[root stringByAppendingString:@"/"]]) {
        if (reason) *reason = WQML(@"RESTORE_ERROR_BACKUP_OUTSIDE_ROOT",
                                   @"备份不在 WQManager 的备份目录内");
        return NO;
    }
    NSString *loadError = nil;
    WQMBackupRecord *fresh = [WQMBackupRecord recordAtPath:path error:&loadError];
    if (!fresh ||
        ![fresh.manifestFingerprint isEqualToString:record.manifestFingerprint] ||
        ![fresh.bundleIdentifier isEqualToString:record.bundleIdentifier] ||
        ![fresh.parts isEqualToArray:record.parts] ||
        ![fresh.partHashes isEqualToDictionary:record.partHashes]) {
        if (reason) *reason = loadError ?: WQML(@"RESTORE_ERROR_BACKUP_CHANGED",
                                                @"备份清单已变化或无效");
        return NO;
    }
    return YES;
}

/// `stage`, when given, hears Write (per part copied) and Check (bytes read back).
static BOOL WQMRestoreApply(NSString *container, NSArray<NSString *> *requestedParts,
                            WQMBackupRecord *source,
                            void (^stage)(WQMRestoreStage, double), NSString **reason)
{
    NSUInteger partsDone = 0;
    __block unsigned long long checked = 0;
    unsigned long long total = MAX(source.totalBytes, 1ULL);
    for (NSString *part in requestedParts) {
        if (!WQMRestoreAllowedPart(part)) {
            if (reason) *reason = WQML(@"RESTORE_ERROR_PART_NOT_ALLOWED",
                                       @"恢复目录不在允许范围内");
            return NO;
        }
        NSString *target = [container stringByAppendingPathComponent:part];
        int parentFD = WQOpenDirectoryNoLinks(target.stringByDeletingLastPathComponent);
        if (parentFD < 0 && errno != ENOENT) {
            if (reason) *reason = WQML(@"RESTORE_SELECTION_LINK", @"恢复目录的父路径含链接或不可访问。");
            return NO;
        }
        if (parentFD >= 0) close(parentFD);
        struct stat current = {0};
        if (wq_stat(target, &current) && !S_ISDIR(current.st_mode)) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"RESTORE_ERROR_TARGET_NOT_DIRECTORY",
                                        @"目标 %@ 不是目录"), part];
            return NO;
        }
        if (current.st_mode) (void)wq_grant(target);
        unsigned long long freed = 0;
        if (!wq_purge_contents(target, &freed)) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"RESTORE_ERROR_PURGE_TARGET",
                                        @"无法清空目标 %@（errno %d）"), part, errno];
            return NO;
        }

        if ([source.parts containsObject:part]) {
            NSString *sourcePart = [source.path stringByAppendingPathComponent:part];
            if (!wq_copy_contents_paced(sourcePart, target,
                                        nil, reason)) {
                if (reason && !*reason) *reason = [NSString stringWithFormat:
                                                   WQML(@"RESTORE_ERROR_COPY_TARGET",
                                                        @"复制 %@ 到目标失败"), part];
                return NO;
            }
        }
        if (stage) stage(WQMRestoreStageWrite, (double)++partsDone / MAX(requestedParts.count, 1UL));
    }

    for (NSString *part in requestedParts) {
        NSString *target = [container stringByAppendingPathComponent:part];
        if ([source.parts containsObject:part]) {
            BOOL exists = NO;
            NSString *hash = WQAppsSupportTreeContentSignatureExcluding(
                target, WQMRestoreExcludedNames(source.excludedPaths, part), &exists,
                ^(unsigned long long bytes) {
                    checked += bytes;
                    if (stage) stage(WQMRestoreStageCheck, MIN(0.99, (double)checked / total));
                }, nil, reason);
            if (!hash || !exists || ![hash isEqualToString:source.partHashes[part]]) {
                if (reason && !*reason) *reason = [NSString stringWithFormat:
                                                   WQML(@"RESTORE_ERROR_VERIFY_TARGET",
                                                        @"目标 %@ 恢复后校验失败"), part];
                return NO;
            }
        } else {
            struct stat st = {0};
            if (wq_stat(target, &st)) {
                NSError *listError = nil;
                NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:target error:&listError];
                if (!children || children.count) {
                    if (reason) *reason = [NSString stringWithFormat:
                                           WQML(@"RESTORE_ERROR_TARGET_NOT_EMPTY",
                                                @"目标 %@ 应保持为空（%@）"), part,
                                           listError.localizedDescription
                                               ?: WQML(@"RESTORE_STILL_HAS_CONTENT", @"仍有内容")];
                    return NO;
                }
            }
        }
    }
    return YES;
}

static BOOL WQMRestoreTargetMatchesBackup(NSString *container, NSArray<NSString *> *requestedParts,
                                          WQMBackupRecord *backup, NSString **reason)
{
    for (NSString *part in requestedParts) {
        if (!WQMRestoreAllowedPart(part)) {
            if (reason) *reason = WQML(@"RESTORE_ERROR_PART_NOT_ALLOWED",
                                       @"恢复目录不在允许范围内");
            return NO;
        }
        NSString *target = [container stringByAppendingPathComponent:part];
        if ([backup.parts containsObject:part]) {
            BOOL exists = NO;
            NSString *hash = WQAppsSupportTreeContentSignatureExcluding(
                target, WQMRestoreExcludedNames(backup.excludedPaths, part), &exists, nil, nil, reason);
            if (!hash || !exists || ![hash isEqualToString:backup.partHashes[part]]) {
                if (reason && !*reason) {
                    *reason = [NSString stringWithFormat:
                               WQML(@"RESTORE_ERROR_TARGET_CHANGED_AFTER_SAFETY",
                                    @"目标 %@ 在安全备份后发生变化，请关闭 App 后重试"), part];
                }
                return NO;
            }
        } else {
            struct stat st = {0};
            if (wq_stat(target, &st)) {
                NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:target error:nil];
                if (!children || children.count) {
                    if (reason) *reason = [NSString stringWithFormat:
                                           WQML(@"RESTORE_ERROR_TARGET_NEW_CONTENT_AFTER_SAFETY",
                                                @"目标 %@ 在安全备份后出现了新内容"), part];
                    return NO;
                }
            }
        }
    }
    return YES;
}

#pragma mark - Staged safety backups

static NSString *const kWQMRestoreStagingPrefix = @"Restore-";
static NSString *const kWQMSafetyStagingPrefix = @"Safety-";

static BOOL WQMRestoreIDValid(id value)
{
    return [value isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:value] != nil;
}

/// Where a restore keeps its safety backup: derived from the RestoreID only,
/// never read from the journal.
static NSString *WQMRestoreSafetyPath(NSString *restoreID)
{
    return [WQMBackupStorage.stagingPath stringByAppendingPathComponent:[kWQMSafetyStagingPrefix stringByAppendingString:restoreID]];
}

/// A safety backup a rollback may use: made on this device for this very restore,
/// from this very container. With the registry unreadable, or only its previous version
/// readable (written before this safety backup was registered), the manifest and the place
/// derived from the RestoreID stand in for it (decision 27).
static BOOL WQMRestoreSafetyTrusted(WQMBackupRecord *safety, NSString *restoreID, struct stat container,
                                    NSString **reason)
{
    NSString *why = nil;
    if (![safety.safetyFor isEqualToString:restoreID]) {
        why = WQML(@"RECOVERY_UNTRUSTED_SAFETYFOR", @"清单里的恢复标识不符");
    } else if (!WQMBackupRegistry.incomplete) {
        WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:safety.path];
        NSString *digest = [WQMBackupRegistry contentDigestOfFingerprint:safety.manifestFingerprint];
        if (!entry || entry.origin != WQMBackupOriginSafety || ![entry.safetyFor isEqualToString:restoreID] ||
            !digest || ![entry.fingerprint isEqualToString:digest]) {
            why = WQML(@"RECOVERY_UNTRUSTED_REGISTRY", @"登记表里没有这份安全备份，或它已被改动");
        }
    }
    if (!why && ((dev_t)safety.sourceDevice != container.st_dev || safety.sourceInode != container.st_ino)) {
        why = WQML(@"RECOVERY_UNTRUSTED_SOURCE", @"它不是从这个 App 容器备份的");
    }
    if (why && reason) *reason = [NSString stringWithFormat:
        WQML(@"RECOVERY_ERROR_SAFETY_UNTRUSTED", @"找到的安全备份不能用来回滚：%@。"), why];
    return why == nil;
}

/// A journal from before RestoreIDs (0.7.0) names its safety backup in the
/// library: it must say it is one, come from this container, and be
/// registered as made here.
static BOOL WQMRestoreLegacySafetyTrusted(WQMBackupRecord *safety, struct stat container, NSString **reason)
{
    NSString *why = nil;
    if (!WQMStorageReasonIsSafetyBackup(safety.reason)) {
        why = WQML(@"RECOVERY_UNTRUSTED_NOT_SAFETY", @"它不是自动安全备份");
    } else if ((dev_t)safety.sourceDevice != container.st_dev || safety.sourceInode != container.st_ino) {
        why = WQML(@"RECOVERY_UNTRUSTED_SOURCE", @"它不是从这个 App 容器备份的");
    } else if (!WQMBackupRegistry.incomplete) {
        WQMBackupOrigin origin = [WQMBackupRegistry originForPath:safety.path
            fingerprint:[WQMBackupRegistry contentDigestOfFingerprint:safety.manifestFingerprint]];
        if (origin != WQMBackupOriginSafety && origin != WQMBackupOriginLegacy) {
            why = WQML(@"RECOVERY_UNTRUSTED_REGISTRY", @"登记表里没有这份安全备份，或它已被改动");
        }
    }
    if (why && reason) *reason = [NSString stringWithFormat:
        WQML(@"RECOVERY_ERROR_SAFETY_UNTRUSTED", @"找到的安全备份不能用来回滚：%@。"), why];
    return why == nil;
}

/// Once a restore (or its rollback) is over, the staged safety backup goes into the
/// library next to the app's other backups. Returns the kept backup; nil when it
/// could not be moved (it then stays in staging and the journal stays with it).
static WQMBackupRecord *WQMRestoreKeepSafety(WQMBackupRecord *safety, NSString *restoreID,
                                             void (^report)(NSString *), NSString **note)
{
    (void)report; (void)note;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![WQMBackupRecord recordAtPath:safety.path error:nil]) return nil;
    NSString *root = [WQMBackupStore.backupRoot stringByAppendingPathComponent:safety.bundleIdentifier];
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    NSString *baseName = [stamp stringFromDate:safety.createdAt ?: NSDate.date];
    NSString *finalPath = [root stringByAppendingPathComponent:baseName];
    for (NSUInteger sequence = 2; [fm fileExistsAtPath:finalPath]; sequence++) {
        finalPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%lu", baseName, (unsigned long)sequence]];
    }
    if (rename(safety.path.fileSystemRepresentation, finalPath.fileSystemRepresentation) != 0) {
        wq_log(@"restore: keeping safety backup %@ failed (errno %d)", safety.path, errno);
        return nil;
    }
    (void)WQMRestoreSyncDirectory(root);
    WQMBackupRecord *kept = [WQMBackupRecord recordAtPath:finalPath error:nil];
    [WQMBackupRegistry removeEntryForPath:safety.path];
    if (kept) [WQMBackupStore registerBackup:kept origin:WQMBackupOriginSafety safetyFor:restoreID];
    [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
    return kept;
}

/// A finished restore or rollback: the journal says so first, then the staged safety
/// backup moves into the library, then the journal goes. A crash in between leaves a
/// Committed journal naming the staged safety backup, which launch housekeeping keeps.
static WQMBackupRecord *WQMRestoreCloseJournal(NSDictionary *journal, NSString *journalPath, WQMBackupRecord *safety,
                                               NSString *restoreID,
                                               void (^report)(NSString *), NSString **note)
{
    NSMutableDictionary *committed = [journal mutableCopy];
    [committed removeObjectForKey:@"JournalPath"];
    for (NSUInteger index = 0; index < 2; index++) {
        id value = committed[kWQMJournalBackupKeys[index]];
        if ([value isKindOfClass:NSString.class] && [value hasPrefix:@"/"]) {
            committed[kWQMJournalBackupKeys[index]] = [WQMBackupStorage storedPathForPath:value];
        }
    }
    committed[@"State"] = @"Committed";
    committed[@"Completed"] = NSDate.date;
    (void)WQMRestoreWriteJournal(committed, journalPath, NULL);
    WQMBackupRecord *kept = safety;
    if (restoreID) {
        kept = WQMRestoreKeepSafety(safety, restoreID, report, note);
        if (!kept) {
            // Still only in staging: the Committed journal stays, so launch housekeeping keeps
            // it and the move is tried again (at launch or before the next restore).
            if (note) *note = WQML(@"RESTORE_SAFETY_PENDING_NOTE", @"恢复前的数据暂时没能放进备份列表，下次打开 App 时会再放进去。");
            return safety;
        }
    }
    if (!WQMRestoreRemoveJournal(journalPath)) {
        NSString *donePath = [journalPath stringByAppendingString:@".done"];
        if (rename(journalPath.fileSystemRepresentation, donePath.fileSystemRepresentation) == 0) {
            WQMRestoreSyncDirectory(journalPath.stringByDeletingLastPathComponent);
        }
        wq_log(@"restore: journal cleanup failed, demoted %@", donePath);
    }
    return kept;
}

/// A restore that finished, but stopped before its safety backup moved into the library,
/// left a Committed journal (WQMRestoreCloseJournal): the move is finished here, before the
/// next restore or repair. A staged backup that is not registered as this restore's safety
/// backup is not promoted; launch housekeeping removes it once its journal is gone.
static void WQMRestoreFinishCommittedJournals(void (^report)(NSString *))
{
    // At launch and before a restore or repair: one at a time, so a safety backup moves once.
    static NSObject *finishing;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ finishing = [NSObject new]; });
    @synchronized (finishing) {
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSDictionary *journal in WQMRestoreJournals()) {
            if (![journal[@"State"] isEqualToString:@"Committed"]) continue;
            id restoreID = journal[@"RestoreID"];
            if (WQMRestoreIDValid(restoreID)) {
                NSString *staged = WQMRestoreSafetyPath(restoreID);
                WQMBackupRecord *safety = [WQMBackupRecord recordAtPath:staged error:nil];
                // With the registry incomplete, a missing entry proves nothing: the place derived
                // from the RestoreID and the manifest's own RestoreID stand in (decision 27).
                BOOL registered = safety && [safety.safetyFor isEqualToString:restoreID] &&
                    (WQMBackupRegistry.incomplete ||
                     [WQMBackupRegistry originForPath:staged fingerprint:[WQMBackupRegistry contentDigestOfFingerprint:safety.manifestFingerprint]]
                        == WQMBackupOriginSafety);
                if (registered && !WQMRestoreKeepSafety(safety, restoreID, report, NULL)) continue;   // still needed: keep the journal
                [fm removeItemAtPath:[WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                    [kWQMRestoreStagingPrefix stringByAppendingString:restoreID]] error:nil];
                wq_log(@"restore %@: finished committed journal (%@)", restoreID, registered ? @"safety kept" : @"nothing to keep");
            }
            (void)WQMRestoreRemoveJournal(journal[@"JournalPath"]);
        }
    }
}

@interface WQMRestoreService ()
@property (nonatomic, readwrite) WQMRestoreOutcome outcome;
@property (nonatomic, readwrite, copy, nullable) NSString *reason;
@property (nonatomic, readwrite, strong, nullable) WQMBackupRecord *keptSafety;
@property (nonatomic, readwrite, copy, nullable) NSString *safetyNote;
@end

@implementation WQMRestoreService {
    // Last fraction reported per stage: the sheet hears about each whole percent once.
    double _reported[3];
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        for (int stage = 0; stage < 3; stage++) _reported[stage] = -1;   // a stage starting at 0 is heard too
    }
    return self;
}

- (void)reportStage:(WQMRestoreStage)stage fraction:(double)fraction
{
    void (^handler)(WQMRestoreStage, double) = self.stageHandler;
    if (!handler || stage < 0 || stage > 2) return;
    fraction = MAX(0, MIN(1, fraction));
    @synchronized (self) {
        if (fraction < 1 && fraction - _reported[stage] < 0.01) return;
        _reported[stage] = fraction;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ handler(stage, fraction); });
}

+ (NSProgress *)inspectBackup:(WQMBackupRecord *)backup
             targetApp:(WQMAppModel *)app
            completion:(void (^)(BOOL verified, NSDictionary<NSString *, NSNumber *> *impacts,
                                 NSString *_Nullable message))completion
{
    // In bytes of the backup, read once to check it; complete only when the check is.
    NSProgress *inspection = [NSProgress discreteProgressWithTotalUnitCount:(int64_t)MAX(backup.totalBytes, 1ULL) + 1];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (inspection.cancelled) return;
        NSString *reason = nil;
        NSArray<NSString *> *parts = backup.parts;
        NSDictionary<NSString *, NSString *> *hashes = backup.partHashes;
        NSArray<NSString *> *excluded = backup.excludedPaths;
        BOOL verified = NO;
        if (backup.unsupportedFormat) {
            reason = WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。");
        } else {
            verified = WQMRestoreVerifyBackup(backup, inspection, &reason);
        }
        if (inspection.cancelled) return;
        NSMutableDictionary<NSString *, NSNumber *> *impacts = [NSMutableDictionary new];
        if (verified && app && ![app.bundleIdentifier isEqualToString:backup.bundleIdentifier]) {
            reason = WQML(@"RESTORE_ERROR_BUNDLE_ID_MISMATCH", @"备份与目标 App 的 Bundle ID 不一致。");
        } else if (verified && app && WQMRestoreValidateApp(app, YES, &reason)) {
            for (NSString *part in backup.requestedParts) {
                if (inspection.cancelled) return;
                WQMRestorePartImpact impact = WQMRestorePartImpactUnknown;
                NSString *target = [app.containerPath stringByAppendingPathComponent:part];
                int parentFD = WQOpenDirectoryNoLinks(target.stringByDeletingLastPathComponent);
                if (parentFD < 0 && errno != ENOENT) {
                    impacts[part] = @(impact);
                    continue;
                }
                if (parentFD >= 0) close(parentFD);
                BOOL hasBackup = [parts containsObject:part];
                if (hasBackup) {
                    BOOL exists = NO;
                    NSString *hash = WQAppsSupportTreeContentSignatureExcluding(target,
                        WQMRestoreExcludedNames(excluded, part), &exists,
                        nil, inspection, NULL);
                    if (hash) {
                        if (!exists) impact = WQMRestorePartImpactAdd;
                        else if ([hash isEqualToString:hashes[part]]) impact = WQMRestorePartImpactUnchanged;
                        else impact = WQMRestorePartImpactReplace;
                    }
                } else {
                    struct stat current = {0};
                    if (lstat(target.fileSystemRepresentation, &current) != 0) {
                        if (errno == ENOENT) impact = WQMRestorePartImpactEmpty;
                    } else if (S_ISDIR(current.st_mode)) {
                        NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:target error:nil];
                        if (children) impact = children.count ? WQMRestorePartImpactClear : WQMRestorePartImpactEmpty;
                    }
                }
                impacts[part] = @(impact);
            }
            if (!WQMRestoreValidateApp(app, YES, &reason)) [impacts removeAllObjects];
        }
        NSString *message = reason;
        NSDictionary *result = [impacts copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (inspection.cancelled) return;
            inspection.completedUnitCount = inspection.totalUnitCount;
            completion(verified, result, message);
        });
    });
    return inspection;
}

+ (void)setRecoveryRootForTesting:(NSString *)root { gWQMRecoveryRoot = [root copy]; }

+ (void)finishCompletedRestoresAtLaunch
{
    [self finishCompletedRestoresAtLaunchWithCompletion:nil];
}

+ (BOOL)hasCompletedRestoresToFinishAtLaunch
{
    for (NSDictionary *journal in WQMRestoreJournals()) {
        if ([journal[@"State"] isEqualToString:@"Committed"]) return YES;
    }
    return NO;
}

+ (void)finishCompletedRestoresAtLaunchWithCompletion:(void (^)(void))completion
{
    void (^done)(void) = ^{ if (completion) dispatch_async(dispatch_get_main_queue(), completion); };
    if (![self hasCompletedRestoresToFinishAtLaunch]) { done(); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMRestoreFinishCommittedJournals(^(__unused NSString *status) {});
        done();
    });
}

- (void)restoreBackup:(WQMBackupRecord *)backup
                toApp:(WQMAppModel *)app
targetConfirmedClosed:(BOOL)targetConfirmedClosed
             progress:(nullable void (^)(NSString *status))progress
           completion:(void (^)(BOOL success, NSString *message, NSError *_Nullable error))completion
{
    void (^report)(NSString *) = ^(NSString *status) {
        if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
    };
    __block WQMOperationRecord *operation = nil;
    // Borrowed for the whole restore once the target is validated, and given back
    // in finish, which every exit goes through.
    __block NSString *borrowedPath = nil;
    // This restore's identifier: it names the staging folders and goes in the journal.
    NSString *restoreID = NSUUID.UUID.UUIDString;
    NSString *sourceStaging = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                               [kWQMRestoreStagingPrefix stringByAppendingString:restoreID]];
    NSString *safetyStaging = WQMRestoreSafetyPath(restoreID);
    // Until the journal is written the safety backup is only a precaution: a failure
    // before then takes it away again.
    __block BOOL discardSafety = YES;
    void (^finish)(BOOL, NSString *, NSError *) = ^(BOOL success, NSString *message, NSError *error) {
        if (borrowedPath) { wq_grant_release(borrowedPath); borrowedPath = nil; }
        NSFileManager *fm = NSFileManager.defaultManager;
        // A staged copy left by an older version never outlives the restore.
        if ([fm fileExistsAtPath:sourceStaging]) [fm removeItemAtPath:sourceStaging error:nil];
        if (discardSafety && [fm fileExistsAtPath:safetyStaging]) {
            [fm removeItemAtPath:safetyStaging error:nil];
            [WQMBackupRegistry removeEntryForPath:safetyStaging];
        }
        // Set by the paths that wrote to the app; every other exit wrote nothing.
        if (success) self.outcome = WQMRestoreOutcomeRestored;
        if (!success && !self.reason) self.reason = message;
        if (operation) {
            if (operation.status == WQMOperationStatusRunning) {
                operation.status = success ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            }
            operation.finishedAt = NSDate.date;
            operation.message = message ?: @"";
            operation.errorMessage = error.localizedDescription ?: @"";
            [WQMOperationStore updateRecord:operation];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success, message, error); });
    };

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQMRestoreFinishCommittedJournals(report);
        for (NSDictionary *journal in WQMRestoreJournals()) {
            NSString *state = journal[@"State"];
            if ([state isEqualToString:@"Active"]) {
                finish(NO, WQML(@"RESTORE_ERROR_ACTIVE_JOURNAL",
                                @"存在尚未处理的恢复日志，请先修复上次中断的操作。"), nil);
                return;
            }
            if (![state isEqualToString:@"Committed"]) {
                finish(NO, [NSString stringWithFormat:
                            WQML(@"RESTORE_ERROR_JOURNAL_INVALID",
                                 @"恢复日志无法读取或状态未知：%@，需要人工检查。"),
                            [journal[@"JournalPath"] lastPathComponent]], nil);
                return;
            }
        }
        NSString *reason = nil;
        if (backup.unsupportedFormat) {
            finish(NO, WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。"), nil);
            return;
        }
        if (![backup.bundleIdentifier isEqualToString:app.bundleIdentifier]) {
            finish(NO, WQML(@"RESTORE_ERROR_BUNDLE_ID_MISMATCH",
                            @"备份与目标 App 的 Bundle ID 不一致。"), nil);
            return;
        }
        if (!backup.requestedParts.count) {
            finish(NO, WQML(@"RESTORE_ERROR_UNKNOWN_SCOPE", @"备份范围无法识别。"), nil);
            return;
        }
        if (WQMRestoreValidateApp(app, NO, &reason)) {
            // Validation made the grant; borrow it so it lasts the whole restore.
            if (wq_grant_acquire(app.containerPath)) borrowedPath = app.containerPath;
            else reason = WQML(@"RESTORE_ERROR_GRANT_FAILED", @"无法取得目标 App 的访问权限");
        }
        if (!borrowedPath) {
            finish(NO, reason ?: WQML(@"RESTORE_ERROR_TARGET_VALIDATION", @"目标 App 校验失败。"), nil);
            return;
        }
        WQMBackupRecord *source = backup;
        report(WQML(@"RESTORE_PROGRESS_VERIFY_BACKUP", @"正在校验备份内容…"));
        if (!WQMRestoreVerifyBackup(backup, nil, &reason)) {
            finish(NO, reason ?: WQML(@"RESTORE_ERROR_BACKUP_VALIDATION", @"备份校验失败。"), nil);
            return;
        }
        NSString *sourceRoot = [WQMBackupStore backupRoot];
        NSArray<NSString *> *requestedParts = source.requestedParts;
        operation = [WQMOperationStore beginOperation:WQMOperationKindRestore
                                              appName:app.displayName
                                     bundleIdentifier:app.bundleIdentifier];
        operation.scope = backup.scopeName;
        operation.backupPath = backup.path;
        [WQMOperationStore updateRecord:operation];

        WQMBackupScopeDescriptor *safetySelection = source.formatVersion == 3
            ? [WQMBackupScopeDescriptor descriptorForPaths:requestedParts]
            : [WQMBackupScopeDescriptor descriptorForScope:[source.scopeCode isEqualToString:@"full"]
                ? WQMBackupScopeFull : WQMBackupScopeQuick];
        report(WQML(@"RESTORE_PROGRESS_SAFETY_BACKUP", @"正在备份目标当前数据…"));
        WQMBackupService *backupService = [WQMBackupService new];
        // This device's safety backup for this restore: in staging, registered
        // with its RestoreID.
        backupService.origin = WQMBackupOriginSafety;
        backupService.safetyFor = restoreID;
        backupService.destinationPath = safetyStaging;
        // Copying, then reading the copy back: one stage for the sheet.
        __block double copied = 0, checkedCopy = 0;
        backupService.phaseHandler = ^(WQMBackupPhase phase, double fraction) {
            if (phase == WQMBackupPhaseCopy) copied = fraction;
            if (phase == WQMBackupPhaseCheck) checkedCopy = fraction;
            [self reportStage:WQMRestoreStageSafety fraction:MIN(0.99, copied * 0.6 + checkedCopy * 0.4)];
        };
        [self reportStage:WQMRestoreStageSafety fraction:0];
        [backupService backupApp:app selection:safetySelection
                          reason:WQML(@"RESTORE_SAFETY_REASON", @"恢复前自动安全备份")
                        progress:report
                      completion:^(WQMBackupRecord *safety, NSError *backupError) {
            if (!safety) {
                finish(NO, [NSString stringWithFormat:
                            WQML(@"RESTORE_ERROR_SAFETY_FAILED",
                                 @"安全备份失败，未修改目标 App。%@"),
                            backupError.localizedDescription ?: @""], backupError);
                return;
            }
            // A rollback after an interruption trusts it through the registry: it must be on
            // disk before the target is touched.
            WQMBackupRegistryEntry *registered = [WQMBackupRegistry entryForPath:safety.path];
            if (!WQMBackupRegistry.saved || registered.origin != WQMBackupOriginSafety ||
                ![registered.safetyFor isEqualToString:restoreID]) {
                finish(NO, WQML(@"RESTORE_ERROR_SAFETY_UNREGISTERED", @"没能记下恢复前保存的数据，未修改目标 App。再试一次。"), nil);
                return;
            }
            operation.safetyBackupPath = safety.path;
            [WQMOperationStore updateRecord:operation];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSString *validation = nil;
                if (!WQMRestoreSafetyBackupIntact(safety, &validation)) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_SAFETY_VALIDATION",
                                     @"安全备份校验失败，未修改目标 App。%@"),
                                validation ?: @""], nil);
                    return;
                }
                if (!WQMRestoreValidateApp(app, NO, &validation)) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_APP_CHANGED_AFTER_SAFETY",
                                     @"目标 App 在安全备份后发生变化，未修改数据。%@"),
                                validation ?: @""], nil);
                    return;
                }
                BOOL targetMatches = WQMRestoreTargetMatchesBackup(app.containerPath, requestedParts, safety,
                                                    &validation);
                if (!targetMatches) {
                    // The details are for the log; the person needs what to do.
                    wq_log(@"restore %@: target changed after the safety backup: %@", app.bundleIdentifier, validation ?: @"");
                    finish(NO, WQML(@"RESTORE_ERROR_TARGET_BUSY",
                                    @"保存当前数据之后，App 的数据又变了，它可能还在后台运行。从多任务里划掉它，再试一次。"), nil);
                    return;
                }
                BOOL sourceOK = WQMRestoreVerifyBackupIn(source, sourceRoot, nil, &validation);
                if (!sourceOK) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_SOURCE_CHANGED",
                                     @"源备份在恢复前发生变化，未修改数据。%@"),
                                validation ?: @""], nil);
                    return;
                }

                // "Could not tell" is not "closed": only the user's word lets it through.
                WQAppRunState targetState = wq_app_run_state(app.bundleIdentifier);
                if (targetState == WQAppRunStateRunning) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_APP_RUNNING",
                                     @"目标 App 正在运行（pid %d）。请从多任务界面关闭它后再试。"),
                                wq_process_id_for_bundle(app.bundleIdentifier)], nil);
                    return;
                }
                if (targetState == WQAppRunStateUnknown && !targetConfirmedClosed) {
                    finish(NO, WQML(@"RESTORE_ERROR_APP_STATE_UNKNOWN",
                                    @"无法确认目标 App 是否已关闭，没有恢复。"), nil);
                    return;
                }
                unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(app.containerPath);
                if (freeBytes < WQM_MIN_FREE_SPACE) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_NO_SPACE",
                                     @"可用空间不足：至少需要 %@，当前 %@。未修改目标 App。"),
                                WQMFormatBytes(WQM_MIN_FREE_SPACE), WQMFormatBytes(freeBytes)], nil);
                    return;
                }
                NSString *journalPath = [WQMRestoreDirectory()
                    stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".plist"]];
                operation.journalPath = journalPath;
                [WQMOperationStore updateRecord:operation];
                NSDictionary *journal = @{
                    @"Format": kWQMRestoreFormat,
                    @"State": @"Active",
                    @"RestoreID": restoreID,
                    @"BundleID": app.bundleIdentifier,
                    @"DisplayName": app.displayName ?: app.bundleIdentifier,
                    @"Container": app.containerPath,
                    @"Device": @(app.containerDevice),
                    @"Inode": @(app.containerInode),
                    @"RequestedParts": requestedParts,
                    @"SourceBackup": [WQMBackupStorage storedPathForPath:backup.path],
                    @"SafetyBackup": [WQMBackupStorage storedPathForPath:safety.path],
                    @"Created": NSDate.date,
                };
                NSError *journalError = nil;
                if (!WQMRestoreWriteJournal(journal, journalPath, &journalError)) {
                    finish(NO, [NSString stringWithFormat:
                                WQML(@"RESTORE_ERROR_JOURNAL_CREATE",
                                     @"无法创建恢复日志，未修改目标 App。%@"),
                                journalError.localizedDescription ?: @""], journalError);
                    return;
                }
                // From here on the safety backup is what a rollback needs.
                discardSafety = NO;
                [self reportStage:WQMRestoreStageSafety fraction:1];
                [self reportStage:WQMRestoreStageWrite fraction:0];

                report(WQML(@"RESTORE_PROGRESS_REPLACE", @"正在替换 App 数据…"));
                NSString *applyError = nil;
                BOOL applied = WQMRestoreApply(app.containerPath, requestedParts, source,
                                               ^(WQMRestoreStage stage, double fraction) { [self reportStage:stage fraction:fraction]; },
                                               &applyError);
                if (applied) {
                    NSString *note = nil;
                    WQMBackupRecord *kept = WQMRestoreCloseJournal(journal, journalPath, safety, restoreID, report, &note);
                    [self reportStage:WQMRestoreStageCheck fraction:1];
                    self.keptSafety = kept;
                    self.safetyNote = note;
                    wq_log(@"restore %@: OK from %@; safety %@", app.bundleIdentifier, backup.path, kept.path);
                    operation.safetyBackupPath = kept.path;
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        NSSet<NSString *> *protectedPaths = [NSSet setWithArray:
                            [WQMRestoreService pendingRecoveryBackupPaths]];
                        [WQMStorageService pruneSafetyBackupsKeeping:1
                                                            excluding:protectedPaths
                                                          deletedBytes:NULL];
                    });
                    NSString *message = [NSString stringWithFormat:
                                         WQML(@"RESTORE_SUCCESS",
                                              @"恢复完成。\n\n恢复前数据已保存在：\n%@\n\n请打开目标 App 验证登录状态和功能。"),
                                         kept.path];
                    if (note) message = [message stringByAppendingFormat:@"\n\n%@", note];
                    finish(YES, message, nil);
                    return;
                }

                report(WQML(@"RESTORE_PROGRESS_ROLLBACK", @"替换失败，正在回滚…"));
                NSString *rollbackError = nil;
                BOOL rolledBack = WQMRestoreApply(app.containerPath, requestedParts, safety, nil, &rollbackError);
                if (rolledBack) {
                    NSString *note = nil;
                    WQMBackupRecord *kept = WQMRestoreCloseJournal(journal, journalPath, safety, restoreID, report, &note);
                    self.outcome = WQMRestoreOutcomeRolledBack;
                    self.reason = applyError ?: WQML(@"UNKNOWN_ERROR", @"未知错误");
                    self.keptSafety = kept;
                    self.safetyNote = note;
                    operation.status = WQMOperationStatusRolledBack;
                    operation.safetyBackupPath = kept.path;
                    wq_log(@"restore %@: FAILED (%@), rolled back from %@", app.bundleIdentifier,
                           applyError ?: @"unknown", safety.path);
                    NSString *message = [NSString stringWithFormat:
                                         WQML(@"RESTORE_ROLLED_BACK",
                                              @"恢复失败，已从自动安全备份回滚。\n\n失败原因：%@"),
                                         applyError ?: WQML(@"UNKNOWN_ERROR", @"未知错误")];
                    if (note) message = [message stringByAppendingFormat:@"\n\n%@", note];
                    finish(NO, message, nil);
                    return;
                }

                self.outcome = WQMRestoreOutcomeRollbackFailed;
                self.reason = applyError ?: WQML(@"UNKNOWN_ERROR", @"未知错误");
                wq_log(@"restore %@: FAILED (%@), rollback FAILED (%@), journal %@",
                       app.bundleIdentifier, applyError ?: @"unknown",
                       rollbackError ?: @"unknown", journalPath);
                finish(NO, [NSString stringWithFormat:
                            WQML(@"RESTORE_ROLLBACK_FAILED",
                                 @"恢复失败，自动回滚也未完成。\n\n失败：%@\n回滚：%@\n\n恢复日志：%@\n安全备份：%@"),
                            applyError ?: WQML(@"UNKNOWN_ERROR", @"未知错误"),
                            rollbackError ?: WQML(@"UNKNOWN_ERROR", @"未知错误"),
                            journalPath, safety.path], nil);
            });
        }];
    });
}

+ (nullable NSString *)activeRecoverySummary
{
    NSString *invalidName = nil;
    for (NSDictionary *journal in WQMRestoreJournals()) {
        NSString *state = journal[@"State"];
        if ([state isEqualToString:@"Active"]) {
            NSString *name = journal[@"DisplayName"];
            NSString *bundleID = journal[@"BundleID"];
            return [NSString stringWithFormat:@"%@（%@）",
                    name ?: bundleID ?: WQML(@"UNKNOWN_APP", @"未知 App"),
                    bundleID ?: @"unknown"];
        }
        if (![state isEqualToString:@"Committed"] && !invalidName) {
            invalidName = [journal[@"JournalPath"] lastPathComponent];
        }
    }
    if (invalidName) {
        return [NSString stringWithFormat:
                WQML(@"RECOVERY_SUMMARY_INVALID", @"发现无法读取的恢复日志：%@"), invalidName];
    }
    return nil;
}

+ (NSArray<NSString *> *)pendingRecoveryBackupPaths
{
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSDictionary *journal in WQMRestoreJournals()) {
        if (![journal[@"State"] isEqualToString:@"Active"]) continue;
        for (NSString *key in @[@"SourceBackup", @"SafetyBackup"]) {
            id value = journal[key];
            if ([value isKindOfClass:NSString.class] && [value length]) [paths addObject:value];
        }
    }
    return paths;
}

+ (nullable NSDictionary<NSString *, id> *)activeRecoveryDetails
{
    for (NSDictionary *journal in WQMRestoreJournals()) {
        if (![journal[@"State"] isEqualToString:@"Active"]) continue;
        id restoreID = journal[@"RestoreID"];
        NSString *safetyPath = WQMRestoreIDValid(restoreID) ? WQMRestoreSafetyPath(restoreID) : journal[@"SafetyBackup"];
        // For showing only: the repair itself checks everything again.
        WQMBackupRecord *safety = [safetyPath isKindOfClass:NSString.class] ? [WQMBackupRecord recordAtPath:safetyPath error:nil] : nil;
        NSMutableDictionary *details = [NSMutableDictionary new];
        NSString *bundleID = [journal[@"BundleID"] isKindOfClass:NSString.class] ? journal[@"BundleID"] : @"";
        details[@"BundleID"] = bundleID;
        details[@"DisplayName"] = [journal[@"DisplayName"] isKindOfClass:NSString.class] ? journal[@"DisplayName"] : bundleID;
        details[@"Parts"] = [journal[@"RequestedParts"] isKindOfClass:NSArray.class] ? journal[@"RequestedParts"] : @[];
        NSDate *created = safety.createdAt ?: ([journal[@"Created"] isKindOfClass:NSDate.class] ? journal[@"Created"] : nil);
        if (created) details[@"SafetyCreated"] = created;
        if (safety) details[@"SafetyBytes"] = @(safety.totalBytes);
        return details;
    }
    return nil;
}

+ (nullable NSString *)activeRecoveryBundleIdentifier
{
    for (NSDictionary *journal in WQMRestoreJournals()) {
        if (![journal[@"State"] isEqualToString:@"Active"]) continue;
        NSString *bundleID = journal[@"BundleID"];
        return [bundleID isKindOfClass:NSString.class] && bundleID.length ? bundleID : nil;
    }
    return nil;
}

+ (void)recoverActiveRecoveryWithTargetConfirmedClosed:(BOOL)targetConfirmedClosed
                                              progress:(nullable void (^)(NSString *status))progress
                                            completion:(void (^)(BOOL success, NSString *message,
                                                                 NSError *_Nullable error))completion
{
    void (^report)(NSString *) = ^(NSString *status) {
        if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
    };
    __block WQMOperationRecord *operation = nil;
    void (^finish)(BOOL, NSString *, NSError *) = ^(BOOL success, NSString *message, NSError *error) {
        if (operation) {
            operation.status = success ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            operation.finishedAt = NSDate.date;
            operation.message = message ?: @"";
            operation.errorMessage = error.localizedDescription ?: @"";
            [WQMOperationStore updateRecord:operation];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success, message, error); });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQMRestoreFinishCommittedJournals(report);
        NSDictionary *active = nil;
        for (NSDictionary *journal in WQMRestoreJournals()) {
            if ([journal[@"State"] isEqualToString:@"Active"]) {
                active = journal;
                break;
            }
        }
        if (!active) {
            for (NSDictionary *journal in WQMRestoreJournals()) {
                if ([journal[@"State"] isEqualToString:@"Committed"]) continue;
                finish(NO, [NSString stringWithFormat:
                            WQML(@"RECOVERY_ERROR_JOURNAL_INVALID",
                                 @"恢复日志无法读取或状态未知：%@，需要人工检查。"),
                            [journal[@"JournalPath"] lastPathComponent]], nil);
                return;
            }
            finish(NO, WQML(@"RECOVERY_ERROR_NONE", @"没有需要修复的中断恢复。"), nil);
            return;
        }
        NSString *bundleID = active[@"BundleID"];
        NSString *container = active[@"Container"];
        NSArray *parts = active[@"RequestedParts"];
        id restoreID = active[@"RestoreID"];
        // The safety backup's place comes from the RestoreID alone;
        // an older journal names a backup in the library.
        BOOL staged = restoreID != nil;
        NSString *safetyPath = staged ? (WQMRestoreIDValid(restoreID) ? WQMRestoreSafetyPath(restoreID) : nil)
                                      : active[@"SafetyBackup"];
        operation = [WQMOperationStore beginOperation:WQMOperationKindRecovery
                                              appName:active[@"DisplayName"] ?: bundleID
                                     bundleIdentifier:bundleID ?: @""];
        operation.safetyBackupPath = [safetyPath isKindOfClass:NSString.class] ? safetyPath : @"";
        operation.journalPath = active[@"JournalPath"] ?: @"";
        [WQMOperationStore updateRecord:operation];
        BOOL partsValid = [parts isKindOfClass:NSArray.class] &&
                          [[WQMBackupSelection canonicalPaths:parts] isEqualToArray:parts];
        if (partsValid) {
            for (id part in parts) {
                if (![part isKindOfClass:NSString.class] || !WQMRestoreAllowedPart(part)) {
                    partsValid = NO;
                    break;
                }
            }
        }
        if (!WQAppsSupportBundleIDValid(bundleID) || ![container isKindOfClass:NSString.class] ||
            !partsValid || ![safetyPath isKindOfClass:NSString.class]) {
            finish(NO, WQML(@"RECOVERY_ERROR_INVALID_JOURNAL", @"恢复日志字段无效，需要人工检查。"), nil);
            return;
        }
        WQMBackupRecord *safety = [WQMBackupRecord recordAtPath:safetyPath error:nil];
        NSString *reason = nil;
        NSString *safetyRoot = staged ? WQMBackupStorage.stagingPath : [WQMBackupStore backupRoot];
        if (!safety || ![safety.requestedParts isEqualToArray:parts] || ![safety.bundleIdentifier isEqualToString:bundleID] ||
            !WQMRestoreVerifyBackupIn(safety, safetyRoot, nil, &reason)) {
            finish(NO, reason ?: WQML(@"RECOVERY_ERROR_SAFETY_UNAVAILABLE",
                                      @"自动安全备份已不可用，需要人工检查。"), nil);
            return;
        }
        struct stat current = {0};
        if (!wq_stat(container, &current) || !S_ISDIR(current.st_mode) ||
            current.st_dev != [active[@"Device"] intValue] ||
            current.st_ino != [active[@"Inode"] unsignedLongLongValue]) {
            finish(NO, WQML(@"RECOVERY_ERROR_CONTAINER_CHANGED",
                            @"目标 App 容器身份已变化，不能自动回滚。"), nil);
            return;
        }
        BOOL trusted = staged ? WQMRestoreSafetyTrusted(safety, restoreID, current, &reason)
                              : WQMRestoreLegacySafetyTrusted(safety, current, &reason);
        if (!trusted) {
            wq_log(@"recovery %@: refused %@ (%@)", bundleID, safetyPath, reason ?: @"untrusted");
            finish(NO, reason, nil);
            return;
        }
        if (!wq_grant(container)) {
            finish(NO, WQML(@"RECOVERY_ERROR_GRANT_FAILED",
                            @"无法取得目标 App 的访问权限，不能自动回滚。"), nil);
            return;
        }
        if (![wq_container_label(container) isEqualToString:bundleID]) {
            finish(NO, WQML(@"RECOVERY_ERROR_ID_MISMATCH",
                            @"目标 App 的容器标识不再匹配，不能自动回滚。"), nil);
            return;
        }
        WQAppRunState targetState = wq_app_run_state(bundleID);
        if (targetState == WQAppRunStateRunning) {
            finish(NO, [NSString stringWithFormat:
                        WQML(@"RECOVERY_ERROR_APP_RUNNING",
                             @"目标 App 正在运行（pid %d）。请从多任务界面关闭它后再修复。"),
                        wq_process_id_for_bundle(bundleID)], nil);
            return;
        }
        if (targetState == WQAppRunStateUnknown && !targetConfirmedClosed) {
            finish(NO, WQML(@"RECOVERY_ERROR_APP_STATE_UNKNOWN",
                            @"无法确认目标 App 是否已关闭，没有修复。"), nil);
            return;
        }
        report(WQML(@"RECOVERY_PROGRESS", @"正在回滚上次中断的恢复…"));
        if (!WQMRestoreApply(container, parts, safety, nil, &reason)) {
            finish(NO, reason ?: WQML(@"RECOVERY_ERROR_FAILED", @"中断恢复回滚失败。"), nil);
            return;
        }
        NSString *journalPath = active[@"JournalPath"];
        NSString *message = WQML(@"RECOVERY_SUCCESS", @"已从自动安全备份回滚上次中断的恢复。");
        if (staged) {
            // A staged copy an interrupted restore (or an older version) left behind.
            [NSFileManager.defaultManager removeItemAtPath:[WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                [kWQMRestoreStagingPrefix stringByAppendingString:restoreID]] error:nil];
            NSString *note = nil;
            WQMBackupRecord *kept = WQMRestoreCloseJournal(active, journalPath, safety, restoreID, report, &note);
            operation.safetyBackupPath = kept.path;
            if (note) message = [message stringByAppendingFormat:@"\n\n%@", note];
        } else {
            (void)WQMRestoreRemoveJournal(journalPath);
        }
        finish(YES, message, nil);
    });
}

@end
