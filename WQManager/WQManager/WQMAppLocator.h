#import <Foundation/Foundation.h>

@class WQMAppModel;
@class WQScanCancellation;

NS_ASSUME_NONNULL_BEGIN

/// 按 Bundle ID 找到「当前」可写入的 App。
///
/// 先查持久化的 App 索引（并用容器的 dev/ino 与容器标识重新校验，索引里的
/// 容器路径可能已被系统换掉），校验不过再退回整表扫描。恢复必须拿到与当前
/// 容器身份一致的快照，否则 WQMRestoreService 会在执行前拒绝。
/// completion 一律回到主线程。
@interface WQMAppLocator : NSObject

+ (void)locateAppForBundleIdentifier:(NSString *)bundleIdentifier
                        cancellation:(nullable WQScanCancellation *)cancellation
                          completion:(void (^)(WQMAppModel * _Nullable app))completion;

@end

NS_ASSUME_NONNULL_END
