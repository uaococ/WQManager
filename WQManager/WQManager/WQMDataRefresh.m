#import "WQMDataRefresh.h"

@interface WQMDataRefreshPlan ()
@property (nonatomic, copy, readwrite) NSArray<NSString *> *bundleIdentifiers;
@property (nonatomic, readwrite) WQMDataRefreshScope scope;
@property (nonatomic, readwrite) BOOL requiresFullReload;
@end

@implementation WQMDataRefreshPlan

+ (instancetype)planForRecords:(NSArray<WQMOperationRecord *> *)records
{
    NSMutableArray<NSString *> *identifiers = [NSMutableArray new];
    WQMDataRefreshScope scope = WQMDataRefreshScopeNone;
    for (WQMOperationRecord *record in records) {
        WQMDataRefreshPlan *single = [self planForRecord:record];
        scope |= single.scope;
        for (NSString *identifier in single.bundleIdentifiers) {
            if (![identifiers containsObject:identifier]) [identifiers addObject:identifier];
        }
    }
    WQMDataRefreshPlan *plan = [self new];
    plan.bundleIdentifiers = identifiers;
    plan.scope = scope;
    plan.requiresFullReload = NO;
    return plan;
}

+ (instancetype)planForRecord:(nullable WQMOperationRecord *)record
{
    WQMDataRefreshPlan *plan = [self new];
    plan.bundleIdentifiers = @[];
    plan.scope = WQMDataRefreshScopeNone;
    plan.requiresFullReload = NO;
    if (!record) {
        plan.requiresFullReload = YES;
        plan.scope = WQMDataRefreshScopeAppData | WQMDataRefreshScopeBackups |
                     WQMDataRefreshScopeTrash | WQMDataRefreshScopeStorage;
        return plan;
    }

    // 终态不等于没有写入：失败、取消、回滚都可能发生在部分文件已改变之后。
    // 记录没有可靠的「开始写入」字段，按可能改动过来失效缓存，避免保留旧数据。
    BOOL terminal = record.status != WQMOperationStatusRunning;
    BOOL finished = record.status == WQMOperationStatusSuccess;
    BOOL failed = record.status == WQMOperationStatusFailure ||
                  record.status == WQMOperationStatusRolledBack;
    switch (record.kind) {
        case WQMOperationKindBackup:
        case WQMOperationKindSafetyBackup:
        case WQMOperationKindImport:
        case WQMOperationKindExport:
        case WQMOperationKindDeleteBackup:
            // 备份目录的变化与容器无关；导出只影响导出记录，不改任何列表。
            // 删除备份是移入回收站，回收站列表跟着变。
            if (record.kind != WQMOperationKindExport && (finished || failed)) {
                plan.scope |= WQMDataRefreshScopeBackups;
                if (record.kind == WQMOperationKindDeleteBackup) plan.scope |= WQMDataRefreshScopeTrash;
            }
            break;
        case WQMOperationKindCleanCache:
            if (terminal) {
                plan.scope |= WQMDataRefreshScopeAppData | WQMDataRefreshScopeStorage;
            }
            break;
        case WQMOperationKindDeleteFiles:
            // 文件只是移进回收站：容器里少了它，设备可用空间没变。
            if (terminal) {
                plan.scope |= WQMDataRefreshScopeAppData | WQMDataRefreshScopeTrash;
            }
            break;
        case WQMOperationKindRestoreFiles:
            if (terminal) {
                plan.scope |= WQMDataRefreshScopeAppData | WQMDataRefreshScopeTrash |
                              WQMDataRefreshScopeStorage;
            }
            break;
        case WQMOperationKindRestore:
        case WQMOperationKindRollback:
        case WQMOperationKindRecovery:
            if (terminal) {
                plan.scope |= WQMDataRefreshScopeAppData | WQMDataRefreshScopeStorage;
            }
            break;
    }

    if ((plan.scope & WQMDataRefreshScopeAppData) && record.bundleIdentifier.length) {
        plan.bundleIdentifiers = @[record.bundleIdentifier];
    }
    return plan;
}

- (BOOL)affectsAppWithBundleIdentifier:(NSString *)bundleIdentifier
{
    if (self.requiresFullReload) return YES;
    if (!(self.scope & WQMDataRefreshScopeAppData)) return NO;
    if (!self.bundleIdentifiers.count) return YES;
    return [self.bundleIdentifiers containsObject:bundleIdentifier ?: @""];
}

@end
