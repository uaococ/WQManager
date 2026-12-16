#import "WQMDirectorySnapshot.h"
#import "WQMFileCatalog.h"
#import "WQAppsSupport.h"

static NSUInteger gWQMFileEntryLimit = 8000;
static NSUInteger gWQMDirectoryEntryLimit = 3000;
static NSUInteger gWQMSnapshotsPerApp = 6;
static NSUInteger gWQMStoredApps = 10;
static NSString *gWQMStoreDirectoryOverride = nil;

static NSString * const WQMSnapshotVersion = @"Version";
static const NSInteger WQMSnapshotVersionValue = 1;

@implementation WQMDirectorySnapshot

+ (instancetype)captureRoot:(NSString *)root
           bundleIdentifier:(NSString *)bundleIdentifier
            containerDevice:(unsigned long long)device
             containerInode:(unsigned long long)inode
               cancellation:(WQMFileCatalogCancellation *)cancellation
{
    WQMFileCatalog *catalog = [WQMFileCatalog scanRoot:root cancellation:cancellation];
    if (cancellation.isCancelled) {
        return nil;
    }
    WQMDirectorySnapshot *snapshot = [WQMDirectorySnapshot new];
    snapshot.bundleIdentifier = bundleIdentifier;
    snapshot.capturedAt = [NSDate date];
    snapshot.containerDevice = device;
    snapshot.containerInode = inode;
    snapshot.complete = catalog.complete;
    snapshot.fileCount = catalog.files.count;

    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *aggregates = [NSMutableDictionary dictionary];
    unsigned long long total = 0;
    for (WQMFileEntry *entry in catalog.files) {
        if (cancellation.isCancelled) return nil;
        total += entry.bytes;
        NSString *parent = entry.relativePath.stringByDeletingLastPathComponent;
        while (YES) {
            NSMutableArray<NSNumber *> *row = aggregates[parent];
            if (row == nil) {
                row = [NSMutableArray arrayWithObjects:@0, @0, nil];
                aggregates[parent] = row;
            }
            row[0] = @(row[0].unsignedLongLongValue + entry.bytes);
            row[1] = @(row[1].unsignedIntegerValue + 1);
            if (parent.length == 0) {
                break;
            }
            parent = parent.stringByDeletingLastPathComponent;
        }
    }
    snapshot.totalBytes = total;
    snapshot.directoryCount = aggregates.count;

    NSArray<NSString *> *paths = [aggregates.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        unsigned long long left = aggregates[a][0].unsignedLongLongValue;
        unsigned long long right = aggregates[b][0].unsignedLongLongValue;
        if (left != right) {
            return left > right ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a compare:b];
    }];
    NSUInteger directoryLimit = MAX((NSUInteger)1, gWQMDirectoryEntryLimit);
    snapshot.truncatedDirectories = paths.count > directoryLimit;
    if (snapshot.truncatedDirectories) {
        paths = [paths subarrayWithRange:NSMakeRange(0, directoryLimit)];
    }
    NSMutableArray<NSArray *> *directoryRows = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *path in paths) {
        NSArray<NSNumber *> *row = aggregates[path];
        [directoryRows addObject:@[path, row[0], row[1]]];
    }
    snapshot.directories = directoryRows;

    NSUInteger fileLimit = MAX((NSUInteger)1, gWQMFileEntryLimit);
    snapshot.truncatedFiles = catalog.files.count > fileLimit;
    NSArray<WQMFileEntry *> *keptFiles = snapshot.truncatedFiles
        ? [catalog.files subarrayWithRange:NSMakeRange(0, fileLimit)]
        : catalog.files;
    NSMutableArray<NSArray *> *fileRows = [NSMutableArray arrayWithCapacity:keptFiles.count];
    for (WQMFileEntry *entry in keptFiles) {
        [fileRows addObject:@[entry.relativePath, @(entry.bytes),
                              entry.modifiedAt ?: [NSDate dateWithTimeIntervalSince1970:0]]];
    }
    snapshot.files = fileRows;
    return snapshot;
}

+ (void)setEntryLimitsForTesting:(NSUInteger)files directories:(NSUInteger)directories
{
    gWQMFileEntryLimit = MAX((NSUInteger)1, files);
    gWQMDirectoryEntryLimit = MAX((NSUInteger)1, directories);
}

+ (void)resetEntryLimits
{
    gWQMFileEntryLimit = 8000;
    gWQMDirectoryEntryLimit = 3000;
}

+ (NSDictionary<NSString *, NSArray *> *)mapForDirectories:(NSArray<NSArray *> *)rows
{
    NSMutableDictionary<NSString *, NSArray *> *map = [NSMutableDictionary dictionaryWithCapacity:rows.count];
    for (NSArray *row in rows) {
        if (![row isKindOfClass:[NSArray class]] || row.count < 3) {
            continue;
        }
        NSString *path = [row[0] isKindOfClass:[NSString class]] ? row[0] : nil;
        NSNumber *bytes = [row[1] isKindOfClass:[NSNumber class]] ? row[1] : nil;
        NSNumber *files = [row[2] isKindOfClass:[NSNumber class]] ? row[2] : nil;
        if (path == nil || bytes == nil || files == nil) {
            continue;
        }
        map[path] = @[bytes, files];
    }
    return map;
}

+ (NSDictionary<NSString *, NSArray *> *)mapForFiles:(NSArray<NSArray *> *)rows
{
    NSMutableDictionary<NSString *, NSArray *> *map = [NSMutableDictionary dictionaryWithCapacity:rows.count];
    for (NSArray *row in rows) {
        if (![row isKindOfClass:[NSArray class]] || row.count < 3) {
            continue;
        }
        NSString *path = [row[0] isKindOfClass:[NSString class]] ? row[0] : nil;
        NSNumber *bytes = [row[1] isKindOfClass:[NSNumber class]] ? row[1] : nil;
        if (path == nil || bytes == nil) {
            continue;
        }
        NSDate *modified = [row[2] isKindOfClass:[NSDate class]] ? row[2] : nil;
        map[path] = @[bytes, modified ?: [NSDate dateWithTimeIntervalSince1970:0]];
    }
    return map;
}

+ (long long)signedDeltaFrom:(unsigned long long)before to:(unsigned long long)after
{
    return after >= before ? (long long)(after - before) : -(long long)(before - after);
}

+ (nullable NSDictionary<NSString *, id> *)compareOlder:(WQMDirectorySnapshot *)older
                                                   newer:(WQMDirectorySnapshot *)newer
{
    if (!older.isComplete || !newer.isComplete) {
        return nil;
    }
    if (older.containerDevice == 0 || older.containerInode == 0) {
        return nil;
    }
    if (older.containerDevice != newer.containerDevice || older.containerInode != newer.containerInode) {
        return nil;
    }
    if (![older.bundleIdentifier isEqual:newer.bundleIdentifier]) {
        return nil;
    }
    NSDictionary<NSString *, NSArray *> *beforeDirectories = [self mapForDirectories:older.directories];
    NSDictionary<NSString *, NSArray *> *afterDirectories = [self mapForDirectories:newer.directories];
    NSMutableSet<NSString *> *allPaths = [NSMutableSet setWithArray:beforeDirectories.allKeys];
    [allPaths addObjectsFromArray:afterDirectories.allKeys];

    NSMutableArray<NSDictionary *> *changes = [NSMutableArray array];
    for (NSString *path in allPaths) {
        NSArray *beforeRow = beforeDirectories[path];
        NSArray *afterRow = afterDirectories[path];
        if ((!beforeRow && older.truncatedDirectories) || (!afterRow && newer.truncatedDirectories)) continue;
        unsigned long long before = [beforeRow[0] unsignedLongLongValue];
        unsigned long long after = [afterRow[0] unsignedLongLongValue];
        NSUInteger filesBefore = [beforeRow[1] unsignedIntegerValue];
        NSUInteger filesAfter = [afterRow[1] unsignedIntegerValue];
        long long delta = [self signedDeltaFrom:before to:after];
        if (delta == 0 && filesBefore == filesAfter) {
            continue;
        }
        [changes addObject:@{
            @"Path": path,
            @"Before": @(before),
            @"After": @(after),
            @"Delta": @(delta),
            @"FilesBefore": @(filesBefore),
            @"FilesAfter": @(filesAfter),
            @"ExistsAfter": @(afterRow != nil),
        }];
    }
    [changes sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long left = [a[@"Delta"] longLongValue];
        long long right = [b[@"Delta"] longLongValue];
        unsigned long long magnitudeLeft = left < 0 ? (unsigned long long)(-left) : (unsigned long long)left;
        unsigned long long magnitudeRight = right < 0 ? (unsigned long long)(-right) : (unsigned long long)right;
        if (magnitudeLeft != magnitudeRight) {
            return magnitudeLeft > magnitudeRight ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a[@"Path"] compare:b[@"Path"]];
    }];
    NSUInteger directoryChangeCount = changes.count;
    if (changes.count > 500) {
        changes = [[changes subarrayWithRange:NSMakeRange(0, 500)] mutableCopy];
    }

    NSMutableDictionary<NSString *, id> *result = [NSMutableDictionary dictionary];
    result[@"TotalBefore"] = @(older.totalBytes);
    result[@"TotalAfter"] = @(newer.totalBytes);
    result[@"TotalDelta"] = @([self signedDeltaFrom:older.totalBytes to:newer.totalBytes]);
    result[@"DirectoryChangeCount"] = @(directoryChangeCount);
    result[@"Directories"] = changes;
    result[@"DirectoriesComplete"] = @(!older.truncatedDirectories && !newer.truncatedDirectories);
    result[@"FilesComplete"] = @(!older.truncatedFiles && !newer.truncatedFiles);
    result[@"FileChangeNote"] = older.truncatedFiles || newer.truncatedFiles
        ? @"truncated" : @"complete";

    if (!older.truncatedFiles && !newer.truncatedFiles) {
        NSDictionary<NSString *, NSArray *> *beforeFiles = [self mapForFiles:older.files];
        NSDictionary<NSString *, NSArray *> *afterFiles = [self mapForFiles:newer.files];
        NSMutableArray<NSDictionary *> *added = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *removed = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *resized = [NSMutableArray array];
        NSMutableSet<NSString *> *paths = [NSMutableSet setWithArray:beforeFiles.allKeys];
        [paths addObjectsFromArray:afterFiles.allKeys];
        for (NSString *path in paths) {
            NSArray *beforeRow = beforeFiles[path];
            NSArray *afterRow = afterFiles[path];
            unsigned long long before = [beforeRow[0] unsignedLongLongValue];
            unsigned long long after = [afterRow[0] unsignedLongLongValue];
            if (beforeRow == nil) {
                [added addObject:@{@"Path": path, @"Before": @0, @"After": @(after)}];
            } else if (afterRow == nil) {
                [removed addObject:@{@"Path": path, @"Before": @(before), @"After": @0}];
            } else if (before != after) {
                [resized addObject:@{@"Path": path, @"Before": @(before), @"After": @(after)}];
            }
        }
        NSComparator byMagnitude = ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            unsigned long long left = [a[@"After"] unsignedLongLongValue] + [a[@"Before"] unsignedLongLongValue];
            unsigned long long right = [b[@"After"] unsignedLongLongValue] + [b[@"Before"] unsignedLongLongValue];
            if (left != right) {
                return left > right ? NSOrderedAscending : NSOrderedDescending;
            }
            return [a[@"Path"] compare:b[@"Path"]];
        };
        [added sortUsingComparator:byMagnitude];
        [removed sortUsingComparator:byMagnitude];
        [resized sortUsingComparator:byMagnitude];
        result[@"AddedCount"] = @(added.count);
        result[@"RemovedCount"] = @(removed.count);
        result[@"ResizedCount"] = @(resized.count);
        result[@"Added"] = added.count > 200 ? [added subarrayWithRange:NSMakeRange(0, 200)] : added;
        result[@"Removed"] = removed.count > 200 ? [removed subarrayWithRange:NSMakeRange(0, 200)] : removed;
        result[@"Resized"] = resized.count > 200 ? [resized subarrayWithRange:NSMakeRange(0, 200)] : resized;
    }
    return result;
}

@end

@implementation WQMDirectorySnapshotStore

+ (NSString *)storeDirectory
{
    if (gWQMStoreDirectoryOverride.length > 0) {
        return gWQMStoreDirectoryOverride;
    }
#if DEBUG
    NSDictionary<NSString *, NSString *> *environment = NSProcessInfo.processInfo.environment;
    if ([environment[@"WQM_UI_FIXTURES"] boolValue]) {
        NSUUID *runID = [[NSUUID alloc] initWithUUIDString:environment[@"WQM_UI_DIRECTORY_RUN"] ?: @""];
        if (runID) {
            return [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [@"WQMDirectorySnapshotUITests" stringByAppendingPathComponent:runID.UUIDString]];
        }
    }
#endif
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                                    NSUserDomainMask, YES);
    NSString *base = paths.firstObject ?: NSTemporaryDirectory();
    return [base stringByAppendingPathComponent:@"WQManager/DirectorySnapshots"];
}

+ (NSString *)fileNameForBundleIdentifier:(NSString *)bundleIdentifier
{
    NSMutableString *name = [NSMutableString stringWithCapacity:bundleIdentifier.length];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    for (NSUInteger index = 0; index < bundleIdentifier.length && name.length < 120; index++) {
        unichar character = [bundleIdentifier characterAtIndex:index];
        [name appendString:[allowed characterIsMember:character] ? [NSString stringWithCharacters:&character length:1] : @"_"];
    }
    if (name.length == 0) {
        return @"app.plist";
    }
    return [name stringByAppendingPathExtension:@"plist"];
}

+ (NSString *)filePathForBundleIdentifier:(NSString *)bundleIdentifier
{
    return [[self storeDirectory] stringByAppendingPathComponent:
            [self fileNameForBundleIdentifier:bundleIdentifier]];
}

+ (NSDictionary<NSString *, id> *)dictionaryForSnapshot:(WQMDirectorySnapshot *)snapshot
{
    return @{
        WQMSnapshotVersion: @(WQMSnapshotVersionValue),
        @"BundleIdentifier": snapshot.bundleIdentifier,
        @"CapturedAt": snapshot.capturedAt,
        @"ContainerDevice": @(snapshot.containerDevice),
        @"ContainerInode": @(snapshot.containerInode),
        @"TotalBytes": @(snapshot.totalBytes),
        @"FileCount": @(snapshot.fileCount),
        @"DirectoryCount": @(snapshot.directoryCount),
        @"Complete": @(snapshot.isComplete),
        @"TruncatedFiles": @(snapshot.truncatedFiles),
        @"TruncatedDirectories": @(snapshot.truncatedDirectories),
        @"Directories": snapshot.directories,
        @"Files": snapshot.files,
    };
}

+ (nullable WQMDirectorySnapshot *)snapshotFromDictionary:(id)object
{
    if (![object isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dictionary = object;
    if (!WQAppsSupportIsInteger(dictionary[WQMSnapshotVersion])
        || [dictionary[WQMSnapshotVersion] integerValue] != WQMSnapshotVersionValue) {
        return nil;
    }
    NSString *bundleIdentifier = dictionary[@"BundleIdentifier"];
    NSDate *capturedAt = dictionary[@"CapturedAt"];
    NSArray *directories = dictionary[@"Directories"];
    NSArray *files = dictionary[@"Files"];
    if (![bundleIdentifier isKindOfClass:[NSString class]] || bundleIdentifier.length == 0
        || ![capturedAt isKindOfClass:[NSDate class]]
        || ![directories isKindOfClass:[NSArray class]]
        || ![files isKindOfClass:[NSArray class]]) {
        return nil;
    }
    for (NSString *key in @[@"ContainerDevice", @"ContainerInode", @"TotalBytes", @"FileCount", @"DirectoryCount"]) {
        if (!WQAppsSupportIsInteger(dictionary[key]) || [dictionary[key] compare:@0] == NSOrderedAscending) return nil;
    }
    for (NSString *key in @[@"Complete", @"TruncatedFiles", @"TruncatedDirectories"]) {
        if (!WQAppsSupportIsBool(dictionary[key])) return nil;
    }
    if (![dictionary[@"Complete"] boolValue] || ![dictionary[@"ContainerDevice"] unsignedLongLongValue] ||
        ![dictionary[@"ContainerInode"] unsignedLongLongValue]) return nil;
    WQMDirectorySnapshot *snapshot = [WQMDirectorySnapshot new];
    snapshot.bundleIdentifier = bundleIdentifier;
    snapshot.capturedAt = capturedAt;
    snapshot.containerDevice = [dictionary[@"ContainerDevice"] unsignedLongLongValue];
    snapshot.containerInode = [dictionary[@"ContainerInode"] unsignedLongLongValue];
    snapshot.totalBytes = [dictionary[@"TotalBytes"] unsignedLongLongValue];
    snapshot.fileCount = [dictionary[@"FileCount"] unsignedIntegerValue];
    snapshot.directoryCount = [dictionary[@"DirectoryCount"] unsignedIntegerValue];
    snapshot.complete = [dictionary[@"Complete"] boolValue];
    snapshot.truncatedFiles = [dictionary[@"TruncatedFiles"] boolValue];
    snapshot.truncatedDirectories = [dictionary[@"TruncatedDirectories"] boolValue];
    snapshot.directories = directories;
    snapshot.files = files;
    return snapshot;
}

+ (BOOL)saveSnapshot:(WQMDirectorySnapshot *)snapshot
{
    if (snapshot.bundleIdentifier.length == 0 || !snapshot.isComplete || !snapshot.containerDevice || !snapshot.containerInode) {
        return NO;
    }
    // Serialize the whole read-modify-write and pruning sequence across captures.
    @synchronized (self) {
        NSString *directory = [self storeDirectory];
        NSError *error = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&error]) {
            return NO;
        }
        NSMutableArray<WQMDirectorySnapshot *> *existing =
            [[self snapshotsForBundleIdentifier:snapshot.bundleIdentifier] mutableCopy];
        [existing addObject:snapshot];
        [existing sortUsingComparator:^NSComparisonResult(WQMDirectorySnapshot *a, WQMDirectorySnapshot *b) {
            return [a.capturedAt compare:b.capturedAt];
        }];
        NSUInteger limit = MAX((NSUInteger)1, gWQMSnapshotsPerApp);
        while (existing.count > limit) {
            [existing removeObjectAtIndex:0];
        }
        NSMutableArray<NSDictionary *> *encoded = [NSMutableArray arrayWithCapacity:existing.count];
        for (WQMDirectorySnapshot *item in existing) {
            [encoded addObject:[self dictionaryForSnapshot:item]];
        }
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:encoded
                                                                  format:NSPropertyListBinaryFormat_v1_0
                                                                 options:0
                                                                   error:&error];
        if (data == nil) {
            return NO;
        }
        NSString *path = [self filePathForBundleIdentifier:snapshot.bundleIdentifier];
        if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
            return NO;
        }
        [self pruneStoredAppsKeeping:gWQMStoredApps excluding:path];
        return YES;
    }
}

+ (void)pruneStoredAppsKeeping:(NSUInteger)maximum excluding:(NSString *)currentPath
{
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *directory = [self storeDirectory];
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:directory error:NULL];
    NSMutableArray<NSString *> *plists = [NSMutableArray array];
    for (NSString *name in names) {
        if ([[name pathExtension] isEqualToString:@"plist"] && ![name hasPrefix:@"."]) {
            [plists addObject:[directory stringByAppendingPathComponent:name]];
        }
    }
    NSUInteger limit = MAX((NSUInteger)1, maximum);
    if (plists.count <= limit) {
        return;
    }
    [plists sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDate *left = [manager attributesOfItemAtPath:a error:NULL][NSFileModificationDate];
        NSDate *right = [manager attributesOfItemAtPath:b error:NULL][NSFileModificationDate];
        return [(left ?: [NSDate distantPast]) compare:(right ?: [NSDate distantPast])];
    }];
    NSUInteger remaining = plists.count;
    for (NSString *path in plists) {
        if (remaining <= limit) {
            break;
        }
        if ([path isEqualToString:currentPath]) {
            continue;
        }
        if ([manager removeItemAtPath:path error:NULL]) {
            remaining--;
        }
    }
}

+ (NSArray<WQMDirectorySnapshot *> *)snapshotsForBundleIdentifier:(NSString *)bundleIdentifier
{
    if (bundleIdentifier.length == 0) {
        return @[];
    }
    NSData *data = [NSData dataWithContentsOfFile:[self filePathForBundleIdentifier:bundleIdentifier]
                                          options:0
                                            error:NULL];
    if (data == nil) {
        return @[];
    }
    id propertyList = [NSPropertyListSerialization propertyListWithData:data
                                                               options:NSPropertyListImmutable
                                                                format:NULL
                                                                 error:NULL];
    if (![propertyList isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<WQMDirectorySnapshot *> *snapshots = [NSMutableArray array];
    for (id object in (NSArray *)propertyList) {
        WQMDirectorySnapshot *snapshot = [self snapshotFromDictionary:object];
        if ([snapshot.bundleIdentifier isEqualToString:bundleIdentifier]) {
            [snapshots addObject:snapshot];
        }
    }
    [snapshots sortUsingComparator:^NSComparisonResult(WQMDirectorySnapshot *a, WQMDirectorySnapshot *b) {
        return [a.capturedAt compare:b.capturedAt];
    }];
    return snapshots;
}

+ (WQMDirectorySnapshot *)latestForBundleIdentifier:(NSString *)bundleIdentifier
{
    return [self snapshotsForBundleIdentifier:bundleIdentifier].lastObject;
}

+ (void)removeSnapshotsForBundleIdentifier:(NSString *)bundleIdentifier
{
    if (bundleIdentifier.length == 0) {
        return;
    }
    @synchronized (self) {
        [[NSFileManager defaultManager] removeItemAtPath:[self filePathForBundleIdentifier:bundleIdentifier]
                                                  error:NULL];
    }
}

+ (void)setStorageDirectoryForTesting:(NSString *)directory
{
    gWQMStoreDirectoryOverride = [directory copy];
}

+ (void)setLimitsForTesting:(NSUInteger)snapshotsPerApp maxApps:(NSUInteger)maxApps
{
    gWQMSnapshotsPerApp = MAX((NSUInteger)1, snapshotsPerApp);
    gWQMStoredApps = MAX((NSUInteger)1, maxApps);
}

+ (void)resetLimits
{
    gWQMSnapshotsPerApp = 6;
    gWQMStoredApps = 10;
    gWQMStoreDirectoryOverride = nil;
}

@end
