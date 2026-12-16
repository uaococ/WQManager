#import "WQMAppLocator.h"

#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQAccess.h"

@implementation WQMAppLocator

#pragma mark - 容器身份校验

/// 校验索引里的容器路径是否仍然指向这个 App。
///
/// 索引是上一次扫描的快照，系统可能在两次扫描之间重建容器（inode 变化）
/// 或把容器让给别的 App，所以恢复前必须重新比对 dev/ino 与容器标识，
/// 否则 WQMRestoreService 会在执行阶段拒绝。
static BOOL WQMLocatorContainerStillMatches(WQMAppModel *app)
{
    if (!app.bundleIdentifier.length || !app.containerPath.length) return NO;
    if (!app.identityKnown || app.containerDevice == 0 || app.containerInode == 0) return NO;

    BOOL fixture = NO;
#if DEBUG
    fixture = [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        [app.bundleIdentifier isEqual:@"com.example.social"] &&
        [app.containerPath isEqual:[NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainerFixture"]];
#endif
    BOOL granted = NO;
    if (!fixture) {
        granted = wq_grant(app.containerPath);
        if (!granted) return NO;
    }

    BOOL matches = NO;
    struct stat st;
    if (wq_stat(app.containerPath, &st) && S_ISDIR(st.st_mode) &&
        st.st_dev == app.containerDevice && st.st_ino == app.containerInode) {
        matches = fixture || [wq_container_label(app.containerPath) isEqual:app.bundleIdentifier];
    }

    if (granted) wq_drop_grant(app.containerPath);
    return matches;
}

#pragma mark - 查找

+ (void)locateAppForBundleIdentifier:(NSString *)bundleIdentifier
                        cancellation:(WQScanCancellation *)cancellation
                          completion:(void (^)(WQMAppModel * _Nullable))completion
{
    if (!completion) return;
    if (!bundleIdentifier.length || cancellation.cancelled) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (cancellation.cancelled) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
            return;
        }

        WQMAppCacheSnapshot *cached = [WQMAppCache load];
        for (WQMAppModel *candidate in cached.apps) {
            if (![candidate.bundleIdentifier isEqual:bundleIdentifier]) continue;
            if (!candidate.accessAvailable || !candidate.identityKnown) continue;
            if (!WQMLocatorContainerStillMatches(candidate)) continue;
            WQMAppModel *snapshot = [candidate snapshotCopy];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(snapshot); });
            return;
        }

        // 索引里没有可用记录，退回整表扫描：只有扫描才能拿到当前容器的真实身份。
        WQMAppScanner *scanner = [WQMAppScanner new];
        [scanner scanWithCancellation:cancellation
                             progress:nil
                           completion:^(WQMAppScanResult *result) {
            WQMAppModel *match = nil;
            for (WQMAppModel *app in result.apps) {
                if (![app.bundleIdentifier isEqual:bundleIdentifier]) continue;
                if (!app.accessAvailable || !app.identityKnown) continue;
                match = [app snapshotCopy];
                break;
            }
            if (match && cancellation.cancelled) match = nil;
            completion(match);
        }];
    });
}

@end
