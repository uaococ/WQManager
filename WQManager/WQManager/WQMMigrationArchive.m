#import "WQMMigrationArchive.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMLanguageManager.h"
#import <AppleArchive/AppleArchive.h>
#import <errno.h>
#import <limits.h>

static const NSUInteger WQMMigrationEntryLimit = 500000;
enum { WQMMigrationChunkSize = 64 * 1024 };

static NSError *WQMMigrationArchiveError(NSString *message)
{
    return [NSError errorWithDomain:@"WQMMigrationArchive" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

static BOOL WQMMigrationValidEntry(NSString *path)
{
    if (!path.length || path.length >= PATH_MAX || [path containsString:@"\\"] ||
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    if (parts.count > 128) return NO;
    for (NSString *part in parts) {
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return NO;
    }
    return YES;
}

static NSString *WQMMigrationDigest(int fd, NSProgress *progress)
{
    if (lseek(fd, 0, SEEK_SET) < 0) return nil;
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    uint8_t buffer[WQMMigrationChunkSize];
    for (;;) {
        if (progress.cancelled) return nil;
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) return nil;
        if (!count) break;
        CC_SHA256_Update(&hash, buffer, (CC_LONG)count);
    }
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &hash);
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(bytes) * 2];
    for (NSUInteger index = 0; index < sizeof(bytes); index++) [hex appendFormat:@"%02x", bytes[index]];
    return hex;
}

static BOOL WQMMigrationWriteEntry(AAArchiveStream stream, NSString *root, NSString *path, uint64_t *budget,
                                   NSProgress *progress)
{
    if (!WQMMigrationValidEntry(path)) return NO;
    NSString *source = [root stringByAppendingPathComponent:path];
    int parent = WQOpenDirectoryNoLinks(source.stringByDeletingLastPathComponent);
    if (parent < 0) return NO;
    int fd = openat(parent, source.lastPathComponent.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    close(parent);
    if (fd < 0) return NO;
    struct stat info = {0};
    BOOL ok = fstat(fd, &info) == 0 && (S_ISREG(info.st_mode) || S_ISDIR(info.st_mode)) && !(info.st_mode & 07000);
    BOOL file = S_ISREG(info.st_mode);
    uint64_t remaining = file ? (uint64_t)info.st_size : 0;
    uint64_t headerAllowance = 64 + [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (remaining > *budget || headerAllowance > *budget - remaining) ok = NO;
    if (ok) *budget -= remaining + headerAllowance;
    AAHeader header = ok ? AAHeaderCreate() : NULL;
    ok = header && AAHeaderAppendFieldUInt(header, AA_FIELD_TYP, file ? AA_ENTRY_TYPE_REG : AA_ENTRY_TYPE_DIR) >= 0 &&
        AAHeaderAppendFieldCString(header, AA_FIELD_PAT, path.fileSystemRepresentation) >= 0 &&
        AAHeaderAppendFieldUInt(header, AA_FIELD_MOD, info.st_mode & 0777) >= 0 &&
        (!file || AAHeaderAppendFieldBlob(header, AA_FIELD_DAT, remaining) >= 0) &&
        AAArchiveStreamWriteHeader(stream, header) == 0;
    AAHeaderDestroy(header);
    uint8_t buffer[WQMMigrationChunkSize];
    while (ok && remaining && !progress.cancelled) {
        ssize_t count = read(fd, buffer, (size_t)MIN(remaining, sizeof(buffer)));
        if (count < 0 && errno == EINTR) continue;
        ok = count > 0 && AAArchiveStreamWriteBlob(stream, AA_FIELD_DAT, buffer, (size_t)count) == 0;
        if (ok) remaining -= (uint64_t)count;
    }
    if (ok && file) {
        struct stat last = {0};
        ok = fstat(fd, &last) == 0 && last.st_size == info.st_size &&
            last.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec && last.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec;
    }
    close(fd);
    return ok && !remaining && !progress.cancelled;
}

static BOOL WQMMigrationWriteBytes(int fd, const uint8_t *bytes, size_t length)
{
    while (length) {
        ssize_t count = write(fd, bytes, length);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static BOOL WQMMigrationReadEntry(AAArchiveStream stream, AAHeader header, NSString *root,
                                 NSMutableDictionary<NSString *, NSNumber *> *directories,
                                 uint64_t *budget, NSProgress *progress)
{
    uint64_t type = 0;
    uint64_t mode = 0;
    uint64_t size = 0;
    uint64_t offset = 0;
    char name[PATH_MAX] = {0};
    size_t nameLength = 0;
    if (AAHeaderGetFieldUIntWithKey(header, AA_FIELD_TYP, &type) != 1 ||
        AAHeaderGetFieldUIntWithKey(header, AA_FIELD_MOD, &mode) != 1 || mode > 0777 ||
        AAHeaderGetFieldStringWithKey(header, AA_FIELD_PAT, sizeof(name), name, &nameLength) != 1 ||
        !nameLength || nameLength >= sizeof(name) || memchr(name, 0, nameLength)) return NO;
    BOOL file = type == AA_ENTRY_TYPE_REG;
    // Accept exactly the fields produced by this format. This excludes link, ACL and extended attribute entries.
    if (AAHeaderGetFieldCount(header) != (file ? 4 : 3) ||
        (!file && type != AA_ENTRY_TYPE_DIR) ||
        (file && AAHeaderGetFieldBlobWithKey(header, AA_FIELD_DAT, &size, &offset) != 1) ||
        size > *budget) return NO;
    NSString *relative = [[NSString alloc] initWithBytes:name length:nameLength encoding:NSUTF8StringEncoding];
    if (!relative || !WQMMigrationValidEntry(relative)) return NO;
    NSString *parent = relative.stringByDeletingLastPathComponent;
    if (parent.length && directories[parent] == nil) return NO;
    NSString *path = [root stringByAppendingPathComponent:relative];
    if (!file) {
        if (mkdir(path.fileSystemRepresentation, 0700) != 0) return NO;
        directories[relative] = @(mode);
        return YES;
    }
    *budget -= size;
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    BOOL ok = YES;
    uint8_t buffer[WQMMigrationChunkSize];
    while (ok && size && !progress.cancelled) {
        size_t length = (size_t)MIN(size, sizeof(buffer));
        ok = AAArchiveStreamReadBlob(stream, AA_FIELD_DAT, buffer, length) == 0 &&
            WQMMigrationWriteBytes(fd, buffer, length);
        size -= length;
    }
    if (ok && !size && !progress.cancelled) ok = fchmod(fd, (mode_t)mode) == 0;
    return close(fd) == 0 && ok && !size && !progress.cancelled;
}

@implementation WQMMigrationArchive

+ (NSString *)packDirectory:(NSURL *)package toFile:(NSURL *)file cancellation:(NSProgress *)cancellation
                      error:(NSError **)error
{
    NSString *scanError = nil;
    NSArray<NSString *> *paths = WQAppsSupportCompleteTreePaths(package.path, cancellation, &scanError);
    uint64_t freeBytes = WQMAppsSupportVolumeAvailableBytes(file.URLByDeletingLastPathComponent.path);
    uint64_t budget = freeBytes > WQM_MIN_FREE_SPACE ? freeBytes - WQM_MIN_FREE_SPACE : 0;
    int fd = budget && paths.count && paths.count <= WQMMigrationEntryLimit
        ? open(file.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600) : -1;
    AAByteStream bytes = fd >= 0 ? AAFileStreamOpenWithFD(fd, 0) : NULL;
    AAArchiveStream archive = bytes ? AAEncodeArchiveOutputStreamOpen(bytes, NULL, NULL, 0, 1) : NULL;
    BOOL ok = archive != NULL;
    for (NSString *path in paths) {
        if (!ok || cancellation.cancelled) break;
        @autoreleasepool { ok = WQMMigrationWriteEntry(archive, package.path, path, &budget, cancellation); }
    }
    if (AAArchiveStreamClose(archive) != 0) ok = NO;
    if (AAByteStreamClose(bytes) != 0) ok = NO;
    NSString *digest = ok ? WQMMigrationDigest(fd, cancellation) : nil;
    if (fd >= 0) {
        close(fd);
        if (!digest) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    }
    if (!digest && error) *error = WQMMigrationArchiveError(scanError ?:
        WQML(@"MIGRATION_PACK_ERROR", @"无法打包备份。请检查剩余空间，或确认备份只包含普通文件和目录。"));
    return digest;
}

+ (BOOL)unpackFile:(NSURL *)file expectedDigest:(NSString *)digest toNewDirectory:(NSURL *)package
      cancellation:(NSProgress *)cancellation error:(NSError **)error
{
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    struct stat info = {0};
    BOOL regular = fd >= 0 && fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0;
    if (!regular || ![WQMMigrationDigest(fd, cancellation) isEqualToString:digest] || lseek(fd, 0, SEEK_SET) < 0) {
        if (fd >= 0) close(fd);
        if (error) *error = WQMMigrationArchiveError(WQML(@"MIGRATION_DIGEST_ERROR", @"文件校验失败。请从发送设备重新获取迁移码。"));
        return NO;
    }
    uint64_t freeBytes = WQMAppsSupportVolumeAvailableBytes(package.URLByDeletingLastPathComponent.path);
    uint64_t budget = freeBytes > WQM_MIN_FREE_SPACE ? MIN((uint64_t)info.st_size, freeBytes - WQM_MIN_FREE_SPACE) : 0;
    BOOL created = budget && mkdir(package.fileSystemRepresentation, 0700) == 0;
    AAByteStream bytes = created ? AAFileStreamOpenWithFD(fd, 0) : NULL;
    AAArchiveStream archive = bytes ? AADecodeArchiveInputStreamOpen(bytes, NULL, NULL, 0, 1) : NULL;
    BOOL ok = archive != NULL;
    AAHeader header = NULL;
    NSUInteger entries = 0;
    NSMutableDictionary<NSString *, NSNumber *> *directories = [NSMutableDictionary new];
    while (ok && !cancellation.cancelled) {
        int state = AAArchiveStreamReadHeader(archive, &header);
        if (state == 0) break;
        @autoreleasepool {
            ok = state == 1 && ++entries <= WQMMigrationEntryLimit &&
                WQMMigrationReadEntry(archive, header, package.path, directories, &budget, cancellation);
        }
    }
    AAHeaderDestroy(header);
    if (AAArchiveStreamClose(archive) != 0) ok = NO;
    if (AAByteStreamClose(bytes) != 0) ok = NO;
    close(fd);
    ok = ok && entries && !cancellation.cancelled;
    // Apply directory permissions after all children have been created.
    for (NSString *path in [[directories.allKeys sortedArrayUsingSelector:@selector(compare:)] reverseObjectEnumerator]) {
        if (!ok) break;
        NSString *directory = [package.path stringByAppendingPathComponent:path];
        ok = chmod(directory.fileSystemRepresentation, (mode_t)directories[path].unsignedIntValue) == 0;
    }
    if (!ok && created) [NSFileManager.defaultManager removeItemAtURL:package error:nil];
    if (!ok && error) *error = WQMMigrationArchiveError(WQML(@"MIGRATION_UNPACK_ERROR", @"备份包损坏、含有不支持的文件，或设备剩余空间不足。"));
    return ok;
}

@end
