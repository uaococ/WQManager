//
//  WQMDataRefresh.h
//  WQManager
//
//  一次操作结束后，哪些页面需要跟着变。所有页面都用这一份判断，
//  避免「清理成功但应用列表还显示旧占用」这类不同步。
//
//  只描述范围，不碰 UI：数据源在 Foundation 里，测试可以直接断言。
//

#import <Foundation/Foundation.h>
#import "WQMOperationStore.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(NSUInteger, WQMDataRefreshScope) {
    WQMDataRefreshScopeNone = 0,
    /// 某个 App 的容器内容变了：应用列表、文件浏览、目录占用里这个 App 的体积要重算。
    WQMDataRefreshScopeAppData = 1 << 0,
    /// 备份目录变了：备份列表和备份分组要重读。
    WQMDataRefreshScopeBackups = 1 << 1,
    /// 回收站里多了或少了文件。
    WQMDataRefreshScopeTrash = 1 << 2,
    /// 设备级占用变了：清理缓存、移入回收站之后可用空间要重新统计。
    WQMDataRefreshScopeStorage = 1 << 3,
};

@interface WQMDataRefreshPlan : NSObject

/// 受影响的 Bundle ID，去重并保持记录顺序。空数组表示没有具体 App。
@property (nonatomic, copy, readonly) NSArray<NSString *> *bundleIdentifiers;
@property (nonatomic, readonly) WQMDataRefreshScope scope;
/// 记录本身不可用（例如清空了历史）：页面只能整体重读。
@property (nonatomic, readonly) BOOL requiresFullReload;

+ (instancetype)planForRecord:(nullable WQMOperationRecord *)record;
+ (instancetype)planForRecords:(NSArray<WQMOperationRecord *> *)records;

/// 这次变化是否值得为这个 Bundle ID 重新量一次容器体积。
- (BOOL)affectsAppWithBundleIdentifier:(NSString *)bundleIdentifier;

@end

NS_ASSUME_NONNULL_END
