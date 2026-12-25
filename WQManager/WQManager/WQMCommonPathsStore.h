#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 常用路径的最近输入，只存 App 自己的设置（UserDefaults），
/// 不写 App Group（ucoooa 2026-12-21 选定）。收藏功能已按
/// ucoooa 要求删除。
@interface WQMCommonPathsStore : NSObject

/// 最近输入的路径（最多 10 条，最新在前）。
+ (NSArray<NSString *> *)recentPaths;
+ (void)addRecentPath:(NSString *)path;
+ (void)removeRecentPath:(NSString *)path;
+ (void)clearRecentPaths;

/// 上次常用位置权限检查的结果缓存，存 App 自己设置：进页先按
/// 缓存显示，后台复查完再更新，不等检查。返回 nil 表示从未
/// 检查过（首次安装）；字典含 visiblePaths（上次能读的预置
/// 路径数组）与 myPhonePath（上次解析到的我的iPhone 路径，
/// 可能为空字符串）。
+ (nullable NSDictionary<NSString *, id> *)cachedPresetCheck;
+ (void)saveCachedPresetCheckWithVisiblePaths:(NSArray<NSString *> *)visiblePaths
                                  myPhonePath:(nullable NSString *)myPhonePath;
/// 清掉预置检查缓存（设置「清除全部缓存」用）；最近输入是用户
/// 数据，不在这里清。
+ (void)clearPresetCheckCache;

/// 输入路径标准化：去首尾空白、/var/ 统一成 /private/var/、
/// 标准化、去末尾斜杠。不是绝对路径返回 nil。
+ (nullable NSString *)normalizedInputPath:(NSString *)raw;

/// 逐层把输入路径校正成磁盘上的实际大小写：系统前缀层级
/// （private/var/mobile/Containers/…/Media/Library 等）按已知实际
/// 写法校正，其余层级逐层列父目录做大小写不敏感匹配（容器 UUID、
/// Documents 等）。整条路径任意大小写都能认；列不到的层级保留
/// 输入原样。同步调用，内部列目录，放后台线程。不是绝对路径
/// 返回 nil。
+ (nullable NSString *)caseCorrectedPath:(NSString *)raw;

/// 按 Group 标识符现查共享容器路径（AppGroup 与 SystemGroup 都查），
/// 查不到返回 nil。同步调用，内部可能枚举容器目录，放后台线程。
+ (nullable NSString *)groupContainerPathForIdentifier:(NSString *)identifier;

@end

NS_ASSUME_NONNULL_END
