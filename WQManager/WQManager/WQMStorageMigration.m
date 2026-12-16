#import "WQMStorageMigration.h"
#import "WQMBackupStorage.h"
#import "WQMSharedInbox.h"
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kWQMMigrationFile = @"StorageMigration.plist";
static NSString *const kWQMTotalsKey = @"Totals";
static NSString *const kWQMMovedKey = @"Moved";          // "bundle/name" in the library
static NSString *const kWQMRenamedKey = @"Renamed";      // legacy "bundle/name" → library "bundle/name"
static NSString *const kWQMFinishedKey = @"Finished";
static NSString *const kWQMSummaryShownKey = @"SummaryShown";
/// Set once the first move finished. From then on the old journal folder and the old
/// recycle bin are never read again: Documents is open to the Files app and the App
/// Group to same-certificate apps, so anything there later is not ours to take in.
static NSString *const kWQMLegacyClosedKey = @"LegacyClosed";
/// Journals and bin sessions a run could not move ("RestoreRecovery/<name>",
/// "SpaceLensTrash/<name>"), and how many runs have left some behind. Those very names are
/// tried again by the next runs, a few times, so a full disk at the first move does not strand
/// an interrupted restore's journal or what is in the bin; nothing else found there later is
/// taken in.
static NSString *const kWQMLegacyLeftKey = @"LegacyLeft";
static NSString *const kWQMLegacyRunsKey = @"LegacyRuns";
static const NSUInteger kWQMLegacyRunLimit = 3;
static NSString *const kWQMVerificationFolder = @".verification";
static NSString *const kWQMRestoreFormat = @"WQMRestoreJournal";

static NSArray<NSString *> *gWQMLegacyTrashRootsForTesting;
static BOOL gWQMMigrationRunning;

@implementation WQMStorageMigrationProgress
@end

@implementation WQMStorageMigration

#pragma mark - State

+ (NSString *)statePath
{
    return [WQMBackupStorage.supportRoot stringByAppendingPathComponent:kWQMMigrationFile];
}

+ (NSMutableDictionary *)loadState
{
    NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:self.statePath];
    return [state isKindOfClass:NSDictionary.class] ? [state mutableCopy] : [NSMutableDictionary new];
}

+ (BOOL)saveState:(NSDictionary *)state
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListBinaryFormat_v1_0
                                                             options:0 error:NULL];
    return data && [data writeToFile:self.statePath options:NSDataWritingAtomic error:NULL];
}

+ (void)setLegacyTrashRootsForTesting:(NSArray<NSString *> *)roots
{
    gWQMLegacyTrashRootsForTesting = [roots copy];
}

+ (NSArray<NSString *> *)legacyTrashRoots
{
    if (gWQMLegacyTrashRootsForTesting) return gWQMLegacyTrashRootsForTesting;
    NSMutableArray<NSString *> *roots = [NSMutableArray new];
    NSURL *group = [NSFileManager.defaultManager
                    containerURLForSecurityApplicationGroupIdentifier:WQMSharedAppGroupIdentifier()];
    if (group.path.length) [roots addObject:[group.path stringByAppendingPathComponent:@"SpaceLensTrash"]];
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    if (library.length) [roots addObject:[library stringByAppendingPathComponent:@"SpaceLensTrash"]];
    return roots;
}

#pragma mark - What is left

/// A folder itself, never a link to one: a link in Documents could point at Keys.
static BOOL WQMIsRealDirectory(NSString *path)
{
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode);
}

static BOOL WQMIsLink(NSString *path)
{
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0 && S_ISLNK(info.st_mode);
}

+ (BOOL)legacyClosed:(NSDictionary *)state
{
    // A state written by an earlier 0.7.1 build that finished counts as closed too.
    return [state[kWQMLegacyClosedKey] boolValue] || state[kWQMFinishedKey] != nil;
}

/// Names a run left behind under `prefix`, as plain names in that folder.
+ (NSArray<NSString *> *)legacyLeft:(NSDictionary *)state under:(NSString *)prefix
{
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSArray *left = state[kWQMLegacyLeftKey];
    for (NSString *item in [left isKindOfClass:NSArray.class] ? left : @[]) {
        if (![item isKindOfClass:NSString.class] || ![item hasPrefix:prefix]) continue;
        NSString *name = [item substringFromIndex:prefix.length];
        if (name.length && ![name containsString:@"/"] && ![name isEqualToString:@".."] && ![name isEqualToString:@"."]) [names addObject:name];
    }
    return names;
}

static BOOL WQMIsThere(NSString *path)
{
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0;
}

+ (NSArray<NSString *> *)visibleNamesIn:(NSString *)directory
{
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL] ?: @[]) {
        if (![name hasPrefix:@"."]) [names addObject:name];
    }
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

/// Backups still in Documents/AppBackups, as "bundle/name".
+ (NSArray<NSString *> *)legacyBackups
{
    NSString *root = WQMBackupStorage.legacyLibraryPath;
    NSMutableArray<NSString *> *backups = [NSMutableArray new];
    if (!WQMIsRealDirectory(root)) return backups;
    for (NSString *bundle in [self visibleNamesIn:root]) {
        NSString *bundlePath = [root stringByAppendingPathComponent:bundle];
        if (!WQMIsRealDirectory(bundlePath)) continue;
        for (NSString *name in [self visibleNamesIn:bundlePath]) {
            if (WQMIsLink([bundlePath stringByAppendingPathComponent:name])) continue;
            [backups addObject:[bundle stringByAppendingPathComponent:name]];
        }
    }
    return backups;
}

+ (NSArray<NSString *> *)legacyJournals
{
    NSMutableArray<NSString *> *journals = [NSMutableArray new];
    NSString *root = WQMBackupStorage.legacyRecoveryPath;
    NSDictionary *state = self.loadState;
    if (!WQMIsRealDirectory(root)) return journals;
    // Once closed, only what an earlier run could not move.
    NSArray<NSString *> *names = [self legacyClosed:state] ? [self legacyLeft:state under:@"RestoreRecovery/"] : [self visibleNamesIn:root];
    for (NSString *name in names) {
        NSString *path = [root stringByAppendingPathComponent:name];
        if (![name hasPrefix:@"."] && [name.pathExtension isEqualToString:@"plist"] && WQMIsThere(path) && !WQMIsLink(path)) {
            [journals addObject:name];
        }
    }
    return journals;
}

+ (NSArray<NSString *> *)legacyTrashSessions
{
    NSMutableArray<NSString *> *sessions = [NSMutableArray new];
    NSDictionary *state = self.loadState;
    // Once closed, only what an earlier run could not move.
    BOOL closed = [self legacyClosed:state];
    NSArray<NSString *> *left = closed ? [self legacyLeft:state under:@"SpaceLensTrash/"] : nil;
    if (closed && !left.count) return sessions;
    for (NSString *root in self.legacyTrashRoots) {
        if ([root.stringByStandardizingPath isEqualToString:WQMBackupStorage.trashPath.stringByStandardizingPath] ||
            !WQMIsRealDirectory(root)) continue;
        for (NSString *name in closed ? left : [self visibleNamesIn:root]) {
            NSString *session = [root stringByAppendingPathComponent:name];
            if (WQMIsThere(session) && !WQMIsLink(session)) [sessions addObject:session];
        }
    }
    return sessions;
}

+ (BOOL)isNeeded
{
    NSDictionary *state = self.loadState;
    if (state[kWQMTotalsKey] && !state[kWQMFinishedKey]) return YES;
    return self.legacyBackups.count || self.legacyJournals.count || self.legacyTrashSessions.count;
}

+ (BOOL)isRunning
{
    @synchronized (self) { return gWQMMigrationRunning; }
}

#pragma mark - Moving

/// `name` in `directory`, or `name-2`, `name-3`… when taken.
+ (NSString *)freeNameFor:(NSString *)name inDirectory:(NSString *)directory
{
    NSString *candidate = name;
    for (NSUInteger suffix = 2; suffix < 1000; suffix++) {
        if (![NSFileManager.defaultManager fileExistsAtPath:[directory stringByAppendingPathComponent:candidate]]) {
            return candidate;
        }
        candidate = [NSString stringWithFormat:@"%@-%lu", name, (unsigned long)suffix];
    }
    return [NSString stringWithFormat:@"%@-%@", name, NSUUID.UUID.UUIDString];
}

/// A rename that never replaces anything; a copy only across volumes.
+ (BOOL)moveItem:(NSString *)source to:(NSString *)target
{
    if (renamex_np(source.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
    if (errno != EXDEV) return NO;
    return [NSFileManager.defaultManager moveItemAtPath:source toPath:target error:NULL];
}

+ (void)removeIfEmpty:(NSString *)directory
{
    (void)rmdir(directory.fileSystemRepresentation);
}

+ (void)moveBackupsWithState:(NSMutableDictionary *)state
                    progress:(WQMStorageMigrationProgress *)progress
                      report:(void (^)(void))report
                    failures:(NSMutableArray<NSString *> *)failures
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *legacy = WQMBackupStorage.legacyLibraryPath;
    NSString *library = WQMBackupStorage.libraryPath;
    NSString *staging = WQMBackupStorage.stagingPath;
    NSString *legacyVerification = [legacy stringByAppendingPathComponent:kWQMVerificationFolder];
    NSMutableArray<NSString *> *moved = [state[kWQMMovedKey] mutableCopy] ?: [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *renamed = [state[kWQMRenamedKey] mutableCopy] ?: [NSMutableDictionary new];

    if (!WQMIsRealDirectory(legacy)) return;
    for (NSString *bundle in [self visibleNamesIn:legacy]) {
        NSString *bundlePath = [legacy stringByAppendingPathComponent:bundle];
        if (!WQMIsRealDirectory(bundlePath)) continue;
        NSString *targetBundle = [library stringByAppendingPathComponent:bundle];
        [manager createDirectoryAtPath:targetBundle withIntermediateDirectories:YES attributes:nil error:NULL];
        for (NSString *name in [manager contentsOfDirectoryAtPath:bundlePath error:NULL] ?: @[]) {
            NSString *source = [bundlePath stringByAppendingPathComponent:name];
            if (WQMIsLink(source)) continue;
            if ([name hasPrefix:@"."]) {
                // An interrupted backup's staging folder: housekeeping clears it
                // from the staging area later.
                (void)[self moveItem:source to:[staging stringByAppendingPathComponent:
                                                [self freeNameFor:name inDirectory:staging]]];
                continue;
            }
            NSString *targetName = [self freeNameFor:name inDirectory:targetBundle];
            NSString *relative = [bundle stringByAppendingPathComponent:targetName];
            // Written down before the move, so a backup moved just before a crash
            // is still known as one from 0.7.0.
            if (![moved containsObject:relative]) [moved addObject:relative];
            if (![targetName isEqualToString:name]) renamed[[bundle stringByAppendingPathComponent:name]] = relative;
            state[kWQMMovedKey] = moved;
            state[kWQMRenamedKey] = renamed;
            [self saveState:state];
            if (![self moveItem:source to:[targetBundle stringByAppendingPathComponent:targetName]]) {
                [failures addObject:[@"AppBackups/" stringByAppendingString:[bundle stringByAppendingPathComponent:name]]];
                [moved removeObject:relative];
                [renamed removeObjectForKey:[bundle stringByAppendingPathComponent:name]];
                state[kWQMMovedKey] = moved;
                state[kWQMRenamedKey] = renamed;
                [self saveState:state];
                continue;
            }
            // When this device last verified it, kept beside the library.
            NSString *recordFolder0 = [legacyVerification stringByAppendingPathComponent:bundle];
            NSString *record = [recordFolder0 stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"plist"]];
            struct stat recordInfo;
            if (WQMIsRealDirectory(legacyVerification) && WQMIsRealDirectory(recordFolder0) &&
                lstat(record.fileSystemRepresentation, &recordInfo) == 0 && S_ISREG(recordInfo.st_mode)) {
                NSString *recordFolder = [[library stringByAppendingPathComponent:kWQMVerificationFolder]
                                          stringByAppendingPathComponent:bundle];
                [manager createDirectoryAtPath:recordFolder withIntermediateDirectories:YES attributes:nil error:NULL];
                (void)[self moveItem:record to:[recordFolder stringByAppendingPathComponent:
                                                [targetName stringByAppendingPathExtension:@"plist"]]];
            }
            progress.backupsDone = MIN(progress.backupsDone + 1, progress.backupsTotal);
            report();
        }
        [self removeIfEmpty:bundlePath];
        [self removeIfEmpty:targetBundle];
    }
    // Verification records of backups that no longer exist, and the folder itself.
    [manager removeItemAtPath:legacyVerification error:NULL];
    for (NSString *name in [manager contentsOfDirectoryAtPath:legacy error:NULL] ?: @[]) {
        if (![name hasPrefix:@"."] || [name isEqualToString:@".DS_Store"] ||
            WQMIsLink([legacy stringByAppendingPathComponent:name])) continue;
        (void)[self moveItem:[legacy stringByAppendingPathComponent:name]
                          to:[staging stringByAppendingPathComponent:[self freeNameFor:name inDirectory:staging]]];
    }
    [manager removeItemAtPath:[legacy stringByAppendingPathComponent:@".DS_Store"] error:NULL];
    [self removeIfEmpty:legacy];
}

/// A backup path from a 0.7.0 journal, saved the way 0.7.1 saves it.
+ (id)storedBackupPath:(id)value renamed:(NSDictionary<NSString *, NSString *> *)renamed
{
    if (![value isKindOfClass:NSString.class] || ![value length]) return value;
    NSString *stored = [WQMBackupStorage storedPathForPath:[WQMBackupStorage resolvedPathForStoredPath:value]];
    if (![stored hasPrefix:@"backups:"]) return value;
    NSString *relative = [stored substringFromIndex:@"backups:".length];
    NSString *now = renamed[relative];
    return now ? [@"backups:" stringByAppendingString:now] : stored;
}

+ (void)moveJournalsWithState:(NSDictionary *)state
                     progress:(WQMStorageMigrationProgress *)progress
                       report:(void (^)(void))report
                     failures:(NSMutableArray<NSString *> *)failures
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *legacy = WQMBackupStorage.legacyRecoveryPath;
    NSString *recovery = WQMBackupStorage.recoveryPath;
    NSDictionary *renamed = state[kWQMRenamedKey] ?: @{};
    if (!WQMIsRealDirectory(legacy)) return;
    // Once closed, only what an earlier run could not move.
    NSArray<NSString *> *names = [self legacyClosed:state] ? [self legacyLeft:state under:@"RestoreRecovery/"]
                                                           : [manager contentsOfDirectoryAtPath:legacy error:NULL] ?: @[];
    if (!names.count) return;
    for (NSString *name in names) {
        NSString *source = [legacy stringByAppendingPathComponent:name];
        if (!WQMIsThere(source) || WQMIsLink(source)) continue;
        NSString *target = [recovery stringByAppendingPathComponent:[self freeNameFor:name inDirectory:recovery]];
        BOOL journal = ![name hasPrefix:@"."] && [name.pathExtension isEqualToString:@"plist"];
        NSDictionary *contents = journal ? [NSDictionary dictionaryWithContentsOfFile:source] : nil;
        BOOL moved = NO;
        if ([contents isKindOfClass:NSDictionary.class] && [contents[@"Format"] isEqual:kWQMRestoreFormat]) {
            NSMutableDictionary *converted = [contents mutableCopy];
            for (NSString *key in @[@"SourceBackup", @"SafetyBackup"]) {
                id value = [self storedBackupPath:converted[key] renamed:renamed];
                if (value) converted[key] = value;
            }
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:converted
                                                                      format:NSPropertyListBinaryFormat_v1_0
                                                                     options:0 error:NULL];
            int fd = data ? open(target.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644) : -1;
            BOOL written = fd >= 0 && write(fd, data.bytes, data.length) == (ssize_t)data.length && fsync(fd) == 0;
            if (fd >= 0) close(fd);
            if (written) {
                moved = unlink(source.fileSystemRepresentation) == 0;
            } else if (fd >= 0) {
                unlink(target.fileSystemRepresentation);
            }
        } else {
            // Unreadable journals move as they are: the restore page reports them.
            moved = [self moveItem:source to:target];
        }
        if (!moved) [failures addObject:[@"RestoreRecovery/" stringByAppendingString:name]];
        if (journal) {
            progress.journalsDone = MIN(progress.journalsDone + 1, progress.journalsTotal);
            report();
        }
    }
    int directory = open(recovery.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (directory >= 0) { (void)fsync(directory); close(directory); }
    [self removeIfEmpty:legacy];
}

+ (void)moveTrashWithProgress:(WQMStorageMigrationProgress *)progress
                       report:(void (^)(void))report
                     failures:(NSMutableArray<NSString *> *)failures
{
    NSString *trash = WQMBackupStorage.trashPath;
    for (NSString *session in self.legacyTrashSessions) {
        NSString *target = [trash stringByAppendingPathComponent:
                            [self freeNameFor:session.lastPathComponent inDirectory:trash]];
        if (![self moveItem:session to:target]) {
            [failures addObject:[@"SpaceLensTrash/" stringByAppendingString:session.lastPathComponent]];
        }
        progress.trashDone = MIN(progress.trashDone + 1, progress.trashTotal);
        report();
    }
    for (NSString *root in self.legacyTrashRoots) {
        [NSFileManager.defaultManager removeItemAtPath:[root stringByAppendingPathComponent:@".DS_Store"] error:NULL];
        [self removeIfEmpty:root];
    }
}

#pragma mark - Running

+ (WQMStorageMigrationProgress *)runSynchronouslyWithProgress:(void (^)(WQMStorageMigrationProgress *))progressBlock
{
    @synchronized (self) {
        if (gWQMMigrationRunning) return [WQMStorageMigrationProgress new];
        gWQMMigrationRunning = YES;
    }
    [WQMBackupStorage prepareDirectories];
    NSMutableDictionary *state = self.loadState;
    WQMStorageMigrationProgress *progress = [WQMStorageMigrationProgress new];
    NSUInteger backupsLeft = self.legacyBackups.count, journalsLeft = self.legacyJournals.count;
    NSUInteger trashLeft = self.legacyTrashSessions.count;
    NSDictionary *totals = state[kWQMTotalsKey];
    if ([totals isKindOfClass:NSDictionary.class] && !state[kWQMFinishedKey]) {
        progress.resumed = YES;
    } else {
        totals = @{@"Backups": @(backupsLeft), @"Journals": @(journalsLeft), @"Trash": @(trashLeft)};
        if ([self legacyClosed:state]) state[kWQMLegacyClosedKey] = @YES;
        [state removeObjectForKey:kWQMFinishedKey];
        [state removeObjectForKey:kWQMSummaryShownKey];
        state[kWQMTotalsKey] = totals;
        [self saveState:state];
    }
    // Totals of the first run; what is done is what is no longer there.
    progress.backupsTotal = MAX([totals[@"Backups"] unsignedIntegerValue], backupsLeft);
    progress.journalsTotal = MAX([totals[@"Journals"] unsignedIntegerValue], journalsLeft);
    progress.trashTotal = MAX([totals[@"Trash"] unsignedIntegerValue], trashLeft);
    progress.backupsDone = progress.backupsTotal - backupsLeft;
    progress.journalsDone = progress.journalsTotal - journalsLeft;
    progress.trashDone = progress.trashTotal - trashLeft;
    void (^report)(void) = ^{ if (progressBlock) progressBlock(progress); };
    report();

    NSMutableArray<NSString *> *failures = [NSMutableArray new];
    [self moveBackupsWithState:state progress:progress report:report failures:failures];
    [self moveJournalsWithState:state progress:progress report:report failures:failures];
    [self moveTrashWithProgress:progress report:report failures:failures];
    progress.failures = failures;
    // Journals and bin sessions that could not be moved are tried again by name, a few runs;
    // then, as before, the old places are not read again.
    NSMutableArray<NSString *> *left = [NSMutableArray new];
    for (NSString *failure in failures) {
        if ([failure hasPrefix:@"RestoreRecovery/"] || [failure hasPrefix:@"SpaceLensTrash/"]) [left addObject:failure];
    }
    NSUInteger runs = [state[kWQMLegacyRunsKey] unsignedIntegerValue] + 1;
    if (left.count && runs < kWQMLegacyRunLimit) {
        state[kWQMLegacyLeftKey] = left;
        state[kWQMLegacyRunsKey] = @(runs);
    } else {
        [state removeObjectForKey:kWQMLegacyLeftKey];
        [state removeObjectForKey:kWQMLegacyRunsKey];
    }
    state[kWQMFinishedKey] = NSDate.date;
    state[kWQMLegacyClosedKey] = @YES;
    [self saveState:state];
    @synchronized (self) { gWQMMigrationRunning = NO; }
    return progress;
}

+ (void)runWithProgress:(void (^)(WQMStorageMigrationProgress *))progress
             completion:(void (^)(WQMStorageMigrationProgress *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQMStorageMigrationProgress *result = [self runSynchronouslyWithProgress:^(WQMStorageMigrationProgress *now) {
            if (!progress) return;
            WQMStorageMigrationProgress *copy = [WQMStorageMigrationProgress new];
            copy.backupsDone = now.backupsDone; copy.backupsTotal = now.backupsTotal;
            copy.journalsDone = now.journalsDone; copy.journalsTotal = now.journalsTotal;
            copy.trashDone = now.trashDone; copy.trashTotal = now.trashTotal;
            copy.resumed = now.resumed;
            dispatch_async(dispatch_get_main_queue(), ^{ progress(copy); });
        }];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
    });
}

+ (BOOL)shouldShowSummary
{
    NSDictionary *state = self.loadState;
    if (!state[kWQMFinishedKey] || [state[kWQMSummaryShownKey] boolValue]) return NO;
    NSDictionary *totals = state[kWQMTotalsKey];
    return [totals[@"Backups"] unsignedIntegerValue] + [totals[@"Journals"] unsignedIntegerValue] +
           [totals[@"Trash"] unsignedIntegerValue] > 0;
}

+ (void)markSummaryShown
{
    NSMutableDictionary *state = self.loadState;
    state[kWQMSummaryShownKey] = @YES;
    [self saveState:state];
}

+ (NSArray<NSString *> *)movedLegacyBackups
{
    NSArray *moved = self.loadState[kWQMMovedKey];
    return [moved isKindOfClass:NSArray.class] ? moved : @[];
}

@end
