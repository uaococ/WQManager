#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <stdint.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

NS_ASSUME_NONNULL_BEGIN

static inline BOOL WQAppsSupportErrnoDenied(int err)
{
    return err == EACCES || err == EPERM;
}

static inline BOOL WQAppsSupportRequestAccessIfAvailable(NSString * _Nullable path)
{
    if (!path.length) return NO;
    static BOOL (*request)(NSString *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        request = (BOOL (*)(NSString *))dlsym(RTLD_DEFAULT, "WQAppsSupportRequestAccess");
    });
    return request ? request(path) : NO;
}

static inline BOOL WQAppsSupportErrorIsPermission(NSError * _Nullable error)
{
    if (!error) return NO;
    if ([error.domain isEqualToString:NSPOSIXErrorDomain])
        return error.code == EACCES || error.code == EPERM;
    if ([error.domain isEqualToString:NSCocoaErrorDomain] &&
        (error.code == NSFileReadNoPermissionError || error.code == NSFileWriteNoPermissionError))
        return YES;
    id underlying = error.userInfo[NSUnderlyingErrorKey];
    return [underlying isKindOfClass:NSError.class] ? WQAppsSupportErrorIsPermission(underlying) : NO;
}

static inline int WQAppsSupportLstatWithGrant(NSString *path, struct stat *info)
{
    int result = lstat(path.fileSystemRepresentation, info);
    if (result != 0 && WQAppsSupportErrnoDenied(errno) &&
        WQAppsSupportRequestAccessIfAvailable(path)) {
        result = lstat(path.fileSystemRepresentation, info);
    }
    return result;
}

static inline int WQAppsSupportOpenReadWithGrant(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0 && WQAppsSupportErrnoDenied(errno)) {
        if (WQAppsSupportRequestAccessIfAvailable(path)) {
            fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        }
        if (fd < 0 && WQAppsSupportErrnoDenied(errno) &&
            WQAppsSupportRequestAccessIfAvailable(path.stringByDeletingLastPathComponent)) {
            fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        }
    }
    return fd;
}

static inline NSArray<NSString *> * _Nullable WQAppsSupportContentsOfDirectory(
    NSString *path, NSError * _Nullable * _Nullable errorOut)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:path error:&error];
    if (!items && WQAppsSupportErrorIsPermission(error) &&
        WQAppsSupportRequestAccessIfAvailable(path)) {
        error = nil;
        items = [fm contentsOfDirectoryAtPath:path error:&error];
    }
    if (errorOut) *errorOut = error;
    return items;
}

static inline ssize_t WQAppsSupportReadlinkWithGrant(NSString *path, char *buffer, size_t size)
{
    ssize_t length = readlink(path.fileSystemRepresentation, buffer, size);
    if (length < 0 && WQAppsSupportErrnoDenied(errno) &&
        WQAppsSupportRequestAccessIfAvailable(path)) {
        length = readlink(path.fileSystemRepresentation, buffer, size);
    }
    return length;
}

// Portable, side-effect-free validation shared by the Apps implementation and
// its macOS fixture tests. Filesystem agreement is checked by WQApps.m.
// A backup or restore refuses to start when the volume is nearly full. The
// threshold is deliberately small: APFS clones make the logical size a poor
// predictor of the bytes actually consumed.
#define WQM_MIN_FREE_SPACE (256ULL * 1024ULL * 1024ULL)

static inline unsigned long long WQMAppsSupportVolumeAvailableBytes(NSString * _Nullable path)
{
    if (!path.length) return 0;
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    NSNumber *capacity = nil;
    if ([url getResourceValue:&capacity
                       forKey:NSURLVolumeAvailableCapacityForImportantUsageKey
                        error:nil] &&
        [capacity isKindOfClass:NSNumber.class]) {
        return capacity.unsignedLongLongValue;
    }
    struct statfs info = {0};
    if (statfs(path.fileSystemRepresentation, &info) == 0) {
        return (unsigned long long)info.f_bavail * (unsigned long long)info.f_bsize;
    }
    return 0;
}

static inline unsigned long long WQMAppsSupportTreeSize(NSString * _Nullable path)
{
    if (!path.length) return 0;
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    if (!isDirectory) {
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:nil];
        return [attributes[NSFileSize] unsignedLongLongValue];
    }
    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
    for (NSString *relative in enumerator) {
        @autoreleasepool {
            (void)relative;
            NSDictionary *attributes = [enumerator fileAttributes];
            if ([attributes[NSFileType] isEqual:NSFileTypeRegular]) {
                total += [attributes[NSFileSize] unsignedLongLongValue];
            }
        }
    }
    return total;
}

/// Space on disk of a file or tree (st_blocks), for usage figures. The
/// logical TreeSize above stays for copy/archive space checks, where the
/// bytes written are the logical ones.
static inline unsigned long long WQMAppsSupportAllocatedBytes(NSString * _Nullable path)
{
    if (!path.length) return 0;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return 0;
    if (!S_ISDIR(st.st_mode)) {
        return S_ISREG(st.st_mode) && st.st_blocks > 0
            ? (unsigned long long)st.st_blocks * 512ULL : 0;
    }
    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator =
        [NSFileManager.defaultManager enumeratorAtPath:path];
    for (NSString *relative in enumerator) {
        NSString *item = [path stringByAppendingPathComponent:relative];
        struct stat itemStat;
        if (lstat(item.fileSystemRepresentation, &itemStat) == 0 &&
            S_ISREG(itemStat.st_mode) && itemStat.st_blocks > 0) {
            total += (unsigned long long)itemStat.st_blocks * 512ULL;
        }
    }
    return total;
}

static inline BOOL WQAppsSupportIsBool(id _Nullable value)
{
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static inline BOOL WQAppsSupportBundleIDValid(NSString * _Nullable bundleID)
{
    if (![bundleID isKindOfClass:NSString.class] || bundleID.length < 3 || bundleID.length > 255) return NO;
    if ([bundleID hasPrefix:@"."] || [bundleID hasSuffix:@"."] || [bundleID containsString:@".."]) return NO;
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [[NSCharacterSet characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet];
    });
    return [bundleID containsString:@"."] && [bundleID rangeOfCharacterFromSet:bad].location == NSNotFound;
}

static inline BOOL WQAppsSupportIsInteger(id _Nullable value)
{
    if (![value isKindOfClass:NSNumber.class]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    const char *type = [(NSNumber *)value objCType];
    return strcmp(type, @encode(char)) == 0 || strcmp(type, @encode(unsigned char)) == 0 ||
           strcmp(type, @encode(short)) == 0 || strcmp(type, @encode(unsigned short)) == 0 ||
           strcmp(type, @encode(int)) == 0 || strcmp(type, @encode(unsigned int)) == 0 ||
           strcmp(type, @encode(long)) == 0 || strcmp(type, @encode(unsigned long)) == 0 ||
           strcmp(type, @encode(long long)) == 0 || strcmp(type, @encode(unsigned long long)) == 0;
}

static inline void WQAppsSupportHashU64(CC_SHA256_CTX *ctx, uint64_t value)
{
    uint8_t bytes[8];
    for (NSUInteger i = 0; i < 8; i++) bytes[i] = (uint8_t)(value >> (56 - 8 * i));
    CC_SHA256_Update(ctx, bytes, (CC_LONG)sizeof(bytes));
}

static inline void WQAppsSupportHashBlob(CC_SHA256_CTX *ctx, const void * _Nullable bytes, NSUInteger length)
{
    WQAppsSupportHashU64(ctx, (uint64_t)length);
    if (length) CC_SHA256_Update(ctx, bytes, (CC_LONG)length);
}

// Unlike enumeratorAtPath:, reports directories that could not be enumerated.
// Sockets, pipes and device nodes are left out; `skipped`, when given, counts them per
// containing folder ("" for the root) so a folder's size can be read without them.
// `excludedTop`: names directly under `path` left out with everything in them (a quick
// backup's Library/Caches, as WQMBackupRecord.excludedPaths says).
static inline NSArray<NSString *> * _Nullable WQAppsSupportCompleteTreePathsSkipping(
    NSString *path, NSSet<NSString *> * _Nullable excludedTop, NSProgress * _Nullable progress,
    NSString * _Nullable * _Nullable errorOut, NSDictionary<NSString *, NSNumber *> * _Nullable * _Nullable skipped)
{
    NSMutableDictionary<NSString *, NSNumber *> *skippedCounts = [NSMutableDictionary new];
    if (skipped) *skipped = skippedCounts;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    // Retain errors across each pool, then write back to the caller outside it.
    NSString *failure = nil;
    NSError *scanError = nil;
    for (int attempt = 0; attempt < 2; attempt++) {
        [skippedCounts removeAllObjects];
        [paths removeAllObjects];
        failure = nil;
        scanError = nil;
        __block NSError *handlerError = nil;
        __block NSURL *handlerURL = nil;
        NSURL *root = [NSURL fileURLWithPath:path isDirectory:YES];
        NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:root includingPropertiesForKeys:@[NSURLFileResourceTypeKey] options:0
            errorHandler:^BOOL(NSURL * _Nonnull url, NSError * _Nonnull error) {
                handlerError = error;
                handlerURL = url;
                return NO;
            }];
        // A failed enumerator creation need not invoke its error handler.
        // Keep callback errors on the existing retry path.
        if (!enumerator && !handlerError) {
            failure = [NSString stringWithFormat:@"Cannot enumerate %@", path.lastPathComponent];
            break;
        }
        for (NSURL *item in enumerator) {
            @autoreleasepool {
                if (progress.cancelled) return nil;
                NSArray<NSString *> *components = item.pathComponents;
                NSUInteger depth = enumerator.level;
                if (!depth || depth >= components.count) {
                    failure = [NSString stringWithFormat:@"Cannot enumerate %@", path.lastPathComponent];
                    break;
                }
                // Sockets, pipes and device nodes are left out of backups (WQMFileCopy.h), so every
                // listing, digest and content signature leaves them out too.
                NSString *type = nil;
                [item getResourceValue:&type forKey:NSURLFileResourceTypeKey error:NULL];
                NSRange relative = NSMakeRange(components.count - depth, depth);
                NSString *relativePath = [[components subarrayWithRange:relative] componentsJoinedByString:@"/"];
                if (depth == 1 && [excludedTop containsObject:relativePath]) {
                    [enumerator skipDescendants];
                    continue;
                }
                if ([type isEqualToString:NSURLFileResourceTypeSocket] || [type isEqualToString:NSURLFileResourceTypeNamedPipe] ||
                    [type isEqualToString:NSURLFileResourceTypeCharacterSpecial] || [type isEqualToString:NSURLFileResourceTypeBlockSpecial]) {
                    NSString *parent = relativePath.stringByDeletingLastPathComponent;
                    skippedCounts[parent] = @(skippedCounts[parent].unsignedIntegerValue + 1);
                    continue;
                }
                [paths addObject:relativePath];
            }
        }
        if (failure) break;
        scanError = handlerError;
        if (!scanError) break;
        if (attempt == 0 && WQAppsSupportErrorIsPermission(scanError)) {
            NSString *failedPath = handlerURL.path ?: path;
            if (WQAppsSupportRequestAccessIfAvailable(failedPath)) continue;
            if (![failedPath isEqualToString:path] && WQAppsSupportRequestAccessIfAvailable(path)) continue;
        }
        if (errorOut) *errorOut = scanError.localizedDescription ?: [NSString stringWithFormat:@"Cannot enumerate %@", path.lastPathComponent];
        return nil;
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        return nil;
    }
    [paths sortUsingSelector:@selector(compare:)];
    return paths;
}

static inline NSArray<NSString *> * _Nullable WQAppsSupportCompleteTreePaths(
    NSString *path, NSProgress * _Nullable progress, NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportCompleteTreePathsSkipping(path, nil, progress, errorOut, NULL);
}

// APFS gives a folder 32 bytes per entry (64 for an empty one). A folder holding
// special files reads as it would without them, as its copy in a backup does; any
// other folder keeps its size exactly, so signatures made before are unchanged.
static inline uint64_t WQAppsSupportListedSize(const struct stat *st, NSString *relative,
                                               NSDictionary<NSString *, NSNumber *> * _Nullable skipped)
{
    uint64_t size = (uint64_t)st->st_size;
    if (!S_ISDIR(st->st_mode)) return size;
    uint64_t removed = 32 * (uint64_t)skipped[relative].unsignedIntegerValue;
    return size > removed ? size - removed : size;
}

// Deterministic SHA-256 over length-prefixed tree metadata. `includeIdentity`
// adds inode/mtime/ctime for source-stability checks; the shape variant omits
// them and is suitable for comparing a source with its copy. A digest keeps
// memory bounded and makes filenames containing delimiters unambiguous.
static inline NSString * _Nullable WQAppsSupportTreeSignature(NSString *path, BOOL includeIdentity,
                                                   BOOL * _Nullable exists,
                                                   NSString * _Nullable * _Nullable errorOut)
{
    struct stat rootStat;
    if (WQAppsSupportLstatWithGrant(path, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (!WQAppsSupportContentsOfDirectory(path, &listError)) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    // The same walk as WQAppsSupportTreeDigests, so the two stay comparable: a
    // folder that cannot be listed is an error here too, not silently skipped.
    NSArray<NSString *> *relativePaths = WQAppsSupportCompleteTreePaths(path, nil, errorOut);
    if (!relativePaths) return nil;

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    NSString *failure = nil;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            NSString *item = [path stringByAppendingPathComponent:relative];
            struct stat itemStat;
            if (WQAppsSupportLstatWithGrant(item, &itemStat) != 0) {
                failure = [NSString stringWithFormat:@"Cannot inspect %@", relative];
                break;
            }
            unsigned type = (unsigned)(itemStat.st_mode & S_IFMT);
            const char *name = relative.UTF8String;
            NSUInteger nameLength = name ? strlen(name) : 0;
            if (!name) {
                failure = [NSString stringWithFormat:@"Cannot encode %@", relative];
                break;
            }
            uint8_t tag = includeIdentity ? 'I' : 'S';
            CC_SHA256_Update(&ctx, &tag, 1);
            WQAppsSupportHashBlob(&ctx, name, nameLength);
            WQAppsSupportHashU64(&ctx, type);
            WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat.st_mode & 07777));
            if (includeIdentity) {
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ino);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_size);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_sec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_nsec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_sec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_nsec);
            } else if (type == S_IFREG) {
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_size);
            } else if (type == S_IFLNK) {
                char target[PATH_MAX];
                ssize_t length = WQAppsSupportReadlinkWithGrant(item, target, sizeof(target) - 1);
                if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                    failure = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                    break;
                }
                WQAppsSupportHashBlob(&ctx, target, (NSUInteger)length);
            }
        }
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

// One traversal that produces the identity signature, the shape signature and
// the total regular-file bytes. Byte-identical to calling
// WQAppsSupportTreeSignature(path, YES) and WQAppsSupportTreeSignature(path, NO)
// back to back, and to summing WQMBackupTreeSize over the same tree. Callers
// that need all three should use this instead of walking the tree repeatedly.
static inline BOOL WQAppsSupportTreeDigestsExcluding(NSString *path, NSSet<NSString *> * _Nullable excludedTop,
                                                     BOOL * _Nullable exists,
                                                     NSString * _Nullable * _Nullable identityOut,
                                                     NSString * _Nullable * _Nullable shapeOut,
                                                     unsigned long long * _Nullable totalBytesOut,
                                                     NSString * _Nullable * _Nullable errorOut)
{
    struct stat rootStat;
    if (WQAppsSupportLstatWithGrant(path, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            if (identityOut) *identityOut = @"<missing>";
            if (shapeOut) *shapeOut = @"<missing>";
            if (totalBytesOut) *totalBytesOut = 0;
            return YES;
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return NO;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return NO;
    }
    NSError *listError = nil;
    if (!WQAppsSupportContentsOfDirectory(path, &listError)) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return NO;
    }
    if (exists) *exists = YES;

    NSArray<NSString *> *relativePaths = WQAppsSupportCompleteTreePathsSkipping(path, excludedTop, nil, errorOut, NULL);
    if (!relativePaths) return NO;

    CC_SHA256_CTX identityCtx, shapeCtx;
    CC_SHA256_Init(&identityCtx);
    CC_SHA256_Init(&shapeCtx);
    unsigned long long total = 0;
    NSString *failure = nil;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            NSString *item = [path stringByAppendingPathComponent:relative];
            struct stat itemStat;
            if (WQAppsSupportLstatWithGrant(item, &itemStat) != 0) {
                failure = [NSString stringWithFormat:@"Cannot inspect %@", relative];
                break;
            }
            uint64_t itemType = (uint64_t)(itemStat.st_mode & S_IFMT);
            const char *name = relative.UTF8String;
            NSUInteger nameLength = name ? strlen(name) : 0;
            if (!name) {
                failure = [NSString stringWithFormat:@"Cannot encode %@", relative];
                break;
            }

            uint8_t identityTag = 'I';
            CC_SHA256_Update(&identityCtx, &identityTag, 1);
            WQAppsSupportHashBlob(&identityCtx, name, nameLength);
            WQAppsSupportHashU64(&identityCtx, itemType);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)(itemStat.st_mode & 07777));
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_ino);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_size);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_mtimespec.tv_sec);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_mtimespec.tv_nsec);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_ctimespec.tv_sec);
            WQAppsSupportHashU64(&identityCtx, (uint64_t)itemStat.st_ctimespec.tv_nsec);

            uint8_t shapeTag = 'S';
            CC_SHA256_Update(&shapeCtx, &shapeTag, 1);
            WQAppsSupportHashBlob(&shapeCtx, name, nameLength);
            WQAppsSupportHashU64(&shapeCtx, itemType);
            WQAppsSupportHashU64(&shapeCtx, (uint64_t)(itemStat.st_mode & 07777));
            if (itemType == S_IFREG) {
                WQAppsSupportHashU64(&shapeCtx, (uint64_t)itemStat.st_size);
                total += (unsigned long long)itemStat.st_size;
            } else if (itemType == S_IFLNK) {
                char target[PATH_MAX];
                ssize_t length = WQAppsSupportReadlinkWithGrant(item, target, sizeof(target) - 1);
                if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                    failure = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                    break;
                }
                WQAppsSupportHashBlob(&shapeCtx, target, (NSUInteger)length);
            }
        }
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        return NO;
    }

    unsigned char identityDigest[CC_SHA256_DIGEST_LENGTH];
    unsigned char shapeDigest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(identityDigest, &identityCtx);
    CC_SHA256_Final(shapeDigest, &shapeCtx);
    NSMutableString *identityHex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    NSMutableString *shapeHex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [identityHex appendFormat:@"%02x", identityDigest[i]];
        [shapeHex appendFormat:@"%02x", shapeDigest[i]];
    }
    if (identityOut) *identityOut = identityHex;
    if (shapeOut) *shapeOut = shapeHex;
    if (totalBytesOut) *totalBytesOut = total;
    return YES;
}

static inline BOOL WQAppsSupportTreeDigests(NSString *path, BOOL * _Nullable exists,
                                            NSString * _Nullable * _Nullable identityOut,
                                            NSString * _Nullable * _Nullable shapeOut,
                                            unsigned long long * _Nullable totalBytesOut,
                                            NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportTreeDigestsExcluding(path, nil, exists, identityOut, shapeOut, totalBytesOut, errorOut);
}

// Stable identity for a small regular file (the backup manifest): size, mtime,
// inode and the SHA-256 of its bytes. Comparing two fingerprints detects a
// manifest that was replaced between "verified" and "trusted".
static inline NSString * _Nullable WQAppsSupportFileFingerprint(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return [NSString stringWithFormat:@"%llu:%lld:%ld:%llu:%@",
            (unsigned long long)st.st_size,
            (long long)st.st_mtimespec.tv_sec,
            (long)st.st_mtimespec.tv_nsec,
            (unsigned long long)st.st_ino,
            hex];
}

// Content-level digest for backup verification: metadata plus every regular
// file's bytes. Reading is streamed; a file that changes while it is hashed
// fails with an error rather than producing a torn digest.
// Content digest with an optional pacing hook: `consumeBytes` is called after
// each chunk is read, before the next read starts.
static inline NSString * _Nullable WQAppsSupportTreeContentSignatureExcluding(
    NSString *path, NSSet<NSString *> * _Nullable excludedTop, BOOL * _Nullable exists,
    void (^ _Nullable consumeBytes)(unsigned long long bytes),
    NSProgress * _Nullable progress, NSString * _Nullable * _Nullable errorOut)
{
    if (progress.cancelled) return nil;
    struct stat rootStat;
    if (WQAppsSupportLstatWithGrant(path, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (!WQAppsSupportContentsOfDirectory(path, &listError)) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    NSDictionary<NSString *, NSNumber *> *skipped = nil;
    NSArray<NSString *> *relativePaths = WQAppsSupportCompleteTreePathsSkipping(path, excludedTop, progress, errorOut, &skipped);
    if (!relativePaths) return nil;

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    // Keep the allocation and read capacity together; sizeof(buffer) would be a pointer size.
    NSMutableData *readBuffer = [NSMutableData dataWithLength:64 * 1024];
    void *buffer = readBuffer.mutableBytes;
    NSString *failure = nil;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            if (progress.cancelled) return nil;
            NSString *item = [path stringByAppendingPathComponent:relative];
            struct stat itemStat;
            if (WQAppsSupportLstatWithGrant(item, &itemStat) != 0) {
                failure = [NSString stringWithFormat:@"Cannot inspect %@", relative];
                break;
            }
            const char *name = relative.UTF8String;
            if (!name) {
                failure = [NSString stringWithFormat:@"Cannot encode %@", relative];
                break;
            }
            uint8_t tag = 'C';
            CC_SHA256_Update(&ctx, &tag, 1);
            WQAppsSupportHashBlob(&ctx, name, strlen(name));
            WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat.st_mode & S_IFMT));
            WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat.st_mode & 07777));
            WQAppsSupportHashU64(&ctx, WQAppsSupportListedSize(&itemStat, relative, skipped));
            if (S_ISREG(itemStat.st_mode)) {
                int fd = WQAppsSupportOpenReadWithGrant(item);
                if (fd < 0) {
                    failure = [NSString stringWithFormat:@"Cannot read %@", relative];
                    break;
                }
                struct stat after;
                BOOL ok = fstat(fd, &after) == 0 && S_ISREG(after.st_mode) &&
                    after.st_dev == itemStat.st_dev && after.st_ino == itemStat.st_ino;
                int readError = 0;
                for (;;) {
                    if (progress.cancelled) { close(fd); return nil; }
                    if (!ok) break;
                    ssize_t n = read(fd, buffer, readBuffer.length);
                    if (n < 0) {
                        if (errno == EINTR) continue;
                        readError = errno;
                        ok = NO;
                        break;
                    }
                    if (n == 0) break;
                    CC_SHA256_Update(&ctx, buffer, (CC_LONG)n);
                    if (consumeBytes) consumeBytes((unsigned long long)n);
                }
                struct stat finalStat;
                if (ok && (fstat(fd, &finalStat) != 0 ||
                           finalStat.st_size != itemStat.st_size ||
                           finalStat.st_mtimespec.tv_sec != itemStat.st_mtimespec.tv_sec ||
                           finalStat.st_mtimespec.tv_nsec != itemStat.st_mtimespec.tv_nsec ||
                           finalStat.st_ctimespec.tv_sec != itemStat.st_ctimespec.tv_sec ||
                           finalStat.st_ctimespec.tv_nsec != itemStat.st_ctimespec.tv_nsec)) ok = NO;
                int err = errno;
                close(fd);
                if (!ok) {
                    // A read that failed is not a file that changed: say which, with the
                    // system's reason, so a refused read is not mistaken for a busy app.
                    failure = readError
                        ? [NSString stringWithFormat:@"Cannot read %@ (%s)", relative, strerror(readError)]
                        : [NSString stringWithFormat:@"%@ changed while it was read", relative];
                    errno = readError ?: err;
                    break;
                }
            } else if (S_ISLNK(itemStat.st_mode)) {
                char target[PATH_MAX];
                ssize_t length = WQAppsSupportReadlinkWithGrant(item, target, sizeof(target) - 1);
                if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                    failure = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                    break;
                }
                WQAppsSupportHashBlob(&ctx, target, (NSUInteger)length);
            }
        }
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static inline NSString * _Nullable WQAppsSupportTreeContentSignatureCancellable(
    NSString *path, BOOL * _Nullable exists, void (^ _Nullable consumeBytes)(unsigned long long bytes),
    NSProgress * _Nullable progress, NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportTreeContentSignatureExcluding(path, nil, exists, consumeBytes, progress, errorOut);
}

static inline NSString * _Nullable WQAppsSupportTreeContentSignaturePaced(
    NSString *path, BOOL * _Nullable exists, void (^ _Nullable consumeBytes)(unsigned long long bytes),
    NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportTreeContentSignatureCancellable(path, exists, consumeBytes, nil, errorOut);
}

NS_ASSUME_NONNULL_END
