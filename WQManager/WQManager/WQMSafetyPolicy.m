#import "WQMSafetyPolicy.h"
#import "WQMLanguageManager.h"

#import <limits.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *WQMNormalizeVarPath(NSString *path)
{
    NSString *normalized = path.stringByStandardizingPath;
    if ([normalized isEqualToString:@"/var"] || [normalized hasPrefix:@"/var/"]) {
        normalized = [@"/private" stringByAppendingString:normalized];
    }
    return normalized;
}

static BOOL WQMPathHasComponentPrefix(NSString *path, NSString *prefix)
{
    if ([path isEqualToString:prefix]) return YES;
    return [path hasPrefix:[prefix stringByAppendingString:@"/"]];
}

NSString *WQMResolvedPathForSafetyCheck(NSString *path)
{
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) return path;
    // Walk component by component, on the path as written: standardising
    // first would collapse "link/.." textually across the link, and the
    // /var alias is itself a symlink the walk resolves like any other. A symlink restarts the walk with its
    // target spliced in front of what is left; anything that cannot be
    // stat'ed (missing tail, no permission) is appended as written, with
    // ".." folded against the resolved prefix only.
    NSMutableArray<NSString *> *pending =
        [[path componentsSeparatedByString:@"/"] mutableCopy];
    NSMutableArray<NSString *> *resolved = [NSMutableArray new];
    NSUInteger links = 0;
    while (pending.count) {
        NSString *component = pending.firstObject;
        [pending removeObjectAtIndex:0];
        if (!component.length || [component isEqualToString:@"."]) continue;
        if ([component isEqualToString:@".."]) {
            if (resolved.count) [resolved removeLastObject];
            continue;
        }
        [resolved addObject:component];
        NSString *soFar = [@"/" stringByAppendingString:
                           [resolved componentsJoinedByString:@"/"]];
        struct stat st;
        if (lstat(soFar.fileSystemRepresentation, &st) != 0 ||
            !S_ISLNK(st.st_mode)) {
            continue;
        }
        char target[PATH_MAX];
        ssize_t length = readlink(soFar.fileSystemRepresentation,
                                  target, sizeof(target) - 1);
        if (length <= 0 || ++links > 40) {
            // An unreadable or looping link stays as written; the textual
            // check still applies to it, and opening it will fail anyway.
            continue;
        }
        target[length] = '\0';
        NSString *destination = [NSString stringWithUTF8String:target];
        if (!destination.length) continue;
        [resolved removeLastObject];
        if (destination.isAbsolutePath) [resolved removeAllObjects];
        NSMutableArray<NSString *> *spliced =
            [[destination componentsSeparatedByString:@"/"] mutableCopy];
        [spliced addObjectsFromArray:pending];
        pending = spliced;
    }
    return [@"/" stringByAppendingString:[resolved componentsJoinedByString:@"/"]];
}

@implementation WQMSafetyPolicy

+ (NSArray<NSString *> *)allowedCleanupRelativePaths
{
    return @[@"Library/Caches", @"tmp"];
}

+ (NSArray<NSString *> *)protectedAbsolutePaths
{
    return @[
        @"/var/db",
        @"/private/var/db",
        @"/var/MobileAsset",
        @"/private/var/MobileAsset",
        @"/var/db/uuidtext",
        @"/private/var/db/uuidtext",
        @"/var/mobile/Library/Caches",
        @"/private/var/mobile/Library/Caches",
        @"/var/mobile/Library/Safari",
        @"/private/var/mobile/Library/Safari",
        @"/private/var/containers/Data/System",
        @"/private/var/containers/Shared/SystemGroup",
        @"/private/var/mobile/Containers/Data/InternalDaemon",
    ];
}

+ (BOOL)isProtectedSystemPath:(NSString *)path
{
    NSString *normalized = WQMNormalizeVarPath(path);
    if (!normalized.isAbsolutePath || normalized.length == 0 || [normalized isEqualToString:@"/"]) {
        return YES;
    }
    // Text first (the historical rule, unchanged), then the same test on
    // the symlink-resolved path: a link inside an allowed container that
    // points into a protected folder is protected too. The union only
    // ever adds protection; the protected list itself is unchanged.
    NSString *resolved = WQMResolvedPathForSafetyCheck(path);
    for (NSString *protectedPath in self.protectedAbsolutePaths) {
        NSString *prefix = WQMNormalizeVarPath(protectedPath);
        if (WQMPathHasComponentPrefix(normalized, prefix) ||
            (resolved.length && WQMPathHasComponentPrefix(resolved, prefix))) {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)isAllowedCleanupPath:(NSString *)targetPath
          inAppDataContainer:(NSString *)containerPath
                       reason:(NSString *_Nullable *_Nullable)reason
{
    NSString *target = WQMNormalizeVarPath(targetPath);
    NSString *container = WQMNormalizeVarPath(containerPath);

    if (!target.isAbsolutePath || !container.isAbsolutePath) {
        if (reason) *reason = WQML(@"SAFETY_ERROR_ABSOLUTE_PATH", @"目标或容器路径不是绝对路径");
        return NO;
    }
    if ([container isEqualToString:@"/"] || container.length == 0) {
        if (reason) *reason = WQML(@"SAFETY_ERROR_CONTAINER_BROAD", @"容器路径过于宽泛");
        return NO;
    }
    // The paths as written, so the symlink-resolved half of the check
    // sees the links; the whitelist comparison below stays textual, as
    // the cache-swap symlink at Library/Caches relies on it.
    if ([self isProtectedSystemPath:containerPath] || [self isProtectedSystemPath:targetPath]) {
        if (reason) *reason = WQML(@"SAFETY_ERROR_SYSTEM_PATH", @"系统路径不在清理范围内");
        return NO;
    }
    if (!WQMPathHasComponentPrefix(target, container) || [target isEqualToString:container]) {
        if (reason) *reason = WQML(@"SAFETY_ERROR_OUTSIDE_CONTAINER",
                                   @"目标不在指定的 App Data 容器内");
        return NO;
    }

    NSUInteger prefixLength = container.length;
    NSString *relative = [target substringFromIndex:prefixLength];
    if ([relative hasPrefix:@"/"]) relative = [relative substringFromIndex:1];
    if (![self.allowedCleanupRelativePaths containsObject:relative]) {
        if (reason) *reason = WQML(@"SAFETY_ERROR_NOT_ALLOWED", @"相对路径不在清理白名单中");
        return NO;
    }
    return YES;
}

@end

@implementation WQMConfirmationGate

- (BOOL)beginForOperation:(NSString *)operationIdentifier
{
    NSString *trimmed = [operationIdentifier stringByTrimmingCharactersInSet:
                         NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) return NO;
    _operationIdentifier = [trimmed copy];
    _state = WQMConfirmationStateIdle;
    return YES;
}

- (BOOL)acknowledgeScopeForOperation:(NSString *)operationIdentifier
{
    if (self.state != WQMConfirmationStateIdle ||
        ![self.operationIdentifier isEqualToString:operationIdentifier]) {
        return NO;
    }
    _state = WQMConfirmationStateScopeAcknowledged;
    return YES;
}

- (BOOL)authorizeExecutionForOperation:(NSString *)operationIdentifier
{
    if (self.state != WQMConfirmationStateScopeAcknowledged ||
        ![self.operationIdentifier isEqualToString:operationIdentifier]) {
        return NO;
    }
    _state = WQMConfirmationStateAuthorized;
    return YES;
}

- (void)cancel
{
    _operationIdentifier = nil;
    _state = WQMConfirmationStateIdle;
}

@end

