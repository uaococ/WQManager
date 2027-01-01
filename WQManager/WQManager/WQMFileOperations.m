//
//  WQMFileOperations.m
//  WQManager
//
//  See WQMFileOperations.h. Staged-copy approach after WQ Files
//  (kolbicz/WQFiles, GPL-3.0).
//

#import "WQMFileOperations.h"
#import "WQAccess.h"
#import "WQMFileCopy.h"

#import <errno.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>

@implementation WQMFilePasteboard {
    NSArray<NSString *> *_paths;
    BOOL _isMove;
    /// Folders whose sandbox grant this staging borrowed, one entry per
    /// folder. Released when the staging is cleared or replaced.
    NSArray<NSString *> *_borrowedFolders;
}

+ (instancetype)shared
{
    static WQMFilePasteboard *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [WQMFilePasteboard new]; });
    return shared;
}

- (NSArray<NSString *> *)paths { return _paths ?: @[]; }
- (BOOL)isMove { return _isMove; }
- (BOOL)hasItems { return _paths.count > 0; }

/// Borrows a grant on each staged item's folder while the user is still
/// looking at it and access is in hand. Without this the grant table can
/// evict the source container's grant on the way to the destination, and
/// Paste then cannot even see the source to ask for access again. A folder
/// whose grant cannot be borrowed now does not block staging: Paste retries
/// acquisition there and reports the real failure.
- (NSArray<NSString *> *)borrowSourceFoldersForPaths:(NSArray<NSString *> *)paths
{
    NSMutableArray<NSString *> *borrowed = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *folder = path.stringByDeletingLastPathComponent;
        if (!folder.length || [borrowed containsObject:folder]) continue;
        if (wq_grant_acquire(folder)) [borrowed addObject:folder];
    }
    return borrowed;
}

- (void)releaseBorrowedFolders:(NSArray<NSString *> *)folders
{
    for (NSString *folder in folders) wq_grant_release(folder);
}

- (void)stagePaths:(NSArray<NSString *> *)paths move:(BOOL)move
{
    // Borrow the new staging's folders before releasing the old one's, so
    // re-staging from the same folder never drops the grant in between.
    NSArray<NSString *> *borrowed = [self borrowSourceFoldersForPaths:paths];
    [self releaseBorrowedFolders:_borrowedFolders];
    _borrowedFolders = borrowed;
    _paths = [paths copy];
    _isMove = move;
}

- (void)clear
{
    [self releaseBorrowedFolders:_borrowedFolders];
    _borrowedFolders = @[];
    _paths = @[];
    _isMove = NO;
}

@end

static BOOL WQMPathExists(NSString *path)
{
    struct stat st;
    return wq_stat(path, &st);
}

static NSArray<NSString *> *WQMAcquireGrants(NSArray<NSString *> *paths)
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

static void WQMReleaseGrants(NSArray<NSString *> *paths)
{
    for (NSString *path in [paths reverseObjectEnumerator]) wq_grant_release(path);
}

static BOOL WQMHasAllGrants(NSArray<NSString *> *requested, NSArray<NSString *> *borrowed)
{
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    for (NSString *path in requested) if (path.length) [unique addObject:path];
    return unique.count == borrowed.count;
}

static int WQMUnderlyingPOSIXError(NSError *error)
{
    if (!error) return 0;
    if ([error.domain isEqualToString:NSPOSIXErrorDomain]) return (int)error.code;
    NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
    return [underlying isKindOfClass:NSError.class] ? WQMUnderlyingPOSIXError(underlying) : 0;
}

static int WQMRenameWithGrantRetry(NSString *source, NSString *destination,
                                   BOOL useRenamex, unsigned int flags,
                                   BOOL destinationExists)
{
    int result = useRenamex
        ? renamex_np(source.fileSystemRepresentation, destination.fileSystemRepresentation, flags)
        : rename(source.fileSystemRepresentation, destination.fileSystemRepresentation);
    int failure = result == 0 ? 0 : errno;
    if (result != 0 && failure == EPERM) {
        NSArray<NSString *> *retryBorrowed = WQMAcquireGrants(@[
            source.stringByDeletingLastPathComponent ?: @"", source ?: @"",
            destination.stringByDeletingLastPathComponent ?: @"",
            destinationExists ? destination : @""]);
        @try {
            NSArray<NSString *> *required = @[
                source.stringByDeletingLastPathComponent ?: @"", source ?: @"",
                destination.stringByDeletingLastPathComponent ?: @"",
                destinationExists ? destination : @""];
            if (WQMHasAllGrants(required, retryBorrowed)) {
                result = useRenamex
                    ? renamex_np(source.fileSystemRepresentation, destination.fileSystemRepresentation, flags)
                    : rename(source.fileSystemRepresentation, destination.fileSystemRepresentation);
                if (result != 0) failure = errno;
            }
        } @finally {
            WQMReleaseGrants(retryBorrowed);
        }
    }
    if (result != 0) errno = failure;
    return result;
}

/// "name.ext" -> "name 2.ext", "name 3.ext", … until free. A leading dot does
/// not count as an extension (".hidden" -> ".hidden 2").
static NSString *WQMFreeName(NSString *name, NSString *directory)
{
    NSString *extension = name.pathExtension;
    NSString *base = extension.length && ![name hasPrefix:@"."]
        ? [name stringByDeletingPathExtension] : name;
    for (NSUInteger i = 2;; i++) {
        NSString *candidate = extension.length && ![name hasPrefix:@"."]
            ? [NSString stringWithFormat:@"%@ %lu.%@", base, (unsigned long)i, extension]
            : [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)i];
        if (!WQMPathExists([directory stringByAppendingPathComponent:candidate])) return candidate;
    }
}

static NSString *WQMErrorText(NSError *error)
{
    return error.localizedDescription ?: [NSString stringWithUTF8String:strerror(errno)];
}

@implementation WQMFileOperations

+ (NSString *)validName:(NSString *)name
{
    NSString *trimmed = [name stringByTrimmingCharactersInSet:
                         NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return nil;
    if ([trimmed containsString:@"/"] || [trimmed isEqualToString:@"."] ||
        [trimmed isEqualToString:@".."]) return nil;
    return trimmed;
}

+ (BOOL)hasConflictForPaths:(NSArray<NSString *> *)paths inDirectory:(NSString *)directory
{
    for (NSString *path in paths) {
        NSString *destination = [directory stringByAppendingPathComponent:path.lastPathComponent];
        if ([destination isEqualToString:path]) continue;   // pasting onto itself
        if (WQMPathExists(destination)) return YES;
    }
    return NO;
}

/// Copies source to a staging name inside directory, then swaps it onto
/// destination. The previous destination survives a failed copy.
+ (BOOL)stagedCopy:(NSString *)source
       toDirectory:(NSString *)directory
       destination:(NSString *)destination
           replace:(BOOL)replace
             error:(NSString **)errorText
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *stage = [directory stringByAppendingPathComponent:
                       [@".wqm-paste-stage-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *error = nil;
    BOOL copied = [manager copyItemAtPath:source toPath:stage error:&error];
    if (!copied && WQMUnderlyingPOSIXError(error) == EPERM) {
        if (WQMDeleteItemAtPath(stage, NULL)) {
            NSArray<NSString *> *retryPaths = @[
                source.stringByDeletingLastPathComponent ?: @"", source ?: @"",
                directory ?: @""];
            NSArray<NSString *> *retryBorrowed = WQMAcquireGrants(retryPaths);
            @try {
                if (WQMHasAllGrants(retryPaths, retryBorrowed)) {
                    NSError *retryError = nil;
                    copied = [manager copyItemAtPath:source toPath:stage error:&retryError];
                    error = copied ? nil : retryError;
                }
            } @finally {
                WQMReleaseGrants(retryBorrowed);
            }
        }
    }
    if (!copied) {
        int cleanupFailure = 0;
        BOOL cleaned = WQMDeleteItemAtPath(stage, &cleanupFailure);
        if (errorText) *errorText = cleaned ? WQMErrorText(error)
            : [NSString stringWithFormat:@"%@; staging cleanup failed: %@",
               WQMErrorText(error), [NSString stringWithUTF8String:strerror(cleanupFailure)]];
        return NO;
    }
    // Swap keeps the old item at the staging name until the new one is in
    // place; exclusive rename refuses to clobber anything that appeared since.
    if (WQMRenameWithGrantRetry(stage, destination, YES,
                                replace ? RENAME_SWAP : RENAME_EXCL, replace) != 0) {
        int failure = errno;
        int cleanupFailure = 0;
        BOOL cleaned = WQMDeleteItemAtPath(stage, &cleanupFailure);
        if (errorText) *errorText = cleaned
            ? [NSString stringWithUTF8String:strerror(failure)]
            : [NSString stringWithFormat:@"%s; staging cleanup failed: %@",
               strerror(failure), [NSString stringWithUTF8String:strerror(cleanupFailure)]];
        return NO;
    }
    if (replace) {
        // The new item is in place and the old one sits at the staging
        // name. Failing to remove it is a partial success, not a failed
        // copy: say so in *errorText and still report the landing, or
        // the caller retries and duplicates what already arrived.
        int cleanupFailure = 0;
        if (!WQMDeleteItemAtPath(stage, &cleanupFailure) && errorText) {
            *errorText = [NSString stringWithFormat:
                          @"replaced, but the old item could not be removed: %@",
                          [NSString stringWithUTF8String:strerror(cleanupFailure)]];
        }
    }
    return YES;
}

+ (NSUInteger)transferPaths:(NSArray<NSString *> *)paths
                toDirectory:(NSString *)directory
                       move:(BOOL)move
                     policy:(WQMFileConflictPolicy)policy
                    skipped:(NSUInteger *)skippedOut
                      error:(NSString **)errorText
{
    NSUInteger landed = 0, skipped = 0;
    NSString *firstFailure = nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *source in paths) {
        NSString *name = source.lastPathComponent;
        NSString *destination = [directory stringByAppendingPathComponent:name];
        NSArray<NSString *> *required = @[
            source.stringByDeletingLastPathComponent ?: @"", source ?: @"", directory ?: @""];
        NSArray<NSString *> *borrowed = WQMAcquireGrants(required);
        @try {
            if (!WQMHasAllGrants(required, borrowed)) {
                firstFailure = firstFailure ?: [NSString stringWithFormat:@"%@: %@", name,
                    [NSString stringWithUTF8String:strerror(EPERM)]];
                continue;
            }
            struct stat sourceStat;
            if (lstat(source.fileSystemRepresentation, &sourceStat) != 0) {
                // Report the real reason: a source the sandbox will not show
                // (EPERM) is not a missing file (ENOENT), and saying so sent
                // the user looking for a file that was still there.
                int failure = errno;
                firstFailure = firstFailure ?: [NSString stringWithFormat:@"%@: %@",
                                                name, [NSString stringWithUTF8String:strerror(failure)]];
                continue;
            }
            // A folder cannot land inside itself.
            if (S_ISDIR(sourceStat.st_mode) &&
                ([directory isEqualToString:source] ||
                 [directory hasPrefix:[source stringByAppendingString:@"/"]])) {
                firstFailure = firstFailure ?: [NSString stringWithFormat:@"%@: %@",
                                                name, [NSString stringWithUTF8String:strerror(EINVAL)]];
                continue;
            }
            WQMFileConflictPolicy itemPolicy = policy;
            if ([destination isEqualToString:source]) {
                if (move) { skipped++; continue; }        // already there
                itemPolicy = WQMFileConflictKeepBoth;      // copy beside itself
                destination = [directory stringByAppendingPathComponent:WQMFreeName(name, directory)];
            }
            BOOL exists = WQMPathExists(destination);
            if (exists && itemPolicy == WQMFileConflictSkip) { skipped++; continue; }
            if (exists && itemPolicy == WQMFileConflictKeepBoth) {
                destination = [directory stringByAppendingPathComponent:WQMFreeName(name, directory)];
                exists = NO;
            }
            BOOL ok = NO;
            NSString *failure = nil;
            if (move && !exists && WQMRenameWithGrantRetry(source, destination, NO, 0, NO) == 0) {
                ok = YES;   // same volume: atomic, nothing to clean up
            } else {
                // Copy first (staged), delete the source only once it has landed.
                ok = [self stagedCopy:source toDirectory:directory destination:destination
                              replace:exists error:&failure];
                if (ok && move) {
                    // The copy landed; only removing the source failed. That
                    // is a partial success (both copies exist), reported
                    // through *errorText while still counting as landed, so
                    // the caller does not paste it again and duplicate it.
                    int removeFailure = 0;
                    if (!WQMDeleteItemAtPath(source, &removeFailure)) {
                        failure = [NSString stringWithFormat:
                                   @"copied, but the source could not be removed: %@",
                                   [NSString stringWithUTF8String:strerror(removeFailure)]];
                    }
                }
            }
            if (ok) landed++;
            if (!ok || failure) {
                firstFailure = firstFailure ?: [NSString stringWithFormat:@"%@: %@",
                                                name, failure ?: @"failed"];
            }
        } @finally {
            WQMReleaseGrants(borrowed);
        }
    }
    if (skippedOut) *skippedOut = skipped;
    if (errorText && firstFailure) *errorText = firstFailure;
    return landed;
}

+ (BOOL)renamePath:(NSString *)path toName:(NSString *)name error:(NSString **)errorText
{
    NSString *valid = [self validName:name];
    if (!valid) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(EINVAL)];
        return NO;
    }
    NSString *destination = [path.stringByDeletingLastPathComponent
                             stringByAppendingPathComponent:valid];
    if ([destination isEqualToString:path]) return YES;
    NSString *directory = path.stringByDeletingLastPathComponent;
    NSArray<NSString *> *required = @[directory ?: @"", path ?: @""];
    NSArray<NSString *> *borrowed = WQMAcquireGrants(required);
    if (!WQMHasAllGrants(required, borrowed)) {
        WQMReleaseGrants(borrowed);
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(EPERM)];
        return NO;
    }
    int result = -1;
    int failure = EPERM;
    @try {
        result = WQMRenameWithGrantRetry(path, destination, YES, RENAME_EXCL, NO);
        failure = errno;
    } @finally {
        WQMReleaseGrants(borrowed);
    }
    if (result != 0) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(failure)];
        return NO;
    }
    return YES;
}

+ (BOOL)createFolderNamed:(NSString *)name inDirectory:(NSString *)directory error:(NSString **)errorText
{
    NSString *valid = [self validName:name];
    if (!valid) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(EINVAL)];
        return NO;
    }
    NSString *path = [directory stringByAppendingPathComponent:valid];
    BOOL borrowed = wq_grant_acquire(directory);
    if (!borrowed) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(EPERM)];
        return NO;
    }
    int result = mkdir(path.fileSystemRepresentation, 0755);
    int failure = errno;
    if (borrowed) wq_grant_release(directory);
    if (result != 0) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(failure)];
        return NO;
    }
    return YES;
}

@end
