#import "WQMBackupSelection.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import <CoreFoundation/CoreFoundation.h>

@interface WQMAppModel () {
    NSString *_searchInitials;
}
@end

@implementation WQMAppModel

- (BOOL)isSelf
{
    if (self.bundleIdentifier.length &&
        [self.bundleIdentifier isEqualToString:NSBundle.mainBundle.bundleIdentifier])
        return YES;
    if (!self.containerPath.length) return NO;
    return [[self.containerPath stringByResolvingSymlinksInPath]
        isEqualToString:[NSHomeDirectory() stringByResolvingSymlinksInPath]];
}
- (WQMAppModel *)snapshotCopy
{
    WQMAppModel *copy = [[WQMAppModel alloc] initWithBundleIdentifier:self.bundleIdentifier displayName:self.displayName containerPath:self.containerPath dataSize:self.dataSize];
    copy.accessAvailable = self.accessAvailable; copy.identityKnown = self.identityKnown;
    copy.sizeKnown = self.sizeKnown; copy.containerDevice = self.containerDevice; copy.containerInode = self.containerInode;
    return copy;
}

- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier
                             displayName:(NSString *)displayName
                           containerPath:(NSString *)containerPath
                                dataSize:(unsigned long long)dataSize
{
    self = [super init];
    if (self) {
        _bundleIdentifier = [bundleIdentifier copy];
        _displayName = [displayName copy];
        _containerPath = [containerPath copy];
        _dataSize = dataSize;
        _accessAvailable = NO;
        _identityKnown = NO;
        _sizeKnown = YES;
        _containerDevice = 0;
        _containerInode = 0;
    }
    return self;
}

+ (NSString *)searchInitialsForName:(NSString *)name
{
    if (!name.length) return @"";
    NSMutableString *latin = [name mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)latin, NULL, kCFStringTransformMandarinLatin, NO);
    CFStringTransform((__bridge CFMutableStringRef)latin, NULL, kCFStringTransformStripDiacritics, NO);
    NSMutableString *initials = [NSMutableString string];
    for (NSString *token in [latin componentsSeparatedByString:@" "]) {
        if (!token.length) continue;
        [initials appendString:[[token substringToIndex:1] lowercaseString]];
    }
    return initials;
}

- (NSString *)searchInitials
{
    if (!_searchInitials) {
        _searchInitials = [WQMAppModel searchInitialsForName:self.displayName];
    }
    return _searchInitials;
}

- (NSString *)formattedSize
{
    if (!self.sizeKnown) return WQML(@"SIZE_UNKNOWN", @"大小未知");
    return WQMFormatBytes(self.dataSize);
}

- (NSString *)statusText
{
    NSString *identifier = self.bundleIdentifier.length ? self.bundleIdentifier : self.containerPath.lastPathComponent;
    if (!self.accessAvailable) {
        return [NSString stringWithFormat:WQML(@"ACCESS_UNAVAILABLE_DETAIL", @"访问不可用 · %@"), identifier];
    }
    if (!self.bundleIdentifier.length) {
        return [NSString stringWithFormat:WQML(@"NO_CONTAINER_ID_DETAIL", @"%@ · 无容器标识"), self.formattedSize];
    }
    if (!self.identityKnown) {
        return [NSString stringWithFormat:WQML(@"CONTAINER_ID_UNAVAILABLE_DETAIL", @"%@ · 容器身份不可用"),
                self.formattedSize];
    }
    return [NSString stringWithFormat:@"%@ · %@", self.formattedSize, self.bundleIdentifier];
}

+ (NSArray<WQMAppModel *> *)apps:(NSArray<WQMAppModel *> *)apps sortedByOrder:(WQMAppSortOrder)order
{
    if (order == WQMAppSortOrderDefault || apps.count < 2) return apps;
    BOOL bySize = order == WQMAppSortOrderSizeDescending || order == WQMAppSortOrderSizeAscending;
    return [apps sortedArrayUsingComparator:^NSComparisonResult(WQMAppModel *lhs, WQMAppModel *rhs) {
        if (bySize) {
            // Unknown sizes stay last in both directions: they are not "small".
            if (lhs.sizeKnown != rhs.sizeKnown) {
                return lhs.sizeKnown ? NSOrderedAscending : NSOrderedDescending;
            }
            if (lhs.dataSize != rhs.dataSize) {
                BOOL lhsFirst = order == WQMAppSortOrderSizeDescending
                    ? lhs.dataSize > rhs.dataSize
                    : lhs.dataSize < rhs.dataSize;
                return lhsFirst ? NSOrderedAscending : NSOrderedDescending;
            }
        }
        NSComparisonResult byName = [(lhs.displayName ?: @"") localizedStandardCompare:(rhs.displayName ?: @"")];
        if (order == WQMAppSortOrderNameDescending) byName = -byName;
        if (byName != NSOrderedSame) return byName;
        // Deterministic tie breaker, the same in every direction.
        return [(lhs.bundleIdentifier ?: @"") localizedStandardCompare:(rhs.bundleIdentifier ?: @"")];
    }];
}

@end

@interface WQMBackupScopeDescriptor ()

@property (nonatomic) WQMBackupScope scope;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, copy) NSArray<NSString *> *relativePaths;

@end

@implementation WQMBackupScopeDescriptor

+ (NSArray<WQMBackupScopeDescriptor *> *)allDescriptors
{
    WQMBackupScopeDescriptor *quick = [WQMBackupScopeDescriptor new];
    quick.scope = WQMBackupScopeQuick;
    quick.title = WQML(@"QUICK_BACKUP", @"快速备份");
    quick.detail = WQML(@"QUICK_BACKUP_DETAIL", @"备份 Documents 与 Library，不包含 Library/Caches 和 tmp。");
    quick.relativePaths = @[@"Documents", @"Library"];

    WQMBackupScopeDescriptor *full = [WQMBackupScopeDescriptor new];
    full.scope = WQMBackupScopeFull;
    full.title = WQML(@"FULL_BACKUP", @"完整备份");
    full.detail = WQML(@"FULL_BACKUP_DETAIL", @"备份 Documents、Library 和 tmp，占用空间更大。");
    full.relativePaths = @[@"Documents", @"Library", @"tmp"];

    WQMBackupScopeDescriptor *custom = [WQMBackupScopeDescriptor new];
    custom.scope = WQMBackupScopeCustom;
    custom.title = WQML(@"CUSTOM_BACKUP", @"自定义备份");
    custom.detail = WQML(@"CUSTOM_BACKUP_DETAIL", @"选择 Documents、Library 或 tmp 内需要保留的目录。");
    custom.relativePaths = @[];

    return @[quick, full, custom];
}

+ (nullable instancetype)descriptorForPaths:(NSArray<NSString *> *)paths
{
    NSArray *canonical = [WQMBackupSelection canonicalPaths:paths];
    if (!canonical) return nil;
    WQMBackupScopeDescriptor *custom = [WQMBackupScopeDescriptor new];
    custom.scope = WQMBackupScopeCustom;
    custom.title = WQML(@"CUSTOM_BACKUP", @"自定义备份");
    custom.detail = [canonical componentsJoinedByString:@", "];
    custom.relativePaths = canonical;
    return custom;
}

+ (nullable instancetype)descriptorForScope:(WQMBackupScope)scope
{
    for (WQMBackupScopeDescriptor *descriptor in self.allDescriptors) {
        if (descriptor.scope == scope) return descriptor;
    }
    return nil;
}

@end

