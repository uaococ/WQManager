#import "WQMCommonPathsStore.h"
#import "WQAccess.h"

static NSString *const kWQMRecentPathsKey = @"WQMCommonPathRecentInputs";
static NSString *const kWQMPresetCheckCacheKey = @"WQMCommonPathPresetCheckCache";

@implementation WQMCommonPathsStore

#pragma mark - Recent inputs

+ (NSArray<NSString *> *)recentPaths
{
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:kWQMRecentPathsKey];
    return saved ?: @[];
}

+ (void)addRecentPath:(NSString *)path
{
    NSString *normalized = [self normalizedInputPath:path];
    if (!normalized.length) return;
    NSMutableArray *recent = [[self recentPaths] mutableCopy];
    [recent removeObject:normalized];
    [recent insertObject:normalized atIndex:0];
    while (recent.count > 10) [recent removeLastObject];
    [NSUserDefaults.standardUserDefaults setObject:recent forKey:kWQMRecentPathsKey];
}

+ (void)removeRecentPath:(NSString *)path
{
    NSMutableArray *recent = [[self recentPaths] mutableCopy];
    [recent removeObject:path];
    [NSUserDefaults.standardUserDefaults setObject:recent forKey:kWQMRecentPathsKey];
}

+ (void)clearRecentPaths
{
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQMRecentPathsKey];
}

#pragma mark - Preset check cache

+ (NSDictionary<NSString *, id> *)cachedPresetCheck
{
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:kWQMPresetCheckCacheKey];
    if (![saved[@"visiblePaths"] isKindOfClass:NSArray.class]) return nil;
    return saved;
}

+ (void)saveCachedPresetCheckWithVisiblePaths:(NSArray<NSString *> *)visiblePaths
                                  myPhonePath:(NSString *)myPhonePath
{
    [NSUserDefaults.standardUserDefaults setObject:@{
        @"visiblePaths": visiblePaths ?: @[],
        @"myPhonePath": myPhonePath ?: @"",
    } forKey:kWQMPresetCheckCacheKey];
}

+ (void)clearPresetCheckCache
{
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQMPresetCheckCacheKey];
}

#pragma mark - Path helpers

+ (NSString *)normalizedInputPath:(NSString *)raw
{
    NSString *path = [raw stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![path hasPrefix:@"/"]) return nil;
    path = path.stringByStandardizingPath;
    if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
    while (path.length > 1 && [path hasSuffix:@"/"])
        path = [path substringToIndex:path.length - 1];
    return path;
}

+ (NSString *)caseCorrectedPath:(NSString *)raw
{
    NSString *path = [self normalizedInputPath:raw];
    if (!path.length) return nil;
    NSArray<NSString *> *components = path.pathComponents;
    // components[0] is "/". The system prefix levels have one known
    // on-disk spelling; listing their parents is often not permitted
    // (e.g. /private/var/mobile itself), so canonicalise those levels
    // by position instead of by listing. media -> Media is the case
    // that broke suggestions: the grant/token prefix check compares
    // path text, so a lowercase parent read nothing.
    static NSDictionary<NSNumber *, NSDictionary<NSString *, NSString *> *> *prefixLevels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        prefixLevels = @{
            @1: @{@"private": @"private"},
            @2: @{@"var": @"var"},
            @3: @{@"mobile": @"mobile", @"containers": @"containers"},
            @4: @{@"containers": @"Containers", @"shared": @"Shared",
                  @"media": @"Media", @"library": @"Library"},
            @5: @{@"data": @"Data", @"shared": @"Shared",
                  @"systemgroup": @"SystemGroup"},
            @6: @{@"application": @"Application", @"appgroup": @"AppGroup",
                  @"systemgroup": @"SystemGroup"},
        };
    });
    NSMutableArray<NSString *> *corrected = [NSMutableArray arrayWithObject:@"/"];
    NSUInteger index = 1;
    for (; index < components.count; index++) {
        NSString *canonical = prefixLevels[@(index)][components[index].lowercaseString];
        if (!canonical) break;
        [corrected addObject:canonical];
    }
    // Remaining levels: list the corrected parent and match the typed
    // component case-insensitively, so the result carries the actual
    // on-disk spelling (UUIDs, Documents, DCIM, …). A parent that
    // cannot be listed keeps the typed component; later levels still
    // get their own listing attempt.
    NSString *current = [NSString pathWithComponents:corrected];
    for (; index < components.count; index++) {
        NSString *typed = components[index];
        BOOL borrowed = wq_grant_acquire(current);
        NSArray<NSString *> *names = borrowed ? [NSFileManager.defaultManager
            contentsOfDirectoryAtPath:current error:nil] : nil;
        if (borrowed) wq_grant_release(current);
        NSString *actual = typed;
        for (NSString *name in names) {
            if ([name isEqualToString:typed]) { actual = name; break; }
            if ([name caseInsensitiveCompare:typed] == NSOrderedSame) actual = name;
        }
        current = [current stringByAppendingPathComponent:actual];
    }
    return current;
}

+ (NSString *)groupContainerPathForIdentifier:(NSString *)identifier
{
    if (!identifier.length) return nil;
    NSDictionary<NSString *, NSString *> *map = wq_app_group_container_map();
    for (NSString *path in map) {
        if ([map[path] isEqualToString:identifier])
            return [self normalizedInputPath:path];
    }
    // 映射表没覆盖到的（SystemGroup 不在表内、或查询不可用）：
    // 枚举两个共享容器根目录，逐个读标识符比对。
    for (NSString *root in @[@"/private/var/mobile/Containers/Shared/AppGroup",
                             @"/private/var/containers/Shared/SystemGroup"]) {
        BOOL borrowed = wq_grant_acquire(root);
        if (!borrowed) continue;
        NSArray<NSString *> *names = [NSFileManager.defaultManager
            contentsOfDirectoryAtPath:root error:nil];
        for (NSString *name in names) {
            NSString *candidate = [root stringByAppendingPathComponent:name];
            if ([wq_container_label(candidate) isEqualToString:identifier]) {
                wq_grant_release(root);
                return candidate;
            }
        }
        wq_grant_release(root);
    }
    return nil;
}

@end
