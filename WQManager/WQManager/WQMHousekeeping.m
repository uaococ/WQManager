#import "WQMHousekeeping.h"
#import "WQMSharedInbox.h"
#import "WQMBackupStorage.h"

@implementation WQMHousekeeping

+ (void)runAtLaunch
{
    NSString *stagingRoot = WQMBackupStorage.stagingPath;
    NSString *recoveryRoot = WQMBackupStorage.recoveryPath;
    NSString *temporaryRoot = NSTemporaryDirectory();
    NSDate *launched = NSDate.date;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self removeStagingIn:stagingRoot keepingFor:recoveryRoot changedBefore:launched];
        // Copies staged for viewing are only for while they are open: none
        // survives the app being closed.
        [self removeIn:temporaryRoot prefix:@"WQMInspect-" changedBefore:launched];
        [self runWithStagingRoot:stagingRoot
                    recoveryRoot:recoveryRoot
                   temporaryRoot:temporaryRoot
                          maxAge:3600.0];
    });
}

+ (void)runWithStagingRoot:(NSString *)stagingRoot
              recoveryRoot:(NSString *)recoveryRoot
             temporaryRoot:(NSString *)temporaryRoot
                    maxAge:(NSTimeInterval)maxAge
{
    if (maxAge < 0) maxAge = 0;
    // Interrupted backups leave their copy in the staging area.
    [self sweepDirectory:stagingRoot prefix:@"." suffix:nil maxAge:maxAge];
    // Interrupted journal writes and finished-but-unremoved journals.
    [self sweepDirectory:recoveryRoot prefix:@"." suffix:@".journal" maxAge:maxAge];
    [self sweepDirectory:recoveryRoot prefix:nil suffix:@".done" maxAge:maxAge];
    // Import/export work directories in the app's temporary directory.
    [self sweepDirectory:temporaryRoot prefix:@"WQMImport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMExport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMDataExport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMSharedImport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMInspect-" suffix:nil maxAge:maxAge];
    [WQMSharedInbox purgeStaleItemsOlderThan:maxAge freedBytes:NULL];
}

/// Safety-<RestoreID> folders a restore journal still names: the only copy a rollback,
/// or the move into the library after a finished restore, can use (§9.1, §9.3).
+ (NSSet<NSString *> *)journaledStagingNamesIn:(NSString *)recoveryRoot
{
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:recoveryRoot error:nil] ?: @[]) {
        if (![name.pathExtension isEqualToString:@"plist"] || [name hasPrefix:@"."]) continue;
        NSDictionary *journal = [NSDictionary dictionaryWithContentsOfFile:[recoveryRoot stringByAppendingPathComponent:name]];
        id restoreID = [journal isKindOfClass:NSDictionary.class] ? journal[@"RestoreID"] : nil;
        if ([restoreID isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:restoreID]) {
            [names addObject:[@"Safety-" stringByAppendingString:restoreID]];
        }
    }
    return names;
}

+ (void)removeStagingIn:(NSString *)stagingRoot keepingFor:(NSString *)recoveryRoot changedBefore:(NSDate *)cutoff
{
    if (!stagingRoot.length || !cutoff) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSSet<NSString *> *kept = recoveryRoot.length ? [self journaledStagingNamesIn:recoveryRoot] : [NSSet set];
    for (NSString *name in [fm contentsOfDirectoryAtPath:stagingRoot error:nil] ?: @[]) {
        if ([kept containsObject:name]) continue;
        NSString *path = [stagingRoot stringByAppendingPathComponent:name];
        NSDate *modified = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if ([modified isKindOfClass:NSDate.class] && [modified compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:path error:nil];
        }
    }
}

+ (void)removeIn:(NSString *)directory prefix:(NSString *)prefix changedBefore:(NSDate *)cutoff
{
    if (!directory.length || !cutoff) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:nil] ?: @[]) {
        if (![name hasPrefix:prefix]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDate *modified = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if ([modified isKindOfClass:NSDate.class] && [modified compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:path error:nil];
        }
    }
}

+ (void)sweepDirectory:(NSString *)directory
                prefix:(NSString *)prefix
                suffix:(NSString *)suffix
                maxAge:(NSTimeInterval)maxAge
{
    if (!directory.length || (!prefix.length && !suffix.length)) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:nil] ?: @[];
    for (NSString *name in names) {
        if (prefix.length && ![name hasPrefix:prefix]) continue;
        if (suffix.length && ![name hasSuffix:suffix]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary<NSFileAttributeKey, id> *attributes = [fm attributesOfItemAtPath:path error:nil];
        NSDate *modified = attributes[NSFileModificationDate];
        if (![modified isKindOfClass:NSDate.class]) continue;
        if (-modified.timeIntervalSinceNow < maxAge) continue;
        [fm removeItemAtPath:path error:nil];
    }
}

@end
