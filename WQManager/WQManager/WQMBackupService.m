#import "WQMBackupStorage.h"
#import "WQMBackupService.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"

#import <errno.h>
#import <math.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMBackupManifestName = @"manifest.plist";
static NSString *const kWQMBackupStagingPrefix = @".incomplete-";

/// What lstat says about one entry, in the fields the tree signatures use.
static NSDictionary<NSString *, id> *WQMBackupEntryFacts(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return nil;
    NSMutableDictionary *facts = [@{
        @"type": @((uint64_t)(st.st_mode & S_IFMT)),
        @"mode": @((uint64_t)(st.st_mode & 07777)),
        @"inode": @((uint64_t)st.st_ino),
        @"size": @((uint64_t)st.st_size),
        @"mtime": @((double)st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9),
        @"ctime": @((double)st.st_ctimespec.tv_sec + st.st_ctimespec.tv_nsec / 1e9),
    } mutableCopy];
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t length = readlink(path.fileSystemRepresentation, target, sizeof(target) - 1);
        if (length >= 0) facts[@"link"] = [[NSString alloc] initWithBytes:target length:(NSUInteger)length
                                                                 encoding:NSUTF8StringEncoding] ?: @"?";
    }
    return facts;
}

/// What the person reads when a backup fails. Data that kept changing usually
/// means the app is still running (background audio, downloads, sync), which
/// the running check does not always see: say so and what to do, and keep the
/// technical detail underneath for a report.
static NSString *WQMBackupFailureMessage(NSString *failure)
{
    NSString *changed = WQML(@"BACKUP_ERROR_SOURCE_CHANGED", @"App 数据在备份过程中发生变化，未生成完整备份");
    BOOL keptChanging = [failure containsString:@"changed while it was read"] ||
        [failure containsString:@"复制过程中源文件已变化"] || [failure isEqualToString:changed];
    if (!keptChanging) return failure;
    NSString *advice = WQML(@"BACKUP_ERROR_APP_BUSY",
        @"备份时 App 的数据一直在变化，没有生成完整备份。请确认这个 App 没有在运行（包括后台播放、下载或同步）：在多任务界面完全关闭它，稍等片刻后重试。");
    if ([failure isEqualToString:changed]) return advice;
    return [NSString stringWithFormat:@"%@\n\n%@", advice,
            [NSString stringWithFormat:WQML(@"BACKUP_ERROR_DETAIL", @"详细信息：%@"), failure]];
}

/// How many times entries that changed while a part was copied are read again.
static const NSUInteger kWQMBackupRecopyRounds = 3;

/// The entries of `root`, relative path → facts, leaving out the subtrees of
/// the top-level names in `excludedTop`. Nil, with `errorOut` set, when the
/// tree cannot be listed.
static NSDictionary<NSString *, NSDictionary *> *WQMBackupTreeFacts(NSString *root, NSSet<NSString *> *excludedTop,
                                                                   NSString **errorOut)
{
    NSArray<NSString *> *paths = WQAppsSupportCompleteTreePaths(root, nil, errorOut);
    if (!paths) return nil;
    NSMutableDictionary *facts = [NSMutableDictionary dictionaryWithCapacity:paths.count];
    for (NSString *relative in paths) {
        if (excludedTop.count && [excludedTop containsObject:relative.pathComponents.firstObject]) continue;
        NSDictionary *entry = WQMBackupEntryFacts([root stringByAppendingPathComponent:relative]);
        if (entry) facts[relative] = entry;
    }
    return facts;
}

/// Whether a copied entry still matches its source in what a reader of the
/// backup would notice: kind, permissions, link target, and for a file its size
/// and modification time. Folder times, inode numbers and change times are left
/// out: they move when nothing a reader sees has changed (the copy itself sets
/// them, and system services touch them on their own).
static BOOL WQMBackupFactsMatch(NSDictionary *source, NSDictionary *copy)
{
    if (!source || !copy) return NO;
    if (![source[@"type"] isEqual:copy[@"type"]] || ![source[@"mode"] isEqual:copy[@"mode"]]) return NO;
    if (source[@"link"] || copy[@"link"]) return [source[@"link"] isEqual:copy[@"link"]];
    if ([source[@"type"] unsignedLongLongValue] != S_IFREG) return YES;
    return [source[@"size"] isEqual:copy[@"size"]] &&
        fabs([source[@"mtime"] doubleValue] - [copy[@"mtime"] doubleValue]) < 0.001;
}

/// Relative paths, sorted, whose entry is missing on one side or does not match.
static NSArray<NSString *> *WQMBackupDifferences(NSDictionary<NSString *, NSDictionary *> *source,
                                               NSDictionary<NSString *, NSDictionary *> *copy)
{
    NSMutableSet<NSString *> *paths = [NSMutableSet setWithArray:source.allKeys];
    [paths addObjectsFromArray:copy.allKeys];
    NSMutableArray<NSString *> *differences = [NSMutableArray new];
    for (NSString *relative in paths) {
        if (!WQMBackupFactsMatch(source[relative], copy[relative])) [differences addObject:relative];
    }
    [differences sortUsingSelector:@selector(compare:)];
    return differences;
}

/// Brings the copy of a part in line with its source, entry by entry, for
/// entries that changed after the whole part was copied: a file is read again,
/// one that is gone is removed from the copy. Repeats while something still
/// differs, up to kWQMBackupRecopyRounds times. Returns the relative paths that
/// were still changing after the last round (the copy keeps what was read last),
/// or nil with `errorOut` set when a tree cannot be listed.
static NSArray<NSString *> *WQMBackupSettleCopy(NSString *source, NSString *destination, NSSet<NSString *> *excludedTop,
                                               NSString **errorOut)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSUInteger round = 0;; round++) {
        NSDictionary *sourceFacts = WQMBackupTreeFacts(source, excludedTop, errorOut);
        NSDictionary *copyFacts = sourceFacts ? WQMBackupTreeFacts(destination, nil, errorOut) : nil;
        if (!sourceFacts || !copyFacts) return nil;
        NSArray<NSString *> *differences = WQMBackupDifferences(sourceFacts, copyFacts);
        if (!differences.count) return @[];
        if (round == kWQMBackupRecopyRounds) return differences;
        NSMutableSet<NSString *> *handled = [NSMutableSet new];
        for (NSString *relative in differences) {
            // A folder read again brings its contents with it.
            BOOL covered = NO;
            for (NSString *ancestor = relative.stringByDeletingLastPathComponent; ancestor.length;
                 ancestor = ancestor.stringByDeletingLastPathComponent) {
                if ([handled containsObject:ancestor]) { covered = YES; break; }
            }
            if (covered) continue;
            NSString *from = [source stringByAppendingPathComponent:relative];
            NSString *to = [destination stringByAppendingPathComponent:relative];
            if (!sourceFacts[relative]) {
                // Only what the source really no longer has. A copy listed under another
                // spelling of its source's name (composed or decomposed characters name the
                // same entry to the file system) is not an extra: removing it would leave
                // the backup without that entry, noted as one that "kept changing".
                struct stat gone;
                if (lstat(from.fileSystemRepresentation, &gone) != 0 && errno == ENOENT) [fm removeItemAtPath:to error:nil];
            } else {
                NSString *copyError = nil;
                if (!wq_copy_entry(from, to, &copyError))
                    wq_log(@"backup recopy %@: %@", relative, copyError ?: @"failed");
            }
            [handled addObject:relative];
        }
    }
}

static BOOL WQMSyncFile(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    // The manifest is small: flush it past the drive's cache too.
    BOOL ok = fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0;
    close(fd);
    return ok;
}

static BOOL WQMSyncDirectory(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    BOOL ok = (fsync(fd) == 0);
    close(fd);
    return ok;
}

@implementation WQMBackupService {
    WQMBackupPhase _reportedPhase;
    double _reportedFraction;
    CFAbsoluteTime _reportedTime;
}

/// At most every 0.1 s or 0.5 % within a phase (a new phase and the end always
/// go through), so progress reports cannot flood the main queue.
- (void)reportPhase:(WQMBackupPhase)phase fraction:(double)fraction
{
    void (^handler)(WQMBackupPhase, double) = self.phaseHandler;
    if (!handler) return;
    fraction = MAX(0, MIN(1, fraction));
    @synchronized (self) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        BOOL samePhase = _reportedPhase == phase && _reportedTime > 0;
        if (samePhase && fraction < 1 && fraction - _reportedFraction < 0.005 && now - _reportedTime < 0.1) return;
        _reportedPhase = phase;
        _reportedFraction = fraction;
        _reportedTime = now;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ handler(phase, fraction); });
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _origin = WQMBackupOriginLocal;
    }
    return self;
}

- (void)backupApp:(WQMAppModel *)app
            scope:(NSInteger)scope
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    WQMBackupScopeDescriptor *selection = [WQMBackupScopeDescriptor descriptorForScope:(WQMBackupScope)scope];
    [self backupApp:app selection:selection reason:reason progress:progress completion:completion];
}

- (void)backupApp:(WQMAppModel *)app
        selection:(WQMBackupScopeDescriptor *)descriptor
           reason:(NSString *)reason
         progress:(void (^)(NSString *))progress
       completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block WQMOperationRecord *operation = nil;
        // Entries that kept changing while they were copied; filled in per part below.
        NSMutableArray<NSString *> *changedDuringBackup = [NSMutableArray new];
        void (^report)(NSString *) = ^(NSString *status) {
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
        };
        // Borrowed for the whole backup and given back in finish, which every
        // exit goes through, so no other work can release it mid-copy.
        __block NSString *borrowedPath = nil;
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            if (borrowedPath) { wq_grant_release(borrowedPath); borrowedPath = nil; }
            if (operation) {
                operation.status = backup ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
                operation.finishedAt = NSDate.date;
                operation.backupPath = backup.path ?: operation.backupPath;
                operation.bytes = backup.totalBytes;
                operation.errorMessage = error.localizedDescription ?: @"";
                if (backup && changedDuringBackup.count) {
                    operation.message = [NSString stringWithFormat:
                        WQML(@"BACKUP_CHANGED_DURING", @"%lu 个文件在备份期间一直在变化，备份里保存的是最后一次读到的版本。"),
                        (unsigned long)changedDuringBackup.count];
                }
                [WQMOperationStore updateRecord:operation];
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };

        if (!descriptor || descriptor.relativePaths.count == 0) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:1
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_INVALID_SCOPE", @"备份范围无效")}]);
            return;
        }
        operation = [WQMOperationStore beginOperation:
                     reason.length ? WQMOperationKindSafetyBackup : WQMOperationKindBackup
                                               appName:app.displayName
                                      bundleIdentifier:app.bundleIdentifier];
        operation.scope = descriptor.title;
        operation.reason = reason ?: @"";
        [WQMOperationStore updateRecord:operation];
        if (!WQAppsSupportBundleIDValid(app.bundleIdentifier) ||
            !app.accessAvailable || !app.identityKnown) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:2
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_NO_ACCESS",
                                                            @"当前 App 缺少有效访问或容器身份")}]);
            return;
        }

        struct stat containerStat = {0};
        if (!wq_stat(app.containerPath, &containerStat) || !S_ISDIR(containerStat.st_mode) ||
            containerStat.st_dev != app.containerDevice || containerStat.st_ino != app.containerInode) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:3
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_CONTAINER_CHANGED",
                                                            @"App 容器在扫描后发生变化，请刷新后重试")}]);
            return;
        }
        NSString *label = wq_container_label(app.containerPath);
        if (![label isEqualToString:app.bundleIdentifier]) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:4
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_ID_MISMATCH",
                                                            @"App 容器标识不再匹配")}]);
            return;
        }
        // A running app can be mid-write: its database and journal files would
        // be copied at different moments and not match each other.
        if (wq_app_run_state(app.bundleIdentifier) == WQAppRunStateRunning) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:7
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_APP_RUNNING",
                                                            @"App 正在运行。请在多任务界面关闭它后再备份。")}]);
            return;
        }
        if (wq_grant_acquire(app.containerPath)) {
            borrowedPath = app.containerPath;
        } else {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:5
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_GRANT_FAILED",
                                                            @"无法取得 App 容器访问权限")}]);
            return;
        }

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [[WQMBackupStore backupRoot]
                          stringByAppendingPathComponent:app.bundleIdentifier];
        NSError *fileError = nil;
        // The app's folder in the library is made when the backup is published.
        [WQMBackupStorage prepareDirectories];
        if (![fm createDirectoryAtPath:WQMBackupStore.backupRoot withIntermediateDirectories:YES attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(WQMBackupStore.backupRoot);
        if (freeBytes < WQM_MIN_FREE_SPACE) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:6
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       [NSString stringWithFormat:
                                                        WQML(@"BACKUP_ERROR_NO_SPACE",
                                                             @"可用空间不足：至少需要 %@，当前 %@。"),
                                                        WQMFormatBytes(WQM_MIN_FREE_SPACE),
                                                        WQMFormatBytes(freeBytes)]}]);
            return;
        }

        NSDate *created = NSDate.date;
        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
        NSString *baseName = [stamp stringFromDate:created];
        // Copied outside the library, which the Files app may show, and moved in
        // by one rename once complete.
        [WQMBackupStorage prepareDirectories];
        NSString *staging = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                             [kWQMBackupStagingPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }

        NSMutableArray<NSString *> *parts = [NSMutableArray new];
        NSMutableDictionary<NSString *, NSString *> *hashes = [NSMutableDictionary new];
        NSMutableSet<NSString *> *missingParts = [NSMutableSet new];
        NSMutableArray<NSString *> *excludedPaths = [NSMutableArray new];
        unsigned long long totalBytes = 0;
        NSString *failure = nil;

        NSUInteger partIndex = 0, partCount = MAX(descriptor.relativePaths.count, (NSUInteger)1);
        for (NSString *part in descriptor.relativePaths) {
            @autoreleasepool {
                [self reportPhase:WQMBackupPhaseCopy fraction:(double)partIndex / partCount];
                [self reportPhase:WQMBackupPhaseCheck fraction:(double)partIndex / partCount];
                partIndex++;
                report([NSString stringWithFormat:WQML(@"BACKUP_PROGRESS_PART", @"正在备份 %@…"), part]);
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                int sourceFD = WQOpenDirectoryNoLinks(source);
                if (sourceFD < 0 && errno != ENOENT) {
                    failure = WQML(@"BACKUP_SELECTION_UNAVAILABLE", @"所选目录含链接、已变化或不可访问，请刷新后重试。");
                    break;
                }
                if (sourceFD >= 0) close(sourceFD);
                struct stat sourceStat = {0};
                if (!wq_stat(source, &sourceStat)) {
                    if (errno == ENOENT) { [missingParts addObject:part]; continue; }
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_READ_PART", @"无法读取 %@"), part];
                    break;
                }
                if (!S_ISDIR(sourceStat.st_mode)) {
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_PART_NOT_DIRECTORY", @"%@ 不是目录"), part];
                    break;
                }

                // Quick backups leave out Library/Caches, as Apple's own backups do:
                // the system and the app change and purge it all the time.
                NSSet<NSString *> *excludedTop = (descriptor.scope == WQMBackupScopeQuick && [part isEqualToString:@"Library"])
                    ? [NSSet setWithObject:@"Caches"] : [NSSet set];
                for (NSString *name in excludedTop) [excludedPaths addObject:[part stringByAppendingPathComponent:name]];

                NSString *destination = [staging stringByAppendingPathComponent:part];
                if (!wq_copy_contents_paced_excluding(source, destination, excludedTop, nil, &failure)) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_COPY_PART", @"复制 %@ 失败"), part];
                    break;
                }

                // Entry by entry, as backup tools do: what changed after it was
                // copied is read again; what keeps changing is noted in the
                // manifest instead of failing the whole backup.
                NSArray<NSString *> *unsettled = WQMBackupSettleCopy(source, destination, excludedTop, &failure);
                [self reportPhase:WQMBackupPhaseCopy fraction:(double)partIndex / partCount];
                if (!unsettled) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_VERIFY_PART", @"无法验证 %@"), part];
                    break;
                }
                for (NSString *relative in unsettled) {
                    [changedDuringBackup addObject:[part stringByAppendingPathComponent:relative]];
                    wq_log(@"backup %@: %@/%@ kept changing; the backup keeps the last version read",
                           app.bundleIdentifier, part, relative);
                }

                BOOL destinationExists = NO;
                unsigned long long destinationBytes = 0;
                if (!WQAppsSupportTreeDigests(destination, &destinationExists, NULL, NULL, &destinationBytes, &failure) ||
                    !destinationExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_VERIFY_PART", @"无法验证 %@"), part];
                    break;
                }
                totalBytes += destinationBytes;

                BOOL stagedExists = NO;
                report([NSString stringWithFormat:
                        WQML(@"BACKUP_PROGRESS_VERIFY_PART", @"正在校验 %@…"), part]);
                NSString *contentHash = WQAppsSupportTreeContentSignaturePaced(
                    destination, &stagedExists,
                    nil, &failure);
                if (!contentHash || !stagedExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_HASH_PART", @"无法校验 %@"), part];
                    break;
                }
                hashes[part] = contentHash;
                [parts addObject:part];
                [self reportPhase:WQMBackupPhaseCheck fraction:(double)partIndex / partCount];
            }
        }

        // A part that did not exist must not have appeared meanwhile: the backup
        // would say the app had no such folder when it now has one.
        if (!failure) {
            for (NSString *part in missingParts) {
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                struct stat absent;
                if (lstat(source.fileSystemRepresentation, &absent) != 0 && errno == ENOENT) continue;
                failure = WQML(@"BACKUP_ERROR_SOURCE_CHANGED", @"App 数据在备份过程中发生变化，未生成完整备份");
                break;
            }
        }

        NSString *systemVersion = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"unknown";
        NSMutableDictionary *manifest = [@{
            @"Complete": @YES,
            @"Format": descriptor.scope == WQMBackupScopeCustom ? @3 : @2,
            @"BundleID": app.bundleIdentifier,
            @"DisplayName": app.displayName ?: app.bundleIdentifier,
            @"Scope": descriptor.title,
            @"ScopeCode": descriptor.scope == WQMBackupScopeCustom ? @"custom" :
                (descriptor.scope == WQMBackupScopeFull ? @"full" : @"quick"),
            @"RequestedParts": descriptor.relativePaths,
            @"Reason": reason ?: @"",
            @"Created": created,
            @"Parts": parts,
            @"PartHashes": hashes,
            @"TotalBytes": @(totalBytes),
            @"SystemVersion": systemVersion,
            @"SourceDevice": @(app.containerDevice),
            @"SourceInode": @(app.containerInode),
        } mutableCopy];
        if (excludedPaths.count) manifest[@"ExcludedPaths"] = excludedPaths;
        if (self.safetyFor.length) manifest[@"SafetyFor"] = self.safetyFor;
        if (changedDuringBackup.count) {
            manifest[@"ChangedDuringBackupCount"] = @(changedDuringBackup.count);
            manifest[@"ChangedDuringBackup"] = changedDuringBackup.count > 200
                ? [changedDuringBackup subarrayWithRange:NSMakeRange(0, 200)] : changedDuringBackup;
        }
        NSString *manifestPath = [staging stringByAppendingPathComponent:kWQMBackupManifestName];
        if (!failure && ![manifest writeToFile:manifestPath atomically:YES]) {
            failure = WQML(@"BACKUP_ERROR_WRITE_MANIFEST", @"无法写入备份清单");
        }
        if (!failure && (!WQMSyncFile(manifestPath) || !WQMSyncDirectory(staging))) {
            failure = WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
        }

        WQMBackupRecord *record = nil;
        NSString *finalPath = nil;
        [self reportPhase:WQMBackupPhaseCopy fraction:1];
        [self reportPhase:WQMBackupPhaseCheck fraction:1];
        if (!failure && self.destinationPath.length) {
            // A given place (a restore's safety backup): exactly there, never next to something.
            root = self.destinationPath.stringByDeletingLastPathComponent;
            finalPath = self.destinationPath;
            if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
                failure = fileError.localizedDescription ?: WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
                finalPath = nil;
            } else if (rename(staging.fileSystemRepresentation, finalPath.fileSystemRepresentation) != 0) {
                failure = [NSString stringWithFormat:WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
                finalPath = nil;   // something else was there: not ours to remove
            } else {
                (void)WQMSyncDirectory(root);
                NSString *validationError = nil;
                record = [WQMBackupRecord recordAtPath:finalPath error:&validationError];
                if (!record) failure = validationError ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
            }
        } else if (!failure) {
            if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
                failure = fileError.localizedDescription ?: WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
            }
            finalPath = [root stringByAppendingPathComponent:baseName];
            NSUInteger sequence = 2;
            while ([fm fileExistsAtPath:finalPath]) {
                finalPath = [root stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"%@-%lu", baseName, (unsigned long)sequence++]];
            }
            if (rename(staging.fileSystemRepresentation, finalPath.fileSystemRepresentation) != 0) {
                failure = [NSString stringWithFormat:
                           WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
            } else {
                (void)WQMSyncDirectory(root);
                NSString *validationError = nil;
                record = [WQMBackupRecord recordAtPath:finalPath error:&validationError];
                if (!record) failure = validationError ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
            }
        }

        if (failure) {
            if ([fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
            if (finalPath && [fm fileExistsAtPath:finalPath]) {
                [fm removeItemAtPath:finalPath error:nil];
                (void)WQMSyncDirectory(root);
            }
            wq_log(@"backup %@: FAILED (%@)", app.bundleIdentifier, failure);
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:10
                                        userInfo:@{NSLocalizedDescriptionKey: WQMBackupFailureMessage(failure)}]);
            return;
        }

        [WQMBackupStore registerBackup:record origin:self.origin safetyFor:self.safetyFor];
        wq_log(@"backup %@: OK (%@)", app.bundleIdentifier, finalPath);
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        finish(record, nil);
    });
}

@end

