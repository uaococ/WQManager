#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMTrashStore.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQAppsSupport.h"
#import "WQMMigrationArchive.h"

#import <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSError *WQMArchiveError(NSInteger code, NSString *message)
{
    return [NSError errorWithDomain:@"WQMBackupArchiveService" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *WQMArchiveSafeName(NSString *name)
{
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/:\\?%*|\"<>"];
    NSString *safe = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    safe = [safe stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return safe.length ? safe : @"WQManager Backup";
}

static BOOL WQMArchivePathInsideRoot(NSString *path, NSString *root)
{
    NSString *standardPath = path.stringByStandardizingPath;
    NSString *standardRoot = root.stringByStandardizingPath;
    return [standardPath hasPrefix:[standardRoot stringByAppendingString:@"/"]];
}

static BOOL WQMArchiveVerifyPayload(WQMBackupRecord *backup, NSProgress *progress, NSString **reason)
{
    for (NSString *part in backup.parts) {
        NSString *partPath = [backup.path stringByAppendingPathComponent:part];
        struct stat st = {0};
        if (lstat(partPath.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"ARCHIVE_ERROR_PART_NOT_DIRECTORY",
                                        @"备份中的 %@ 不是普通目录"), part];
            return NO;
        }
        BOOL exists = NO;
        NSString *hash = WQAppsSupportTreeContentSignatureCancellable(partPath, &exists, nil, progress, reason);
        if (!hash || !exists || ![hash isEqualToString:backup.partHashes[part]]) {
            if (reason && !*reason) *reason = [NSString stringWithFormat:
                                               WQML(@"ARCHIVE_ERROR_HASH_MISMATCH",
                                                    @"%@ 的内容哈希不匹配"), part];
            return NO;
        }
    }
    return YES;
}

@implementation WQMBackupArchiveService

+ (NSString *)backupContentTypeIdentifier
{
    return @"com.mumu.wqmanager.backup";
}

- (void)prepareExportForBackup:(WQMBackupRecord *)backup
                    completion:(void (^)(NSURL *_Nullable exportURL, NSError *_Nullable error))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(NSURL *, NSError *) = ^(NSURL *url, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(url, error); });
        };
        if (backup.unsupportedFormat) {
            finish(nil, WQMArchiveError(8, WQML(@"BACKUP_UNSUPPORTED_DETAIL",
                                                @"旧格式备份已不支持，无法恢复，只能删除。")));
            return;
        }
        NSString *root = WQMBackupStore.backupRoot;
        if (!WQMArchivePathInsideRoot(backup.path, root)) {
            finish(nil, WQMArchiveError(1, WQML(@"ARCHIVE_ERROR_OUTSIDE_ROOT",
                                                @"备份不在 WQManager 备份目录内")));
            return;
        }
        NSString *reason = nil;
        WQMBackupRecord *verified = [WQMBackupRecord recordAtPath:backup.path error:&reason];
        if (!verified || !WQMArchiveVerifyPayload(verified, nil, &reason)) {
            finish(nil, WQMArchiveError(2, reason ?: WQML(@"BACKUP_ERROR_VALIDATION",
                                                          @"备份校验失败")));
            return;
        }

        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *name = [NSString stringWithFormat:@"%@_%@.wqbackup",
                          WQMArchiveSafeName(verified.displayName), [stamp stringFromDate:verified.createdAt]];
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
        if (freeBytes < WQM_MIN_FREE_SPACE) {
            finish(nil, WQMArchiveError(5, [NSString stringWithFormat:
                                            WQML(@"ARCHIVE_ERROR_NO_SPACE",
                                                 @"可用空间不足：至少需要 %@，当前 %@。"),
                                            WQMFormatBytes(WQM_MIN_FREE_SPACE),
                                            WQMFormatBytes(freeBytes)]));
            return;
        }
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindExport
                                                                  appName:verified.displayName
                                                         bundleIdentifier:verified.bundleIdentifier];
        operation.backupPath = verified.path;
        operation.bytes = verified.totalBytes;
        [WQMOperationStore updateRecord:operation];

        NSURL *destination = [NSURL fileURLWithPath:
            [NSTemporaryDirectory() stringByAppendingPathComponent:
             [NSString stringWithFormat:@"WQMExport-%@/%@", NSUUID.UUID.UUIDString, name]]
                                           isDirectory:YES];
        NSError *error = nil;
        [NSFileManager.defaultManager createDirectoryAtURL:destination.URLByDeletingLastPathComponent
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:&error];
        if (!error) {
            [NSFileManager.defaultManager copyItemAtURL:[NSURL fileURLWithPath:verified.path]
                                                  toURL:destination
                                                  error:&error];
        }
        if (!error) {
            NSString *validationError = nil;
            WQMBackupRecord *copy = [WQMBackupRecord recordAtPath:destination.path error:&validationError];
            if (!copy || !WQMArchiveVerifyPayload(copy, nil, &reason)) {
                error = WQMArchiveError(3, validationError ?: reason
                                          ?: WQML(@"ARCHIVE_ERROR_EXPORT_VALIDATION",
                                                  @"导出的备份校验失败"));
            }
        }
        operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
        operation.finishedAt = NSDate.date;
        operation.errorMessage = error.localizedDescription ?: @"";
        operation.message = error
            ? WQML(@"ARCHIVE_EXPORT_FAILED", @"导出失败")
            : WQML(@"ARCHIVE_EXPORTED", @"备份包已生成");
        [WQMOperationStore updateRecord:operation];
        if (error) {
            [NSFileManager.defaultManager removeItemAtURL:destination.URLByDeletingLastPathComponent error:nil];
            finish(nil, error);
            return;
        }
        finish(destination, nil);
    });
}

- (void)importBackupAtURL:(NSURL *)sourceURL
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    [self importBackupAtURL:sourceURL adoptStagedDirectory:NO completion:completion];
}

- (void)importStagedMigrationAtURL:(NSURL *)url
    completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    NSURL *folder = url.URLByDeletingLastPathComponent;
    if (!url.isFileURL || ![url.lastPathComponent isEqualToString:@"Backup.wqbackup"] ||
        ![folder.lastPathComponent hasPrefix:@"WQMImport-Migration-"] ||
        ![folder.URLByDeletingLastPathComponent.path.stringByStandardizingPath isEqualToString:NSTemporaryDirectory().stringByStandardizingPath]) {
        completion(nil, WQMArchiveError(4, WQML(@"ARCHIVE_ERROR_IMPORT_INVALID", @"导入的备份包无效")));
        return;
    }
    [self importBackupAtURL:url adoptStagedDirectory:YES completion:completion];
}

- (void)importBackupAtURL:(NSURL *)sourceURL adoptStagedDirectory:(BOOL)adopt
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };
        NSError *error = nil;
        NSURL *temporary = sourceURL;
        if (!adopt) {
            BOOL scoped = [sourceURL startAccessingSecurityScopedResource];
            unsigned long long packageBytes = WQMAppsSupportTreeSize(sourceURL.path);
            unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
            unsigned long long requiredBytes = packageBytes > ULLONG_MAX - WQM_MIN_FREE_SPACE
                ? ULLONG_MAX : packageBytes + WQM_MIN_FREE_SPACE;
            if (freeBytes < requiredBytes) {
                if (scoped) [sourceURL stopAccessingSecurityScopedResource];
                finish(nil, WQMArchiveError(6, [NSString stringWithFormat:
                    WQML(@"ARCHIVE_ERROR_NO_SPACE", @"可用空间不足：至少需要 %@，当前 %@。"),
                    WQMFormatBytes(requiredBytes), WQMFormatBytes(freeBytes)]));
                return;
            }
            temporary = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"WQMImport-%@.wqbackup", NSUUID.UUID.UUIDString]]];
            [NSFileManager.defaultManager copyItemAtURL:sourceURL toURL:temporary error:&error];
            if (scoped) [sourceURL stopAccessingSecurityScopedResource];
            if (error) {
                [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
                finish(nil, error);
                return;
            }
        }

        NSString *reason = nil;
        if ([WQMBackupStore isUnsupportedBackupAtPath:temporary.path]) {
            [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
            finish(nil, WQMArchiveError(8, WQML(@"BACKUP_UNSUPPORTED_DETAIL",
                                                @"旧格式备份已不支持，无法恢复，只能删除。")));
            return;
        }
        WQMBackupRecord *imported = [WQMBackupRecord recordAtPath:temporary.path error:&reason];
        if (!imported || !WQMArchiveVerifyPayload(imported, nil, &reason)) {
            [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
            finish(nil, WQMArchiveError(4, reason ?: WQML(@"ARCHIVE_ERROR_IMPORT_INVALID",
                                                          @"导入的备份包无效")));
            return;
        }

        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindImport
                                                                  appName:imported.displayName
                                                         bundleIdentifier:imported.bundleIdentifier];
        operation.bytes = imported.totalBytes;
        [WQMOperationStore updateRecord:operation];

        NSString *bundleRoot = [[WQMBackupStore backupRoot]
                                stringByAppendingPathComponent:imported.bundleIdentifier];
        [NSFileManager.defaultManager createDirectoryAtPath:bundleRoot
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:&error];
        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
        NSString *base = [stamp stringFromDate:imported.createdAt];
        NSString *destination = [bundleRoot stringByAppendingPathComponent:base];
        NSUInteger sequence = 2;
        while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
            destination = [bundleRoot stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"%@-%lu", base, (unsigned long)sequence++]];
        }
        if (!error) {
            [NSFileManager.defaultManager moveItemAtURL:temporary
                                                  toURL:[NSURL fileURLWithPath:destination]
                                                  error:&error];
        }
        WQMBackupRecord *saved = nil;
        if (!error) {
            NSString *validationError = nil;
            saved = [WQMBackupRecord recordAtPath:destination error:&validationError];
            if (!saved) error = WQMArchiveError(7, validationError
                                                ?: WQML(@"ARCHIVE_ERROR_IMPORT_VALIDATION",
                                                        @"导入后的备份校验失败"));
            if (!saved) {
                [NSFileManager.defaultManager removeItemAtPath:destination error:nil];
            } else {
                // From another device: never a safety backup, whatever its manifest says.
                [WQMBackupStore registerBackup:saved origin:WQMBackupOriginImported safetyFor:nil];
            }
        }
        operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
        operation.finishedAt = NSDate.date;
        operation.backupPath = saved.path ?: @"";
        operation.errorMessage = error.localizedDescription ?: @"";
        operation.message = error
            ? WQML(@"ARCHIVE_IMPORT_FAILED", @"导入失败")
            : WQML(@"ARCHIVE_IMPORTED", @"备份已导入");
        [WQMOperationStore updateRecord:operation];
        if (!error) {
            [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        }
        if (error) {
            [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
            finish(nil, error);
            return;
        }
        finish(saved, nil);
    });
}

#pragma mark Migration

- (NSProgress *)prepareMigrationForBackup:(WQMBackupRecord *)backup
    completion:(void (^)(NSURL *, NSString *, NSError *))completion
{
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
            [@"WQMExport-Migration-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
        NSURL *file = [folder URLByAppendingPathComponent:
            [WQMArchiveSafeName(backup.displayName) stringByAppendingPathExtension:@"wqmtransfer"] isDirectory:NO];
        NSString *staged = [folder.path stringByAppendingPathComponent:@"Backup.wqbackup"];
        NSString *digest = nil;
        NSString *reason = nil;
        WQMBackupRecord *verified = backup.unsupportedFormat ? nil
            : [WQMBackupRecord recordAtPath:backup.path error:&reason];
        if (!verified) {
            error = WQMArchiveError(8, backup.unsupportedFormat
                ? WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。")
                : reason ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败"));
        } else if (!WQMArchiveVerifyPayload(verified, progress, &reason)) {
            error = WQMArchiveError(2, reason ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败"));
        }
        BOOL ok = !error && [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO
                                                                    attributes:@{NSFilePosixPermissions:@0700} error:&error];
        ok = ok && [NSFileManager.defaultManager copyItemAtPath:verified.path toPath:staged error:&error];
        if (ok && !progress.cancelled) {
            digest = [WQMMigrationArchive packDirectory:[NSURL fileURLWithPath:staged isDirectory:YES]
                                                 toFile:file cancellation:progress error:&error];
        }
        [NSFileManager.defaultManager removeItemAtPath:staged error:nil];
        if (!digest) [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) {
                [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
                completion(nil, nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
                return;
            }
            progress.completedUnitCount = 1;
            completion(digest ? file : nil, digest, digest ? nil : error);
        });
    });
    return progress;
}

- (void)trashBackups:(NSArray<WQMBackupRecord *> *)backups
          completion:(void (^)(NSUInteger trashed, NSArray<NSString *> *failures))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *root = WQMBackupStore.backupRoot;
        NSMutableArray<NSString *> *failures = [NSMutableArray new];
        // Checked on disk first, like the old permanent delete: only backups
        // that may go are planned into the bin session.
        NSMutableArray<WQMBackupRecord *> *planned = [NSMutableArray new];
        NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray new];
        for (WQMBackupRecord *backup in backups) {
            NSString *label = backup.displayName.length ? backup.displayName : backup.bundleIdentifier;
            if (!WQMArchivePathInsideRoot(backup.path, root)) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@", label,
                    WQML(@"ARCHIVE_ERROR_DELETE_OUTSIDE_ROOT", @"备份路径不在 WQManager 备份目录内")]];
                continue;
            }
            NSString *reason = nil;
            // An old-format backup sits under the legacy _encrypted folder; it
            // moves as it is, so it can still be deleted from the bin.
            WQMBackupRecord *verified = backup.unsupportedFormat
                ? ([backup.path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"_encrypted"]
                   ? [WQMBackupRecord unsupportedRecordAtPath:backup.path] : nil)
                : [WQMBackupRecord recordAtPath:backup.path error:&reason];
            if (!verified) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@", label,
                    reason ?: WQML(@"ARCHIVE_ERROR_RECORD_INVALID", @"备份记录无效")]];
                continue;
            }
            // Protection keeps a backup from being deleted, except an old-format
            // one: it cannot be opened, nor can its protection be turned off.
            if (verified.protectedBackup && !verified.unsupportedFormat) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@", label,
                    WQML(@"BACKUP_PROTECTED_DELETE", @"请先取消重要备份保护，再删除这份备份。")]];
                continue;
            }
            NSString *standardRoot = root.stringByStandardizingPath;
            NSString *standardPath = verified.path.stringByStandardizingPath;
            NSString *relative = [standardPath hasPrefix:[standardRoot stringByAppendingString:@"/"]]
                ? [standardPath substringFromIndex:standardRoot.length + 1] : @"";
            if (relative.pathComponents.count != 2) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@", label,
                    WQML(@"ARCHIVE_ERROR_DELETE_OUTSIDE_ROOT", @"备份路径不在 WQManager 备份目录内")]];
                continue;
            }
            NSDateFormatter *stamp = [NSDateFormatter new];
            stamp.locale = WQMLanguageManager.sharedManager.locale;
            [stamp setLocalizedDateFormatFromTemplate:@"yMMMdjm"];
            NSString *name = verified.createdAt
                ? [NSString stringWithFormat:@"%@ · %@", label, [stamp stringFromDate:verified.createdAt]]
                : label;
            NSMutableDictionary<NSString *, id> *entry = [@{
                @"Name": [NSString stringWithFormat:@"item-%lu", (unsigned long)planned.count],
                @"DisplayName": name,
                @"OriginalPath": verified.path,
                @"BundleID": verified.bundleIdentifier ?: @"",
                @"Bytes": @(verified.totalBytes),
                @"Directory": @YES,
                WQMTrashItemKindKey: WQMTrashItemKindBackup,
                WQMTrashItemBackupRelativePathKey: relative,
                WQMTrashItemBackupUnsupportedFormatKey: @(verified.unsupportedFormat),
            } mutableCopy];
            WQMBackupRegistryEntry *row = [WQMBackupRegistry entryForPath:verified.path];
            if (row) entry[WQMTrashItemBackupRegistryEntryKey] = row.dictionary;
            [planned addObject:verified];
            [entries addObject:entry];
        }

        NSUInteger trashed = 0;
        NSString *session = planned.count
            ? [WQMTrashStore prepareSessionForLevel:@"backups" source:root items:entries] : nil;
        if (planned.count && !session) {
            for (WQMBackupRecord *verified in planned) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@",
                    verified.displayName.length ? verified.displayName : verified.bundleIdentifier,
                    WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")]];
            }
            planned = [NSMutableArray new];
        }
        for (NSUInteger index = 0; index < planned.count; index++) {
            WQMBackupRecord *verified = planned[index];
            WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindDeleteBackup
                                                                      appName:verified.displayName
                                                             bundleIdentifier:verified.bundleIdentifier];
            operation.backupPath = verified.path;
            operation.safetyBackupPath = session ?: @"";
            operation.bytes = verified.totalBytes;
            [WQMOperationStore updateRecord:operation];
            NSString *destination = [session stringByAppendingPathComponent:entries[index][@"Name"]];
            NSError *error = nil;
            if (rename(verified.path.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
                error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{
                    NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] ?: @""}];
            } else {
                int folder = open(verified.path.stringByDeletingLastPathComponent.fileSystemRepresentation,
                                  O_RDONLY | O_CLOEXEC);
                if (folder >= 0) { (void)fsync(folder); close(folder); }
                [WQMBackupRegistry removeEntryForPath:verified.path];
                trashed += 1;
            }
            operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
            operation.finishedAt = NSDate.date;
            operation.errorMessage = error.localizedDescription ?: @"";
            operation.message = error
                ? WQML(@"ARCHIVE_DELETE_FAILED", @"删除备份失败")
                : WQML(@"ARCHIVE_TRASHED", @"备份已移入回收站");
            [WQMOperationStore updateRecord:operation];
            if (error) {
                [failures addObject:[NSString stringWithFormat:@"%@：%@",
                    verified.displayName.length ? verified.displayName : verified.bundleIdentifier,
                    error.localizedDescription ?: @""]];
            }
        }
        if (session && !trashed) [WQMTrashStore discardEmptySessionAtPath:session];
        if (trashed) [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(trashed, failures); });
    });
}

+ (BOOL)restoreTrashedBackup:(WQMTrashItem *)item error:(NSError **)error
{
    NSString *relative = item.backupRelativePath;
    NSArray<NSString *> *parts = relative.pathComponents;
    BOOL shape = parts.count == 2 &&
        (item.backupUnsupportedFormat ? [parts[0] isEqualToString:@"_encrypted"]
                              : ![parts[0] isEqualToString:@"_encrypted"]);
    if (!shape || !item.path.length) {
        if (error) *error = WQMArchiveError(9, WQML(@"ARCHIVE_ERROR_RECORD_INVALID", @"备份记录无效"));
        return NO;
    }
    // Read it where it sits first: an unreadable backup, or one whose
    // fingerprint no longer matches its registry row, stays in the bin.
    NSString *reason = nil;
    NSString *fingerprint = nil;
    if (item.backupUnsupportedFormat) {
        if (![WQMBackupStore isUnsupportedBackupAtPath:item.path]) {
            if (error) *error = WQMArchiveError(9, WQML(@"ARCHIVE_ERROR_RECORD_INVALID", @"备份记录无效"));
            return NO;
        }
        fingerprint = [WQMBackupStore unsupportedFingerprintAtPath:item.path];
    } else {
        WQMBackupRecord *record = [WQMBackupRecord recordAtPath:item.path error:&reason];
        if (!record) {
            if (error) *error = WQMArchiveError(9, reason ?: WQML(@"ARCHIVE_ERROR_RECORD_INVALID", @"备份记录无效"));
            return NO;
        }
        fingerprint = [WQMBackupRegistry contentDigestOfFingerprint:record.manifestFingerprint];
    }
    WQMBackupRegistryEntry *row = item.backupRegistryEntry
        ? [WQMBackupRegistryEntry entryWithKey:relative dictionary:item.backupRegistryEntry] : nil;
    if (item.backupRegistryEntry && (!row || ![row.fingerprint isEqualToString:fingerprint ?: @""])) {
        if (error) *error = WQMArchiveError(10, WQML(@"BACKUP_TRASH_RESTORE_CHANGED",
            @"这份备份在回收站里被改动过，与删除时的记录不一致，没有还原。"));
        return NO;
    }

    NSString *root = WQMBackupStore.backupRoot;
    NSString *folder = [root stringByAppendingPathComponent:parts[0]];
    NSError *folderError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder
                                 withIntermediateDirectories:YES attributes:nil error:&folderError]) {
        if (error) *error = folderError;
        return NO;
    }
    // The place may have been taken since (a new backup in the same second):
    // the restored one goes beside it, and its registry row follows the name.
    NSString *destination = [folder stringByAppendingPathComponent:parts[1]];
    NSString *restoredRelative = relative;
    NSUInteger sequence = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
        NSString *leaf = [NSString stringWithFormat:@"%@-%lu", parts[1], (unsigned long)sequence++];
        destination = [folder stringByAppendingPathComponent:leaf];
        restoredRelative = [parts[0] stringByAppendingPathComponent:leaf];
    }
    if (rename(item.path.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithUTF8String:strerror(errno)] ?: @""}];
        return NO;
    }
    int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (directory >= 0) { (void)fsync(directory); close(directory); }
    if (row) {
        row.relativePath = restoredRelative;
        [WQMBackupRegistry registerEntry:row];
    }
    [WQMTrashStore discardEmptySessionAtPath:item.path.stringByDeletingLastPathComponent];
    [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
    return YES;
}

@end

