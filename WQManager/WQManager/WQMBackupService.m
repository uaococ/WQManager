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
#import <stdio.h>
#import <math.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMBackupManifestName = @"manifest.plist";
static NSString *const kWQMBackupStagingPrefix = @".incomplete-";

static int WQMBackupOpenDirectory(NSString *path)
{
    int fd = WQOpenDirectoryNoLinks(path);
    if (fd < 0 && (errno == EACCES || errno == EPERM) && wq_grant(path)) fd = WQOpenDirectoryNoLinks(path);
    return fd;
}

static BOOL WQMBackupStat(NSString *path, struct stat *info)
{
    if (wq_stat(path, info)) return YES;
    if (errno != EACCES && errno != EPERM) return NO;
    if (!wq_grant(path)) return NO;
    return wq_stat(path, info);
}

/// What lstat says about one entry, in the fields the tree signatures use.
static NSDictionary<NSString *, id> *WQMBackupEntryFacts(NSString *path)
{
    struct stat st;
    if (WQAppsSupportLstatWithGrant(path, &st) != 0) return nil;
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
        ssize_t length = WQAppsSupportReadlinkWithGrant(path, target, sizeof(target) - 1);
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

/// Calls `visit` for every entry under `root`, relative path → facts, leaving
/// out the subtrees of the top-level names in `excludedTop`. Entries are visited
/// one at a time so a container with hundreds of thousands of files never has
/// its whole tree held in memory. NO, with `errorOut` set, when the tree cannot
/// be listed.
static BOOL WQMBackupWalkTree(NSString *root, NSSet<NSString *> *excludedTop, NSString **errorOut,
                              BOOL (^visit)(NSString *relative, NSDictionary *facts))
{
    NSString *failure = nil;
    NSError *scanError = nil;
    for (int attempt = 0; attempt < 2; attempt++) {
        failure = nil;
        scanError = nil;
        __block NSError *handlerError = nil;
        __block NSURL *handlerURL = nil;
        NSURL *url = [NSURL fileURLWithPath:root isDirectory:YES];
        NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLFileResourceTypeKey] options:0
            errorHandler:^BOOL(NSURL *item, NSError *error) {
                handlerURL = item;
                handlerError = error;
                return NO;
            }];
        if (!enumerator) {
            failure = [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
            break;
        }
        for (NSURL *item in enumerator) {
            @autoreleasepool {
                NSArray<NSString *> *components = item.pathComponents;
                NSUInteger depth = enumerator.level;
                if (!depth || depth >= components.count) {
                    failure = [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
                    break;
                }
                NSRange relativeRange = NSMakeRange(components.count - depth, depth);
                NSString *relative = [[components subarrayWithRange:relativeRange] componentsJoinedByString:@"/"];
                if (depth == 1 && [excludedTop containsObject:relative]) {
                    [enumerator skipDescendants];
                    continue;
                }
                NSString *type = nil;
                [item getResourceValue:&type forKey:NSURLFileResourceTypeKey error:NULL];
                // Sockets, pipes and device nodes are left out of backups (see WQMFileCopy.h).
                if ([type isEqualToString:NSURLFileResourceTypeSocket] ||
                    [type isEqualToString:NSURLFileResourceTypeNamedPipe] ||
                    [type isEqualToString:NSURLFileResourceTypeCharacterSpecial] ||
                    [type isEqualToString:NSURLFileResourceTypeBlockSpecial]) continue;
                NSDictionary *facts = WQMBackupEntryFacts(item.path);
                if (facts && !visit(relative, facts)) return YES;
            }
        }
        if (failure) break;
        scanError = handlerError;
        if (!scanError) return YES;
        if (attempt == 0 && WQAppsSupportErrorIsPermission(scanError)) {
            NSString *failedPath = handlerURL.path ?: root;
            if (WQAppsSupportRequestAccessIfAvailable(failedPath)) continue;
            if (![failedPath isEqualToString:root] && WQAppsSupportRequestAccessIfAvailable(root)) continue;
        }
        if (errorOut) *errorOut = scanError.localizedDescription ?:
            [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
        return NO;
    }
    if (errorOut) *errorOut = failure ?: [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
    return NO;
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
/// Both trees are walked one entry at a time: on a 200 GB container the two full
/// property maps this replaced could reach gigabytes and get the app killed.
static NSArray<NSString *> *WQMBackupDifferencesStreaming(NSString *source, NSString *destination,
                                                          NSSet<NSString *> *excludedTop, NSString **errorOut)
{
    NSMutableSet<NSString *> *differences = [NSMutableSet new];
    BOOL listed = WQMBackupWalkTree(source, excludedTop, errorOut, ^BOOL(NSString *relative, NSDictionary *facts) {
        NSDictionary *copy = WQMBackupEntryFacts([destination stringByAppendingPathComponent:relative]);
        if (!WQMBackupFactsMatch(facts, copy)) [differences addObject:relative];
        return YES;
    });
    if (!listed) return nil;
    listed = WQMBackupWalkTree(destination, [NSSet set], errorOut, ^BOOL(NSString *relative, NSDictionary *facts) {
        (void)facts;
        struct stat original;
        if (WQAppsSupportLstatWithGrant([source stringByAppendingPathComponent:relative], &original) == 0) return YES;
        // A copy listed under another spelling of its source's name (composed or
        // decomposed characters name the same entry to the file system) is not an
        // extra: removing it would leave the backup without that entry.
        if (errno == ENOENT) [differences addObject:relative];
        return YES;
    });
    if (!listed) return nil;
    return [[differences allObjects] sortedArrayUsingSelector:@selector(compare:)];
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
        NSArray<NSString *> *differences = WQMBackupDifferencesStreaming(source, destination, excludedTop, errorOut);
        if (!differences) return nil;
        if (!differences.count) return @[];
        if (round == kWQMBackupRecopyRounds) return differences;
        NSMutableSet<NSString *> *handled = [NSMutableSet new];
        for (NSString *relative in differences) {
            @autoreleasepool {
                // A folder read again brings its contents with it.
                BOOL covered = NO;
                for (NSString *ancestor = relative.stringByDeletingLastPathComponent; ancestor.length;
                     ancestor = ancestor.stringByDeletingLastPathComponent) {
                    if ([handled containsObject:ancestor]) { covered = YES; break; }
                }
                if (covered) continue;
                NSString *from = [source stringByAppendingPathComponent:relative];
                NSString *to = [destination stringByAppendingPathComponent:relative];
                struct stat original;
                if (WQAppsSupportLstatWithGrant(from, &original) != 0) {
                    // Only what the source really no longer has; an unreadable source is
                    // left alone rather than deleted from the copy.
                    if (errno == ENOENT) [fm removeItemAtPath:to error:nil];
                } else {
                    NSString *copyError = nil;
                    if (!wq_copy_entry(from, to, &copyError))
                        wq_log(@"backup recopy %@: %@", relative, copyError ?: @"failed");
                }
                [handled addObject:relative];
            }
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
                                      bundleIdentifier:app.bundleIdentifier];
        [WQMOperationStore updateRecord:operation];
        if (!WQAppsSupportBundleIDValid(app.bundleIdentifier)) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:2
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_NO_ACCESS",
                                                            @"当前 App 缺少有效访问或容器身份")}]);
            return;
        }

        if (!wq_grant_acquire(app.containerPath)) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:5
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_GRANT_FAILED",
                                                            @"无法取得 App 容器访问权限")}]);
            return;
        }
        borrowedPath = app.containerPath;

        struct stat containerStat = {0};
        if (!WQMBackupStat(app.containerPath, &containerStat) || !S_ISDIR(containerStat.st_mode) ||
            (app.identityKnown && (containerStat.st_dev != app.containerDevice ||
                                   containerStat.st_ino != app.containerInode))) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:3
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_CONTAINER_CHANGED",
                                                            @"App 容器在扫描后发生变化，请刷新后重试")}]);
            return;
        }
        if (!app.identityKnown) {
            app.containerDevice = containerStat.st_dev;
            app.containerInode = containerStat.st_ino;
            app.identityKnown = YES;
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
                int sourceFD = WQMBackupOpenDirectory(source);
                if (sourceFD < 0 && errno != ENOENT) {
                    failure = WQML(@"BACKUP_SELECTION_UNAVAILABLE", @"所选目录含链接、已变化或不可访问，请刷新后重试。");
                    break;
                }
                if (sourceFD >= 0) close(sourceFD);
                struct stat sourceStat = {0};
                if (!WQMBackupStat(source, &sourceStat)) {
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
        // Set only once our staging folder has actually been renamed into
        // place. Failure cleanup may delete finalPath only then; a folder
        // someone else created at that path is never ours to remove.
        BOOL publishedByUs = NO;
        [self reportPhase:WQMBackupPhaseCopy fraction:1];
        [self reportPhase:WQMBackupPhaseCheck fraction:1];
        if (!failure && self.destinationPath.length) {
            // A given place (a restore's safety backup): exactly there, never next to something.
            root = self.destinationPath.stringByDeletingLastPathComponent;
            finalPath = self.destinationPath;
            if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
                failure = fileError.localizedDescription ?: WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
                finalPath = nil;
            } else if (renameatx_np(AT_FDCWD, staging.fileSystemRepresentation,
                                     AT_FDCWD, finalPath.fileSystemRepresentation,
                                     RENAME_EXCL) != 0) {
                failure = [NSString stringWithFormat:WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
                finalPath = nil;   // something else was there: not ours to remove
            } else {
                publishedByUs = YES;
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
            if (renameatx_np(AT_FDCWD, staging.fileSystemRepresentation,
                              AT_FDCWD, finalPath.fileSystemRepresentation,
                              RENAME_EXCL) != 0) {
                // Includes losing the race for finalPath: whatever is there
                // now was not created by us and must be left alone.
                failure = [NSString stringWithFormat:
                           WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
            } else {
                publishedByUs = YES;
                (void)WQMSyncDirectory(root);
                NSString *validationError = nil;
                record = [WQMBackupRecord recordAtPath:finalPath error:&validationError];
                if (!record) failure = validationError ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
            }
        }

        if (failure) {
            if ([fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
            if (publishedByUs && finalPath && [fm fileExistsAtPath:finalPath]) {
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

