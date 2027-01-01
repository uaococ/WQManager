#import "WQMFileCopy.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

BOOL WQMIsSpecialFileAtPath(NSString *path)
{
    struct stat info;
    if (WQAppsSupportLstatWithGrant(path, &info) != 0) return NO;
    return S_ISSOCK(info.st_mode) || S_ISFIFO(info.st_mode) || S_ISCHR(info.st_mode) || S_ISBLK(info.st_mode);
}

@interface WQMSpecialFileSkipper : NSObject <NSFileManagerDelegate>
@end

@implementation WQMSpecialFileSkipper

- (BOOL)fileManager:(NSFileManager *)fileManager shouldCopyItemAtPath:(NSString *)source toPath:(NSString *)destination
{
    return !WQMIsSpecialFileAtPath(source);
}

@end

NSFileManager *WQMCopyingFileManager(void)
{
    // The delegate is held weakly by the manager: one shared, stateless instance.
    static WQMSpecialFileSkipper *skipper;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ skipper = [WQMSpecialFileSkipper new]; });
    NSFileManager *manager = [NSFileManager new];
    manager.delegate = skipper;
    return manager;
}

#pragma mark - Verified copy

static NSArray<NSString *> *WQMCopyAcquireGrants(NSArray<NSString *> *paths)
{
    NSMutableArray<NSString *> *borrowed = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *path in paths) {
        if (!path.length || [seen containsObject:path]) continue;
        [seen addObject:path];
        if (wq_grant_acquire(path)) [borrowed addObject:path];
    }
    return borrowed;
}

static void WQMCopyReleaseGrants(NSArray<NSString *> *paths)
{
    for (NSString *path in [paths reverseObjectEnumerator]) wq_grant_release(path);
}

static BOOL WQMCopyHasAllGrants(NSArray<NSString *> *requested, NSArray<NSString *> *borrowed)
{
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    for (NSString *path in requested) if (path.length) [unique addObject:path];
    return unique.count == borrowed.count;
}

static BOOL WQMCopyDeleteMutation(NSString *path, BOOL directory, int *errorOut)
{
    int result = directory ? rmdir(WQMExactPath(path)) : unlink(WQMExactPath(path));
    int failure = result == 0 ? 0 : errno;
    if (result == 0 || failure == ENOENT) return YES;
    if (failure == EPERM) {
        NSArray<NSString *> *required = @[
            path.stringByDeletingLastPathComponent ?: @"", path ?: @""];
        NSArray<NSString *> *retryBorrowed = WQMCopyAcquireGrants(required);
        @try {
            if (WQMCopyHasAllGrants(required, retryBorrowed)) {
                result = directory ? rmdir(WQMExactPath(path)) : unlink(WQMExactPath(path));
                if (result == 0 || errno == ENOENT) return YES;
                failure = errno;
            } else {
                failure = EPERM;
            }
        } @finally {
            WQMCopyReleaseGrants(retryBorrowed);
        }
    }
    if (errorOut) *errorOut = failure;
    return NO;
}

/// One line per entry in the tree at `rootPath`, keyed by relative path
/// ("" for the root itself): "d" for a folder, "f:<size>" for a regular
/// file, "l:<target>" for a symlink. Nil when the tree cannot be read whole
/// or holds a special file, which no copy can reproduce; *errorOut carries
/// the errno (ENOTSUP for a special file). Links are recorded, not followed.
static NSDictionary<NSString *, NSString *> *WQMTreeSnapshot(NSString *rootPath,
                                                             int *errorOut)
{
    NSMutableDictionary<NSString *, NSString *> *entries = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *pending = [NSMutableArray arrayWithObject:@""];
    while (pending.count) {
        NSString *relative = pending.lastObject;
        [pending removeLastObject];
        NSString *path = relative.length
            ? [rootPath stringByAppendingPathComponent:relative] : rootPath;
        struct stat st;
        if (lstat(WQMExactPath(path), &st) != 0) {
            if (errorOut) *errorOut = errno;
            return nil;
        }
        if (S_ISDIR(st.st_mode)) {
            entries[relative] = @"d";
            DIR *dir = opendir(WQMExactPath(path));
            if (!dir) {
                if (errorOut) *errorOut = errno;
                return nil;
            }
            struct dirent *entry;
            BOOL listed = YES;
            errno = 0;
            while ((entry = readdir(dir)) != NULL) {
                if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
                NSString *name = [NSString stringWithUTF8String:entry->d_name];
                if (!name.length) { listed = NO; break; }
                [pending addObject:relative.length
                    ? [relative stringByAppendingPathComponent:name] : name];
            }
            int listError = errno;
            closedir(dir);
            if (!listed) {
                if (errorOut) *errorOut = EINVAL;
                return nil;
            }
            if (listError) {
                if (errorOut) *errorOut = listError;
                return nil;
            }
        } else if (S_ISREG(st.st_mode)) {
            entries[relative] = [NSString stringWithFormat:@"f:%lld", (long long)st.st_size];
        } else if (S_ISLNK(st.st_mode)) {
            char target[PATH_MAX];
            ssize_t length = readlink(WQMExactPath(path), target, sizeof(target) - 1);
            if (length < 0) {
                if (errorOut) *errorOut = errno;
                return nil;
            }
            target[length] = '\0';
            entries[relative] = [NSString stringWithFormat:@"l:%s", target];
        } else {
            if (errorOut) *errorOut = ENOTSUP;
            return nil;
        }
    }
    return entries;
}

BOOL WQMRemoveItemAtPath(NSString *path)
{
    return WQMDeleteItemAtPath(path, NULL);
}

BOOL WQMDeleteItemAtPath(NSString *path, int *errorOut)
{
    if (!path.length) {
        errno = EINVAL;
        if (errorOut) *errorOut = EINVAL;
        return NO;
    }
    NSArray<NSString *> *required = @[path.stringByDeletingLastPathComponent ?: @"", path];
    NSArray<NSString *> *borrowed = WQMCopyAcquireGrants(required);
    @try {
        if (!WQMCopyHasAllGrants(required, borrowed)) {
            errno = EPERM;
            if (errorOut) *errorOut = EPERM;
            return NO;
        }
        struct stat st;
        int statResult = lstat(WQMExactPath(path), &st);
        int metadataError = statResult == 0 ? 0 : errno;
        if (statResult != 0) {
            errno = metadataError;
            if (errno == ENOENT) return YES;
            if (errorOut) *errorOut = errno;
            return NO;
        }
        if (!S_ISDIR(st.st_mode)) {
            return WQMCopyDeleteMutation(path, NO, errorOut);
        }
        DIR *dir = opendir(WQMExactPath(path));
        if (!dir) {
            int failure = errno;
            if (failure == ENOENT) return YES;
            if (errorOut) *errorOut = failure;
            return NO;
        }
        int failure = 0;
        struct dirent *entry;
        errno = 0;
        while ((entry = readdir(dir)) != NULL) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            NSString *name = [NSString stringWithUTF8String:entry->d_name];
            if (!name.length) { failure = EINVAL; break; }
            if (!WQMDeleteItemAtPath([path stringByAppendingPathComponent:name], &failure)) break;
            errno = 0;
        }
        if (!failure && errno) failure = errno;
        closedir(dir);
        if (!failure) WQMCopyDeleteMutation(path, YES, &failure);
        if (failure && errorOut) *errorOut = failure;
        return !failure;
    } @finally {
        WQMCopyReleaseGrants(borrowed);
    }
}

BOOL WQMCopyItemVerified(NSString *sourcePath, NSString *stagePath, int *errorOut)
{
    NSArray<NSString *> *required = @[
        sourcePath.stringByDeletingLastPathComponent ?: @"", sourcePath ?: @"",
        stagePath.stringByDeletingLastPathComponent ?: @""];
    NSArray<NSString *> *borrowed = WQMCopyAcquireGrants(required);
    @try {
        if (!WQMCopyHasAllGrants(required, borrowed)) {
            errno = EPERM;
            if (errorOut) *errorOut = EPERM;
            return NO;
        }
        int failure = 0;
        NSDictionary<NSString *, NSString *> *source = WQMTreeSnapshot(sourcePath, &failure);
        if (!source) {
            if (errorOut) *errorOut = failure ?: EIO;
            return NO;
        }
        NSError *copyError = nil;
        if (![WQMCopyingFileManager() copyItemAtPath:sourcePath toPath:stagePath error:&copyError]) {
            WQMRemoveItemAtPath(stagePath);
            if (errorOut) {
                *errorOut = [copyError.domain isEqualToString:NSPOSIXErrorDomain]
                    ? (int)copyError.code : EIO;
            }
            return NO;
        }
        NSDictionary<NSString *, NSString *> *copied = WQMTreeSnapshot(stagePath, &failure);
        if (!copied || ![copied isEqualToDictionary:source]) {
            WQMRemoveItemAtPath(stagePath);
            if (errorOut) *errorOut = copied ? EIO : (failure ?: EIO);
            return NO;
        }
        return YES;
    } @finally {
        WQMCopyReleaseGrants(borrowed);
    }
}
