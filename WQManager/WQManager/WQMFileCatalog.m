#import "WQMFileCatalog.h"
#import "WQAccessSafety.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <string.h>
#import "WQBulkListing.h"


@implementation WQMFileCatalogCancellation {
    BOOL _cancelled;
}
- (BOOL)isCancelled { @synchronized(self) { return _cancelled; } }
- (void)cancel { @synchronized(self) { _cancelled = YES; } }
@end
/// The metadata is kept as numbers; the identity dictionary and the date are
/// made when asked for. A catalog holds tens of thousands of entries and most
/// of them are never verified or shown, so building both up front for every
/// file was most of the cost of a scan. They are rebuilt on every read rather
/// than cached, so entries can be read from any thread.
@implementation WQMFileEntry {
    NSDictionary<NSString *, NSNumber *> *_identity;
    NSDate *_modifiedAt;
    BOOL _hasMetadata;
    dev_t _device;
    uint64_t _inode;
    off_t _size;
    struct timespec _modified;
    struct timespec _changed;
}
- (void)setIdentity:(NSDictionary<NSString *, NSNumber *> *)identity { _identity = [identity copy]; }
- (NSDictionary<NSString *, NSNumber *> *)identity
{
    if (_identity || !_hasMetadata) return _identity;
    return @{@"Device": @(_device), @"Inode": @(_inode), @"Size": @(_size),
        @"MTime": @(_modified.tv_sec), @"MTimeNS": @(_modified.tv_nsec),
        @"CTime": @(_changed.tv_sec), @"CTimeNS": @(_changed.tv_nsec)};
}
- (void)setModifiedAt:(NSDate *)modifiedAt { _modifiedAt = modifiedAt; }
- (NSDate *)modifiedAt
{
    if (_modifiedAt || !_hasMetadata) return _modifiedAt;
    return [NSDate dateWithTimeIntervalSince1970:_modified.tv_sec + _modified.tv_nsec / 1e9];
}
- (void)wq_setDevice:(dev_t)device inode:(uint64_t)inode size:(off_t)size
            modified:(struct timespec)modified changed:(struct timespec)changed
{
    _hasMetadata = YES;
    _device = device;
    _inode = inode;
    _size = size;
    _modified = modified;
    _changed = changed;
}
@end

static NSDictionary *WQMCatalogIdentity(const struct stat *st)
{
    return @{@"Device": @(st->st_dev), @"Inode": @(st->st_ino), @"Size": @(st->st_size),
        @"MTime": @(st->st_mtimespec.tv_sec), @"MTimeNS": @(st->st_mtimespec.tv_nsec),
        @"CTime": @(st->st_ctimespec.tv_sec), @"CTimeNS": @(st->st_ctimespec.tv_nsec)};
}

/// Lists a directory with getattrlistbulk: the metadata of many entries per
/// call, instead of one fstatat per entry. Every subdirectory is still opened
/// without following links and checked to be the directory that was listed.
/// Subdirectories are walked after the listing of their parent ends.
/// Marks the catalog incomplete, keeping the first reason.
static void WQMCatalogGiveUp(BOOL *complete, NSMutableString *reason, NSString *why)
{
    *complete = NO;
    if (!reason.length) [reason setString:why];
}

static void WQMCatalogWalk(int fd, NSString *relative, NSMutableArray *files,
                          NSUInteger *visited, NSUInteger *skipped, BOOL *complete, NSMutableString *reason,
                          WQMFileCatalogCancellation *cancellation, NSUInteger depth)
{
    if (depth > 64) { WQMCatalogGiveUp(complete, reason, @"deeper than 64 levels"); return; }
    NSString *prefix = relative.length ? [relative stringByAppendingString:@"/"] : @"";
    NSMutableArray<NSArray *> *directories = [NSMutableArray new];
    __block BOOL capped = NO;
    int status = WQBulkList(fd, ^BOOL(const WQBulkEntry *item) {
        if (cancellation.cancelled || *visited >= 100000 || files.count >= 50000) { capped = YES; return NO; }
        (*visited)++;
        @autoreleasepool {
            NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:item->name
                                                                                       length:item->nameLength];
            if (!name) { WQMCatalogGiveUp(complete, reason, @"a name could not be read as text"); (*skipped)++; return YES; }
            if (item->error) {
                WQMCatalogGiveUp(complete, reason, [NSString stringWithFormat:@"an entry could not be described (%s)", strerror((int)item->error)]);
                (*skipped)++;
                return YES;
            }
            if (item->type == WQBulkTypeDirectory) {
                [directories addObject:@[name, [NSData dataWithBytes:item->name length:item->nameLength],
                                         @(item->device), @(item->inode)]];
            } else if (item->type == WQBulkTypeRegular) {
                WQMFileEntry *file = [WQMFileEntry new];
                file.relativePath = [prefix stringByAppendingString:name];
                file.bytes = item->allocatedSize;
                [file wq_setDevice:item->device inode:item->inode size:item->size
                          modified:item->modified changed:item->changed];
                [files addObject:file];
            } else { (*skipped)++; }
        }
        return YES;
    });
    if (status != 0) WQMCatalogGiveUp(complete, reason, [NSString stringWithFormat:@"a folder could not be listed (%s)", strerror(errno)]);
    if (capped) {
        WQMCatalogGiveUp(complete, reason, cancellation.cancelled ? @"cancelled"
                         : files.count >= 50000 ? @"over 50,000 files" : @"over 100,000 entries");
    }
    if (capped) return;
    for (NSArray *directory in directories) {
        if (cancellation.cancelled || *visited >= 100000 || files.count >= 50000) {
            WQMCatalogGiveUp(complete, reason, cancellation.cancelled ? @"cancelled"
                             : files.count >= 50000 ? @"over 50,000 files" : @"over 100,000 entries");
            return;
        }
        NSData *rawName = directory[1];
        char cName[rawName.length + 1];
        memcpy(cName, rawName.bytes, rawName.length);
        cName[rawName.length] = 0;
        int child = openat(fd, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) {
            WQMCatalogGiveUp(complete, reason, [NSString stringWithFormat:@"a folder could not be opened (%s)", strerror(errno)]);
            (*skipped)++;
            continue;
        }
        struct stat opened;
        if (fstat(child, &opened) != 0 ||
            opened.st_dev != (dev_t)[directory[2] intValue] || (uint64_t)opened.st_ino != [directory[3] unsignedLongLongValue]) {
            close(child);
            WQMCatalogGiveUp(complete, reason, @"a folder was replaced while it was being listed");
            (*skipped)++;
            continue;
        }
        WQMCatalogWalk(child, [prefix stringByAppendingString:directory[0]], files, visited, skipped,
                       complete, reason, cancellation, depth + 1);
        close(child);
    }
}

static NSData *WQMCatalogDigest(NSString *root, WQMFileEntry *entry, WQMFileCatalogCancellation *cancellation)
{
    NSString *path = [root stringByAppendingPathComponent:entry.relativePath];
    int parent = WQOpenDirectoryNoLinks(path.stringByDeletingLastPathComponent);
    if (parent < 0) return nil;
    int fd = WQOpenRegularAt(parent, path.lastPathComponent.fileSystemRepresentation, O_RDONLY, 0);
    close(parent);
    if (fd < 0) return nil;
    struct stat before, after;
    if (fstat(fd, &before) != 0 || ![WQMCatalogIdentity(&before) isEqual:entry.identity]) { close(fd); return nil; }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[64 * 1024];
    BOOL ok = YES;
    unsigned long long readBytes = 0;
    for (;;) {
        if (cancellation.cancelled) { ok = NO; break; }
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { ok = NO; break; }
        if (!count) break;
        readBytes += count;
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    if (fstat(fd, &after) != 0 || !WQSameObject(&before, &after) || before.st_size != after.st_size ||
        before.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec || before.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec ||
        before.st_ctimespec.tv_sec != after.st_ctimespec.tv_sec || before.st_ctimespec.tv_nsec != after.st_ctimespec.tv_nsec || readBytes != (unsigned long long)before.st_size) ok = NO;
    close(fd);
    if (!ok) return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

@implementation WQMFileCatalog
+ (instancetype)scanRoot:(NSString *)root cancellation:(WQMFileCatalogCancellation *)cancellation
{
    WQMFileCatalog *catalog = [self new];
    catalog.root = root;
    NSMutableArray *files = [NSMutableArray new];
    BOOL complete = YES;
    NSUInteger visited = 0, skipped = 0;
    int fd = WQOpenDirectoryNoLinks(root);
    NSMutableString *reason = [NSMutableString new];
    if (fd < 0) WQMCatalogGiveUp(&complete, reason, [NSString stringWithFormat:@"the folder could not be opened (%s)", strerror(errno)]);
    else { WQMCatalogWalk(fd, @"", files, &visited, &skipped, &complete, reason, cancellation, 0); close(fd); }
    catalog.files = [files sortedArrayUsingComparator:^NSComparisonResult(WQMFileEntry *a, WQMFileEntry *b) {
        return a.bytes == b.bytes ? [a.relativePath compare:b.relativePath] : a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    if (cancellation.cancelled) WQMCatalogGiveUp(&complete, reason, @"cancelled");
    catalog.complete = complete;
    catalog.incompleteReason = complete ? nil : [reason copy];
    catalog.skippedEntries = skipped;
    return catalog;
}
- (NSArray<WQMFileEntry *> *)filesMatching:(NSString *)query extension:(NSString *)extension
                            minimumBytes:(unsigned long long)minimumBytes limit:(NSUInteger)limit
{
    NSMutableArray *matched = [NSMutableArray new];
    NSString *suffix = [extension.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]];
    for (WQMFileEntry *file in self.files) {
        if (file.bytes < minimumBytes || (query.length && [file.relativePath rangeOfString:query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location == NSNotFound) ||
            (suffix.length && ![file.relativePath.pathExtension.lowercaseString isEqualToString:suffix])) continue;
        if (matched.count >= limit) break;
        [matched addObject:file];
    }
    return matched;
}
+ (NSArray<NSDictionary *> *)compareOlder:(WQMFileCatalog *)older newer:(WQMFileCatalog *)newer
                                    exact:(BOOL)exact cancellation:(WQMFileCatalogCancellation *)cancellation
{
    if (!older.complete || !newer.complete) return nil;
    NSMutableDictionary *before = [NSMutableDictionary new], *after = [NSMutableDictionary new];
    for (WQMFileEntry *file in older.files) if (![file.relativePath isEqual:@"manifest.plist"]) before[file.relativePath] = file;
    for (WQMFileEntry *file in newer.files) if (![file.relativePath isEqual:@"manifest.plist"]) after[file.relativePath] = file;
    NSMutableSet *paths = [NSMutableSet setWithArray:before.allKeys];
    [paths addObjectsFromArray:after.allKeys];
    NSMutableArray *changes = [NSMutableArray new];
    for (NSString *path in [paths.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        if (cancellation.cancelled) return nil;
        WQMFileEntry *a = before[path], *b = after[path];
        NSString *kind = !a ? @"added" : !b ? @"removed" : nil;
        if (a && b) {
            BOOL changed = a.bytes != b.bytes;
            if (!changed && exact) {
                NSData *hashA = a.contentDigest ?: WQMCatalogDigest(older.root, a, cancellation);
                NSData *hashB = b.contentDigest ?: WQMCatalogDigest(newer.root, b, cancellation);
                if (!hashA || !hashB) return nil;
                changed = ![hashA isEqual:hashB];
            } else if (!changed) changed = ![a.modifiedAt isEqualToDate:b.modifiedAt];
            if (changed) kind = @"changed";
        }
        if (kind) [changes addObject:@{@"Path": path, @"Kind": kind, @"Before": @(a.bytes), @"After": @(b.bytes)}];
    }
    return changes;
}
@end
