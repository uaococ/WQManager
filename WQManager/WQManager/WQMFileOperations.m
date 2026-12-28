//
//  WQMFileOperations.m
//  WQManager
//
//  See WQMFileOperations.h. Staged-copy approach after WQ Files
//  (kolbicz/WQFiles, GPL-3.0).
//

#import "WQMFileOperations.h"
#import "WQAccess.h"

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
/// acquisition there and reports the real failure. Token-covered folders
/// borrow nothing and releasing them is a no-op (see wq_grant_acquire).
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
    return lstat(path.fileSystemRepresentation, &st) == 0;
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
    if (![manager copyItemAtPath:source toPath:stage error:&error]) {
        NSError *cleanupError = nil;
        BOOL cleaned = ![manager fileExistsAtPath:stage] ||
            [manager removeItemAtPath:stage error:&cleanupError];
        if (errorText) *errorText = cleaned ? WQMErrorText(error)
            : [NSString stringWithFormat:@"%@; staging cleanup failed: %@",
               WQMErrorText(error), WQMErrorText(cleanupError)];
        return NO;
    }
    // Swap keeps the old item at the staging name until the new one is in
    // place; exclusive rename refuses to clobber anything that appeared since.
    if (renamex_np(stage.fileSystemRepresentation, destination.fileSystemRepresentation,
                   replace ? RENAME_SWAP : RENAME_EXCL) != 0) {
        int failure = errno;
        NSError *cleanupError = nil;
        BOOL cleaned = [manager removeItemAtPath:stage error:&cleanupError];
        if (errorText) *errorText = cleaned
            ? [NSString stringWithUTF8String:strerror(failure)]
            : [NSString stringWithFormat:@"%s; staging cleanup failed: %@",
               strerror(failure), WQMErrorText(cleanupError)];
        return NO;
    }
    if (replace) {
        // The new item is in place and the old one sits at the staging
        // name. Failing to remove it is a partial success, not a failed
        // copy: say so in *errorText and still report the landing, or
        // the caller retries and duplicates what already arrived.
        NSError *cleanupError = nil;
        if (![manager removeItemAtPath:stage error:&cleanupError] && errorText) {
            *errorText = [NSString stringWithFormat:
                          @"replaced, but the old item could not be removed: %@",
                          WQMErrorText(cleanupError)];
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
        if (move && !exists && rename(source.fileSystemRepresentation,
                                      destination.fileSystemRepresentation) == 0) {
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
                NSError *removeError = nil;
                if (![manager removeItemAtPath:source error:&removeError]) {
                    failure = [NSString stringWithFormat:
                               @"copied, but the source could not be removed: %@",
                               WQMErrorText(removeError)];
                }
            }
        }
        if (ok) landed++;
        if (!ok || failure) {
            firstFailure = firstFailure ?: [NSString stringWithFormat:@"%@: %@",
                                            name, failure ?: @"failed"];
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
    if (renamex_np(path.fileSystemRepresentation, destination.fileSystemRepresentation,
                   RENAME_EXCL) != 0) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(errno)];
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
    if (mkdir(path.fileSystemRepresentation, 0755) != 0) {
        if (errorText) *errorText = [NSString stringWithUTF8String:strerror(errno)];
        return NO;
    }
    return YES;
}

@end
