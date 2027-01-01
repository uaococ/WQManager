#import "WQMPerfProbe.h"
#import "WQMPerf.h"

#if !WQM_PERF_ENABLED

void WQMPerfProbeRunIfRequested(void) {}

#else

#import <dirent.h>
#import <fcntl.h>
#import <sys/attr.h>
#import <sys/stat.h>
#import <unistd.h>
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMContainerAccess.h"
#import "WQMFileCatalog.h"
#import "WQBulkListing.h"

typedef struct {
    uint64_t files, directories, other, errors, calls;
} WQMProbeCount;

static NSString *WQMProbeCountText(WQMProbeCount count)
{
    return [NSString stringWithFormat:@"files %llu dirs %llu other %llu errors %llu calls %llu",
            count.files, count.directories, count.other, count.errors, count.calls];
}

#pragma mark - Walks

/// readdir, optionally with one fstatat per entry (the 0.7.0 catalog pattern),
/// building no objects. `calls` counts fstatat and openat calls.
static void WQMProbeReaddir(int fd, BOOL statEach, WQMProbeCount *count, int depth)
{
    if (depth > 64) { count->errors++; return; }
    int listing = dup(fd);
    DIR *directory = listing >= 0 ? fdopendir(listing) : NULL;
    if (!directory) { if (listing >= 0) close(listing); count->errors++; return; }
    NSMutableArray<NSData *> *children = [NSMutableArray new];
    struct dirent *entry;
    while ((entry = readdir(directory))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        int type = entry->d_type;
        if (statEach) {
            struct stat st;
            count->calls++;
            if (fstatat(fd, entry->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) { count->errors++; continue; }
            type = S_ISDIR(st.st_mode) ? DT_DIR : S_ISREG(st.st_mode) ? DT_REG : DT_UNKNOWN;
        }
        if (type == DT_DIR) {
            count->directories++;
            [children addObject:[NSData dataWithBytes:entry->d_name length:strlen(entry->d_name) + 1]];
        } else if (type == DT_REG) count->files++;
        else count->other++;
    }
    closedir(directory);
    for (NSData *name in children) {
        count->calls++;
        int child = openat(fd, name.bytes, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) { count->errors++; continue; }
        WQMProbeReaddir(child, statEach, count, depth + 1);
        close(child);
    }
}

/// getattrlistbulk with the same attributes the catalog asks for, building no
/// objects. `calls` counts getattrlistbulk and openat calls.
static void WQMProbeBulk(int fd, size_t bufferSize, WQMProbeCount *count, int depth)
{
    if (depth > 64) { count->errors++; return; }
    struct attrlist request = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_DEVID |
                      ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_FILEID,
        .fileattr = ATTR_FILE_DATALENGTH,
    };
    char *buffer = malloc(bufferSize);
    if (!buffer) { count->errors++; return; }
    NSMutableArray<NSData *> *children = [NSMutableArray new];
    for (;;) {
        count->calls++;
        int found = getattrlistbulk(fd, &request, buffer, bufferSize, 0);
        if (found < 0) { if (errno == EINTR) continue; count->errors++; break; }
        if (found == 0) break;
        const char *record = buffer;
        for (int index = 0; index < found; index++) {
            uint32_t length;
            memcpy(&length, record, sizeof(length));
            const char *cursor = record + sizeof(uint32_t);
            attribute_set_t returned;
            memcpy(&returned, cursor, sizeof(returned));
            cursor += sizeof(returned);
            uint32_t error = 0;
            if (returned.commonattr & ATTR_CMN_ERROR) { memcpy(&error, cursor, 4); cursor += 4; }
            attrreference_t reference;
            memcpy(&reference, cursor, sizeof(reference));
            const char *name = cursor + reference.attr_dataoffset;
            cursor += sizeof(reference);
            if (error || !(returned.commonattr & ATTR_CMN_OBJTYPE)) { count->errors++; record += length; continue; }
            cursor += sizeof(dev_t);
            fsobj_type_t type;
            memcpy(&type, cursor, sizeof(type));
            if (type == 2) {
                count->directories++;
                [children addObject:[NSData dataWithBytes:name length:strnlen(name, reference.attr_length) + 1]];
            } else if (type == 1) count->files++;
            else count->other++;
            record += length;
        }
    }
    free(buffer);
    for (NSData *name in children) {
        count->calls++;
        int child = openat(fd, name.bytes, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) { count->errors++; continue; }
        WQMProbeBulk(child, bufferSize, count, depth + 1);
        close(child);
    }
}

/// The system enumerator with prefetched keys, as the Apps scan measures sizes.
static WQMProbeCount WQMProbeEnumerator(NSString *path)
{
    WQMProbeCount count = {0};
    NSArray<NSURLResourceKey> *keys = @[NSURLIsRegularFileKey, NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey,
                                       NSURLFileSizeKey, NSURLContentModificationDateKey];
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
        enumeratorAtURL:[NSURL fileURLWithPath:path isDirectory:YES] includingPropertiesForKeys:keys options:0
           errorHandler:^BOOL(__unused NSURL *url, __unused NSError *error) { return YES; }];
    for (NSURL *item in enumerator) {
        @autoreleasepool {
            NSDictionary *values = [item resourceValuesForKeys:keys error:nil];
            if (!values) { count.errors++; continue; }
            if ([values[NSURLIsSymbolicLinkKey] boolValue]) count.other++;
            else if ([values[NSURLIsDirectoryKey] boolValue]) count.directories++;
            else if ([values[NSURLIsRegularFileKey] boolValue]) count.files++;
            else count.other++;
        }
    }
    return count;
}

#pragma mark - Experiments

static NSArray<WQMAppModel *> *WQMProbeTargets(NSUInteger limit)
{
    NSMutableArray<WQMAppModel *> *apps = [NSMutableArray new];
    for (WQMAppModel *app in [WQMAppCache load].apps) {
        if (app.accessAvailable && app.identityKnown && app.sizeKnown && app.bundleIdentifier.length) [apps addObject:app];
    }
    [apps sortUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
        return a.dataSize == b.dataSize ? NSOrderedSame : a.dataSize > b.dataSize ? NSOrderedAscending : NSOrderedDescending;
    }];
    return [apps subarrayWithRange:NSMakeRange(0, MIN(limit, apps.count))];
}

/// §8 row 1 and 2: the same tree walked six ways, three rounds, order rotated.
static void WQMProbeWalks(NSArray<WQMAppModel *> *targets)
{
    NSArray<NSString *> *methods = @[@"readdir", @"readdir+fstatat", @"bulk64k", @"bulk256k", @"enumerator", @"catalog"];
    [targets enumerateObjectsUsingBlock:^(WQMAppModel *app, NSUInteger rank, __unused BOOL *stop) {
        WQMPerfNote(@"probe.target rank %lu = %@, %llu bytes", (unsigned long)rank + 1, app.bundleIdentifier, app.dataSize);
        int container = WQMBorrowAppContainer(app);
        if (container < 0) { WQMPerfNote(@"probe.target rank %lu: cannot open", (unsigned long)rank + 1); return; }
        close(container);
        for (NSUInteger round = 0; round < 3; round++) {
            for (NSUInteger step = 0; step < methods.count; step++) {
                NSString *method = methods[(step + round) % methods.count];
                WQMProbeCount count = {0};
                WQM_PERF_BEGIN(t);
                if ([method isEqualToString:@"enumerator"]) {
                    count = WQMProbeEnumerator(app.containerPath);
                } else if ([method isEqualToString:@"catalog"]) {
                    WQMFileCatalog *catalog = [WQMFileCatalog scanRoot:app.containerPath
                                                          cancellation:[WQMFileCatalogCancellation new]];
                    count.files = catalog.files.count;
                    count.other = catalog.skippedEntries;
                    count.errors = catalog.complete ? 0 : 1;
                } else {
                    int fd = WQOpenDirectoryNoLinks(app.containerPath);
                    if (fd < 0) { count.errors++; }
                    else {
                        if ([method hasPrefix:@"readdir"]) WQMProbeReaddir(fd, [method hasSuffix:@"fstatat"], &count, 0);
                        else WQMProbeBulk(fd, [method isEqualToString:@"bulk64k"] ? 64 * 1024 : 256 * 1024, &count, 0);
                        close(fd);
                    }
                }
                WQM_PERF_END(t, @"probe.walk", @"rank %lu round %lu %@: %@", (unsigned long)rank + 1,
                             (unsigned long)round + 1, method, WQMProbeCountText(count));
            }
        }
        wq_grant_release(app.containerPath);
    }];
}

/// §8 row 3: the eight largest apps catalogued one, two and four at a time.
static void WQMProbeConcurrency(NSArray<WQMAppModel *> *targets)
{
    for (NSNumber *widthNumber in @[@1, @2, @4, @1]) {
        long width = widthNumber.longValue;
        __block NSUInteger openFailures = 0, incomplete = 0, files = 0;
        NSObject *lock = [NSObject new];
        dispatch_semaphore_t slots = dispatch_semaphore_create(width);
        dispatch_group_t group = dispatch_group_create();
        WQM_PERF_BEGIN(t);
        for (WQMAppModel *app in targets) {
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                @autoreleasepool {
                    int container = WQMBorrowAppContainer(app);
                    WQMFileCatalog *catalog = nil;
                    if (container >= 0) {
                        catalog = [WQMFileCatalog scanRoot:app.containerPath cancellation:[WQMFileCatalogCancellation new]];
                        close(container);
                    }
                    if (container >= 0) wq_grant_release(app.containerPath);
                    @synchronized (lock) {
                        if (container < 0) openFailures++;
                        else if (!catalog.complete) incomplete++;
                        files += catalog.files.count;
                    }
                }
                dispatch_semaphore_signal(slots);
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        WQM_PERF_END(t, @"probe.concurrency", @"width %ld: %lu apps, %lu files, %lu open failures, %lu incomplete",
                     width, (unsigned long)targets.count, (unsigned long)files, (unsigned long)openFailures,
                     (unsigned long)incomplete);
    }
}

typedef struct {
    struct timespec modified, changed;
    uint32_t gen;
    uint64_t recursiveGen;
    BOOL genKnown, recursiveKnown;
} WQMProbeSignal;

static WQMProbeSignal WQMProbeSignalOf(NSString *path)
{
    WQMProbeSignal signal = {0};
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) {
        signal.modified = st.st_mtimespec;
        signal.changed = st.st_ctimespec;
    }
    struct attrlist request = { .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_GEN_COUNT };
    struct { uint32_t length; attribute_set_t returned; uint32_t gen; } __attribute__((packed)) reply = {0};
    if (getattrlist(path.fileSystemRepresentation, &request, &reply, sizeof(reply),
                    FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED) == 0 && (reply.returned.commonattr & ATTR_CMN_GEN_COUNT)) {
        signal.gen = reply.gen;
        signal.genKnown = YES;
    }
    struct attrlist extended = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_RETURNED_ATTRS,
        .forkattr = ATTR_CMNEXT_RECURSIVE_GENCOUNT };
    struct { uint32_t length; attribute_set_t returned; uint64_t gen; } __attribute__((packed)) recursive = {0};
    if (getattrlist(path.fileSystemRepresentation, &extended, &recursive, sizeof(recursive),
                    FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED) == 0 &&
        (recursive.returned.forkattr & ATTR_CMNEXT_RECURSIVE_GENCOUNT)) {
        signal.recursiveGen = recursive.gen;
        signal.recursiveKnown = YES;
    }
    return signal;
}

static NSString *WQMProbeSignalChange(WQMProbeSignal before, WQMProbeSignal after)
{
    BOOL mtime = before.modified.tv_sec != after.modified.tv_sec || before.modified.tv_nsec != after.modified.tv_nsec;
    BOOL ctime = before.changed.tv_sec != after.changed.tv_sec || before.changed.tv_nsec != after.changed.tv_nsec;
    NSString *gen = !after.genKnown ? @"n/a" : before.gen != after.gen ? @"changed" : @"same";
    NSString *recursive = !after.recursiveKnown ? @"n/a"
        : [NSString stringWithFormat:@"%@ (%llu)", before.recursiveGen != after.recursiveGen ? @"changed" : @"same",
           after.recursiveGen];
    return [NSString stringWithFormat:@"mtime %@ ctime %@ gen %@ recursive %@",
            mtime ? @"changed" : @"same", ctime ? @"changed" : @"same", gen, recursive];
}

/// §8 row 4: which signals of a directory (and a file) change on each kind of edit.
static void WQMProbeSignals(NSArray<WQMAppModel *> *targets)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"probe-signals"];
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager removeItemAtPath:root error:nil];
    [manager createDirectoryAtPath:[root stringByAppendingPathComponent:@"sub"] withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *file = [root stringByAppendingPathComponent:@"file.bin"];
    [[NSData dataWithBytes:"0123456789" length:10] writeToFile:file atomically:NO];
    [NSThread sleepForTimeInterval:0.05];

    NSArray<NSArray *> *edits = @[
        @[@"create file", ^{ [[NSData data] writeToFile:[root stringByAppendingPathComponent:@"new.bin"] atomically:NO]; }],
        @[@"append in place", ^{ int fd = open(file.fileSystemRepresentation, O_WRONLY | O_APPEND); write(fd, "x", 1); close(fd); }],
        @[@"overwrite same size", ^{ int fd = open(file.fileSystemRepresentation, O_WRONLY); pwrite(fd, "Z", 1, 0); close(fd); }],
        @[@"rename file", ^{ rename([root stringByAppendingPathComponent:@"new.bin"].fileSystemRepresentation,
                                    [root stringByAppendingPathComponent:@"renamed.bin"].fileSystemRepresentation); }],
        @[@"delete file", ^{ unlink([root stringByAppendingPathComponent:@"renamed.bin"].fileSystemRepresentation); }],
        @[@"create in subfolder", ^{ [[NSData data] writeToFile:[root stringByAppendingPathComponent:@"sub/deep.bin"] atomically:NO]; }],
        @[@"append in subfolder", ^{ int fd = open([root stringByAppendingPathComponent:@"sub/deep.bin"].fileSystemRepresentation, O_WRONLY | O_APPEND); write(fd, "y", 1); close(fd); }],
    ];
    for (NSArray *edit in edits) {
        WQMProbeSignal directoryBefore = WQMProbeSignalOf(root), fileBefore = WQMProbeSignalOf(file);
        ((dispatch_block_t)edit[1])();
        [NSThread sleepForTimeInterval:0.05];
        WQMProbeSignal directoryAfter = WQMProbeSignalOf(root), fileAfter = WQMProbeSignalOf(file);
        WQMPerfNote(@"probe.signal %@: folder %@ | file %@", edit[0],
               WQMProbeSignalChange(directoryBefore, directoryAfter), WQMProbeSignalChange(fileBefore, fileAfter));
    }
    [manager removeItemAtPath:root error:nil];

    // Whether other apps' container roots and Documents carry a recursive gencount.
    for (WQMAppModel *app in targets) {
        int container = WQMBorrowAppContainer(app);
        if (container < 0) continue;
        close(container);
        for (NSString *part in @[@"", @"Documents", @"Library"]) {
            NSString *path = part.length ? [app.containerPath stringByAppendingPathComponent:part] : app.containerPath;
            WQMProbeSignal signal = WQMProbeSignalOf(path);
            WQMPerfNote(@"probe.recursive %@/%@: gen %@ recursive %@", app.bundleIdentifier, part.length ? part : @".",
                   signal.genKnown ? [NSString stringWithFormat:@"%u", signal.gen] : @"n/a",
                   signal.recursiveKnown ? [NSString stringWithFormat:@"%llu", signal.recursiveGen] : @"n/a");
        }
        wq_grant_release(app.containerPath);
    }
}

/// §8 row 5: one full catalog written in a compact binary form and read back.
static void WQMProbeIndexSize(WQMAppModel *app)
{
    int access = WQMBorrowAppContainer(app);
    if (access < 0) return;
    close(access);
    WQMFileCatalog *catalog = [WQMFileCatalog scanRoot:app.containerPath cancellation:[WQMFileCatalogCancellation new]];
    wq_grant_release(app.containerPath);
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"probe-index.bin"];
    WQM_PERF_BEGIN(writeTimer);
    NSMutableData *data = [NSMutableData dataWithCapacity:catalog.files.count * 96];
    for (WQMFileEntry *entry in catalog.files) {
        NSData *name = [entry.relativePath dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *identity = entry.identity;
        uint16_t length = (uint16_t)MIN(name.length, (NSUInteger)UINT16_MAX);
        uint64_t numbers[6] = { entry.bytes, [identity[@"Inode"] unsignedLongLongValue],
            [identity[@"MTime"] unsignedLongLongValue], [identity[@"MTimeNS"] unsignedLongLongValue],
            [identity[@"CTime"] unsignedLongLongValue], [identity[@"CTimeNS"] unsignedLongLongValue] };
        [data appendBytes:&length length:sizeof(length)];
        [data appendBytes:name.bytes length:length];
        [data appendBytes:numbers length:sizeof(numbers)];
    }
    [data writeToFile:path atomically:YES];
    WQM_PERF_END(writeTimer, @"probe.index", @"write: %lu files, %lu bytes", (unsigned long)catalog.files.count, (unsigned long)data.length);
    WQM_PERF_BEGIN(readTimer);
    NSData *back = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *bytes = back.bytes, *end = bytes + back.length;
    NSUInteger read = 0;
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:catalog.files.count];
    while (bytes + 2 <= end) {
        uint16_t length;
        memcpy(&length, bytes, 2);
        bytes += 2;
        if (bytes + length + 48 > end) break;
        [paths addObject:[[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding] ?: @""];
        bytes += length + 48;
        read++;
    }
    WQM_PERF_END(readTimer, @"probe.index", @"read back: %lu files", (unsigned long)read);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}


/// Which files the system enumerator leaves out: every regular file the bulk
/// listing sees, minus those the enumerator reports, with what is known about
/// each (docs/SCAN_INDEX_PLAN.md §9.6).
static void WQMProbeEnumeratorGap(WQMAppModel *app)
{
    int access = WQMBorrowAppContainer(app);
    if (access < 0) return;
    close(access);
    NSString *root = app.containerPath;
    NSMutableSet<NSString *> *seen = [NSMutableSet new];
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
        enumeratorAtURL:[NSURL fileURLWithPath:root isDirectory:YES]
        includingPropertiesForKeys:@[NSURLIsRegularFileKey] options:0
        errorHandler:^BOOL(NSURL *url, NSError *error) {
            WQMPerfNote(@"probe.gap enumerator error at %@: %@", url.path.lastPathComponent, error.localizedDescription);
            return YES;
        }];
    NSUInteger rootLength = root.stringByResolvingSymlinksInPath.length;
    for (NSURL *item in enumerator) {
        NSNumber *regular = nil;
        [item getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
        if (!regular.boolValue) continue;
        NSString *path = item.path.stringByResolvingSymlinksInPath;
        [seen addObject:path.length > rootLength ? [path substringFromIndex:rootLength + 1] : path];
    }
    NSMutableArray<NSString *> *missing = [NSMutableArray new];
    __block NSUInteger bulkFiles = 0;
    __block void (^walk)(int, NSString *);
    __block __weak void (^weakWalk)(int, NSString *);
    weakWalk = walk = ^(int fd, NSString *relative) {
        NSMutableArray<NSString *> *children = [NSMutableArray new];
        WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
            NSString *name = [[NSString alloc] initWithBytes:entry->name length:entry->nameLength encoding:NSUTF8StringEncoding] ?: @"?";
            NSString *path = relative.length ? [relative stringByAppendingFormat:@"/%@", name] : name;
            if (entry->type == WQBulkTypeDirectory) [children addObject:name];
            else if (entry->type == WQBulkTypeRegular) {
                bulkFiles++;
                if (![seen containsObject:path] && missing.count < 10) {
                    [missing addObject:[NSString stringWithFormat:@"depth %lu, %lld bytes, name length %lu, ends \"%@\"",
                        (unsigned long)[path componentsSeparatedByString:@"/"].count, (long long)entry->size,
                        (unsigned long)entry->nameLength, name.length > 12 ? [name substringFromIndex:name.length - 12] : name]];
                }
            }
            return YES;
        });
        for (NSString *child in children) {
            int sub = openat(fd, child.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (sub < 0) continue;
            weakWalk(sub, relative.length ? [relative stringByAppendingFormat:@"/%@", child] : child);
            close(sub);
        }
    };
    int fd = WQOpenDirectoryNoLinks(root);
    if (fd >= 0) { walk(fd, @""); close(fd); }
    wq_grant_release(root);
    WQMPerfNote(@"probe.gap %@: bulk %lu files, enumerator %lu files", app.bundleIdentifier,
                (unsigned long)bulkFiles, (unsigned long)seen.count);
    for (NSString *line in missing) WQMPerfNote(@"probe.gap missing: %@", line);
}


/// Why a catalog that did not reach its caps is still incomplete: the walk of
/// WQMFileCatalog again, reporting each place where it would give up
/// (docs/SCAN_INDEX_PLAN.md §9.7). Names are not logged, only what kind of
/// entry it was and how deep.
static void WQMProbeIncompleteReasons(NSArray<WQMAppModel *> *apps)
{
    NSUInteger checked = 0, incomplete = 0;
    for (WQMAppModel *app in apps) {
        int access = WQMBorrowAppContainer(app);
        if (access < 0) continue;
        close(access);
        checked++;
        WQMFileCatalog *catalog = [WQMFileCatalog scanRoot:app.containerPath cancellation:[WQMFileCatalogCancellation new]];
        if (catalog.complete || catalog.files.count >= 50000) { wq_grant_release(app.containerPath); continue; }
        incomplete++;
        __block NSUInteger reported = 0;
        void (^report)(NSString *) = ^(NSString *reason) {
            if (reported++ < 8) WQMPerfNote(@"probe.incomplete %@: %@", app.bundleIdentifier, reason);
        };
        __block void (^walk)(int, NSUInteger);
        __block __weak void (^weakWalk)(int, NSUInteger);
        weakWalk = walk = ^(int fd, NSUInteger depth) {
            if (depth > 64) { report(@"deeper than 64 levels"); return; }
            NSMutableArray<NSArray *> *children = [NSMutableArray new];
            int status = WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
                NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->name length:entry->nameLength];
                if (!name) report([NSString stringWithFormat:@"depth %lu: name not convertible (%lu bytes)", (unsigned long)depth, (unsigned long)entry->nameLength]);
                else if (entry->error) report([NSString stringWithFormat:@"depth %lu: entry error %u (%s)", (unsigned long)depth, entry->error, strerror((int)entry->error)]);
                else if (entry->type == WQBulkTypeDirectory)
                    [children addObject:@[[NSData dataWithBytes:entry->name length:entry->nameLength], @(entry->device), @(entry->inode)]];
                return YES;
            });
            if (status != 0) report([NSString stringWithFormat:@"depth %lu: listing failed, errno %d (%s)", (unsigned long)depth, errno, strerror(errno)]);
            for (NSArray *child in children) {
                NSMutableData *cName = [child[0] mutableCopy];
                [cName appendBytes:"" length:1];
                int sub = openat(fd, cName.bytes, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                if (sub < 0) { report([NSString stringWithFormat:@"depth %lu: cannot open a folder, errno %d (%s)", (unsigned long)depth + 1, errno, strerror(errno)]); continue; }
                struct stat opened;
                if (fstat(sub, &opened) != 0 || opened.st_dev != (dev_t)[child[1] intValue] || (uint64_t)opened.st_ino != [child[2] unsignedLongLongValue]) {
                    report([NSString stringWithFormat:@"depth %lu: folder identity differs (listed dev %d ino %llu, opened dev %d ino %llu)",
                            (unsigned long)depth + 1, [child[1] intValue], [child[2] unsignedLongLongValue], opened.st_dev, (unsigned long long)opened.st_ino]);
                    close(sub);
                    continue;
                }
                weakWalk(sub, depth + 1);
                close(sub);
            }
        };
        int fd = WQOpenDirectoryNoLinks(app.containerPath);
        if (fd >= 0) { walk(fd, 0); close(fd); } else report(@"cannot open the container root");
        WQMPerfNote(@"probe.incomplete %@: %lu files, %lu skipped, %lu reasons", app.bundleIdentifier,
                    (unsigned long)catalog.files.count, (unsigned long)catalog.skippedEntries, (unsigned long)reported);
        wq_grant_release(app.containerPath);
    }
    WQMPerfNote(@"probe.incomplete checked %lu apps, %lu incomplete below the caps", (unsigned long)checked, (unsigned long)incomplete);
}

void WQMPerfProbeRunIfRequested(void)
{
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *marker = [documents stringByAppendingPathComponent:@"run-probe"];
    if (![NSFileManager.defaultManager fileExistsAtPath:marker]) return;
    // Removed first: a crash inside an experiment must not make every launch repeat it.
    [NSFileManager.defaultManager removeItemAtPath:marker error:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(t);
        WQMPerfNote(@"probe.start");
        NSArray<WQMAppModel *> *walkTargets = WQMProbeTargets(3);
        WQMProbeSignals(walkTargets);
        WQMProbeWalks(walkTargets);
        WQMProbeConcurrency(WQMProbeTargets(8));
        if (walkTargets.count) WQMProbeIndexSize(walkTargets.firstObject);
        for (WQMAppModel *app in walkTargets) WQMProbeEnumeratorGap(app);
        WQMProbeIncompleteReasons(WQMProbeTargets(NSUIntegerMax));
        WQM_PERF_END(t, @"probe.done", @"all experiments finished");
    });
}

#endif
