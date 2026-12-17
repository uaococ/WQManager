#import "WQMCacheService.h"
#import "WQMFixtureNames.h"
#import "WQMPerf.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQMSafetyPolicy.h"
#import "WQAccess.h"
#import "WQCacheSafety.h"

#import <errno.h>
#import <sys/stat.h>

@implementation WQMCleanTarget
@end

@implementation WQMCleanItem

- (unsigned long long)bytes
{
    unsigned long long total = 0;
    for (WQMCleanTarget *target in self.targets) total += target.bytes;
    return total;
}

- (unsigned long long)selectedBytes
{
    unsigned long long total = 0;
    for (WQMCleanTarget *target in self.targets) {
        if (target.selected) total += target.bytes;
    }
    return total;
}

- (BOOL)selected
{
    for (WQMCleanTarget *target in self.targets) {
        if (target.selected) return YES;
    }
    return NO;
}

- (void)setSelected:(BOOL)selected
{
    for (WQMCleanTarget *target in self.targets) target.selected = selected;
}

@end

static WQMCleanTarget *WQMScanTarget(NSString *container, NSString *relative,
                                     WQScanCancellation *cancellation,
                                     BOOL *limited)
{
    WQMCleanTarget *target = [WQMCleanTarget new];
    target.path = [container stringByAppendingPathComponent:relative];
    target.relativePath = relative;
    target.bytesKnown = NO;
    target.selected = YES;

    NSString *reason = nil;
    if (![WQMSafetyPolicy isAllowedCleanupPath:target.path
                            inAppDataContainer:container
                                         reason:&reason] ||
        !WQCacheSafetyTargetMatchesContainer(target.path, container, relative)) {
        target.limited = YES;
        *limited = YES;
        return target;
    }

    struct stat st = {0};
    if (lstat(target.path.fileSystemRepresentation, &st) != 0) {
        if (errno == ENOENT) {
            target.bytesKnown = YES;
            return target;
        }
        *limited = YES;
        return target;
    }
    target.existed = YES;
    target.identityKnown = YES;
    target.device = st.st_dev;
    target.inode = st.st_ino;
    target.mode = st.st_mode & S_IFMT;
    if (!S_ISDIR(st.st_mode)) {
        *limited = YES;
        target.limited = YES;
        return target;
    }

    unsigned long long measuredBytes = 0;
    WQMeasureResult result = wq_measure_tree(target.path, cancellation, &measuredBytes);
    target.bytes = measuredBytes;
    if (result == WQMeasureResultKnown) {
        target.bytesKnown = YES;
    } else if (result == WQMeasureResultLimited) {
        target.limited = YES;
        *limited = YES;
    }
    return target;
}

static BOOL WQMValidateCleanItem(WQMCleanItem *item, NSString **reason)
{
    struct stat container = {0};
    if (!wq_stat(item.containerPath, &container) || !S_ISDIR(container.st_mode) ||
        container.st_dev != item.containerDevice || container.st_ino != item.containerInode) {
        if (reason) *reason = WQML(@"CLEAN_ERROR_CONTAINER_CHANGED", @"App 容器在扫描后发生变化");
        return NO;
    }
    NSString *label = wq_container_label(item.containerPath);
    if (![label isEqualToString:item.bundleIdentifier]) {
        if (reason) *reason = WQML(@"CLEAN_ERROR_CONTAINER_ID_MISMATCH", @"App 容器标识不再匹配");
        return NO;
    }
    for (WQMCleanTarget *target in item.targets) {
        if (!target.selected) continue;
        if (![WQMSafetyPolicy isAllowedCleanupPath:target.path
                                inAppDataContainer:item.containerPath
                                             reason:reason] ||
            !WQCacheSafetyTargetMatchesContainer(target.path, item.containerPath, target.relativePath)) {
            return NO;
        }
        struct stat current = {0};
        int result = lstat(target.path.fileSystemRepresentation, &current);
        if (target.existed) {
            if (result != 0 || !S_ISDIR(current.st_mode) ||
                current.st_dev != target.device || current.st_ino != target.inode ||
                (current.st_mode & S_IFMT) != target.mode) {
                if (reason) *reason = [NSString stringWithFormat:
                                       WQML(@"CLEAN_ERROR_TARGET_CHANGED", @"%@ 在扫描后发生变化"),
                                       target.relativePath];
                return NO;
            }
        } else if (result == 0) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"CLEAN_ERROR_TARGET_APPEARED", @"%@ 在扫描后出现"),
                                   target.relativePath];
            return NO;
        } else if (errno != ENOENT) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"CLEAN_ERROR_TARGET_CHECK", @"无法检查 %@"),
                                   target.relativePath];
            return NO;
        }
    }
    return YES;
}

@implementation WQMCacheService

- (void)scanApp:(WQMAppModel *)app
   cancellation:(WQScanCancellation *)cancellation
     completion:(void (^)(WQMCleanItem *, NSString *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(WQMCleanItem *, NSString *) = ^(WQMCleanItem *item, NSString *reason) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(item, reason); });
        };
        if (!app.accessAvailable || !app.identityKnown || !app.containerPath.length) {
            finish(nil, WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整"));
            return;
        }
        if (!wq_grant_acquire(app.containerPath)) {
            finish(nil, WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整"));
            return;
        }
        BOOL limited = NO;
        WQMCleanTarget *cache = nil, *temp = nil;
        struct stat container = {0};
        BOOL labelled = [wq_container_label(app.containerPath) isEqualToString:app.bundleIdentifier];
        if (labelled) {
            cache = WQMScanTarget(app.containerPath, @"Library/Caches", cancellation, &limited);
            temp = WQMScanTarget(app.containerPath, @"tmp", cancellation, &limited);
            if (!wq_stat(app.containerPath, &container)) container.st_mode = 0;
        }
        wq_grant_release(app.containerPath);
        if (!labelled || !S_ISDIR(container.st_mode)) {
            finish(nil, WQML(@"CLEAN_ERROR_CONTAINER_ID_MISMATCH", @"App 容器标识不再匹配"));
            return;
        }
        WQMCleanItem *item = [WQMCleanItem new];
        item.name = app.displayName;
        item.bundleIdentifier = app.bundleIdentifier;
        item.containerPath = app.containerPath;
        item.containerDevice = container.st_dev;
        item.containerInode = container.st_ino;
        item.targets = @[cache, temp];
        item.eligible = !limited;
        item.selected = item.eligible;
        if (limited) item.limitedReason = WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整");
        finish(item, limited ? item.limitedReason : nil);
    });
}

- (void)scanWithCancellation:(WQScanCancellation *)cancellation
                    progress:(void (^_Nullable)(NSString *status))progress
                  completion:(void (^)(NSArray<WQMCleanItem *> *items, NSString *status))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^report)(NSString *) = ^(NSString *status) {
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
        };
#if DEBUG
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
            NSArray<NSArray *> *fixtures = @[
                @[@"社交", @"com.example.social", @(1845493760ULL)],
                @[@"照片", @"com.apple.mobileslideshow", @(838860800ULL)],
                @[@"剪辑", @"com.example.editor", @(367001600ULL)],
                @[@"短视频", @"com.example.video", @(125829120ULL)],
                @[@"文件", @"com.apple.DocumentsApp", @(31457280ULL)],
            ];
            NSMutableArray<WQMCleanItem *> *items = [NSMutableArray new];
            for (NSArray *fixture in fixtures) {
                WQMCleanTarget *target = [WQMCleanTarget new];
                target.relativePath = @"Library/Caches";
                target.bytesKnown = YES;
                target.selected = YES;
                unsigned long long total = [fixture[2] unsignedLongLongValue];
                BOOL split = [fixture[1] isEqualToString:@"com.example.social"];
                target.bytes = split ? total * 4 / 5 : total;
                WQMCleanItem *item = [WQMCleanItem new];
                item.name = WQMFixtureName(fixture[0]);
                item.bundleIdentifier = fixture[1];
                item.targets = @[target];
                if (split) {
                    WQMCleanTarget *tmp = [WQMCleanTarget new];
                    tmp.relativePath = @"tmp";
                    tmp.bytesKnown = YES;
                    tmp.selected = YES;
                    tmp.bytes = total - target.bytes;
                    item.targets = @[target, tmp];
                }
                item.eligible = YES;
                item.selected = YES;
                [items addObject:item];
            }
            // One app that cannot be cleaned, as a real scan finds them.
            WQMCleanItem *limited = [WQMCleanItem new];
            limited.name = @"设置";
            limited.bundleIdentifier = @"com.apple.Preferences";
            limited.targets = @[];
            limited.eligible = NO;
            limited.limitedReason = WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整");
            [items addObject:limited];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                completion(items, [NSString stringWithFormat:
                                   WQML(@"SCAN_FIXTURE_STATUS", @"%lu 个 App · UI 测试数据"),
                                   (unsigned long)items.count]);
            });
            return;
        }
#endif
        WQM_PERF_BEGIN(perfScan);
        WQMAppCacheSnapshot *snapshot = [WQMAppCache load];
        if (!snapshot.apps.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@[], WQML(@"CLEAN_NEEDS_APP_SCAN", @"请先到“应用”页面完成一次 App 扫描"));
            });
            return;
        }

        NSMutableArray<WQMCleanItem *> *items = [NSMutableArray new];
        NSUInteger index = 0;
        BOOL anyLimited = NO;
        for (WQMAppModel *app in snapshot.apps) {
            if (cancellation.isCancelled) break;
            index++;
            report([NSString stringWithFormat:WQML(@"CLEAN_SCANNING_PROGRESS", @"正在扫描缓存 %lu/%lu…"),
                    (unsigned long)index, (unsigned long)snapshot.apps.count]);

            BOOL limited = NO;
            if (!app.accessAvailable || !app.identityKnown) continue;
            WQM_PERF_BEGIN(perfItem);
            // Borrowed only while this app is measured: the clean borrows it again,
            // and a scan of every app holding every grant is what makes the kernel
            // swap tokens out and slows the whole device's access down.
            if (!wq_grant_acquire(app.containerPath)) continue;
            WQMCleanTarget *cache = nil, *temp = nil;
            struct stat container = {0};
            BOOL labelled = [wq_container_label(app.containerPath) isEqualToString:app.bundleIdentifier];
            if (labelled) {
                cache = WQMScanTarget(app.containerPath, @"Library/Caches", cancellation, &limited);
                temp = WQMScanTarget(app.containerPath, @"tmp", cancellation, &limited);
                if (!wq_stat(app.containerPath, &container)) container.st_mode = 0;
            }
            wq_grant_release(app.containerPath);
            if (!labelled) continue;
            WQM_PERF_ITEM(perfItem, @"clean.scan", app.bundleIdentifier, @"Caches %llu + tmp %llu bytes",
                          cache.bytes, temp.bytes);
            if (cancellation.isCancelled) break;
            if (cache.bytes + temp.bytes == 0 && !limited) continue;
            if (!S_ISDIR(container.st_mode)) continue;
            WQMCleanItem *item = [WQMCleanItem new];
            item.name = app.displayName;
            item.bundleIdentifier = app.bundleIdentifier;
            item.containerPath = app.containerPath;
            item.containerDevice = container.st_dev;
            item.containerInode = container.st_ino;
            item.targets = @[cache, temp];
            item.eligible = !limited;
            item.selected = item.eligible;
            if (limited) {
                item.limitedReason = WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整");
                anyLimited = YES;
            }
            [items addObject:item];
        }

        WQM_PERF_FLUSH(perfScan, @"clean.scan", @"%lu of %lu apps have something to clean%@",
                       (unsigned long)items.count, (unsigned long)snapshot.apps.count,
                       cancellation.isCancelled ? @", cancelled" : @"");
        [items sortUsingComparator:^NSComparisonResult(WQMCleanItem *a, WQMCleanItem *b) {
            return a.bytes > b.bytes ? NSOrderedAscending : (a.bytes < b.bytes ? NSOrderedDescending : NSOrderedSame);
        }];
        NSString *status = cancellation.isCancelled ? WQML(@"SCAN_CANCELLED", @"扫描已取消")
            : [NSString stringWithFormat:WQML(@"CLEAN_SCAN_RESULT", @"%lu 个 App 有可清理内容%@"),
               (unsigned long)items.count,
               anyLimited ? WQML(@"CLEAN_PARTIALLY_LIMITED", @" · 部分项目受限") : @""];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(items, status); });
    });
}

- (void)cleanItems:(NSArray<WQMCleanItem *> *)items
        cancellation:(WQScanCancellation *)cancellation
            progress:(void (^_Nullable)(NSString *status))progress
                step:(void (^_Nullable)(NSUInteger index, WQMCleanItem *item, BOOL finished,
                                        BOOL succeeded, unsigned long long freed))step
          completion:(void (^)(unsigned long long freed,
                               NSUInteger cleanedCount,
                               NSUInteger failedCount,
                               BOOL cancelled))completion
{
    void (^report)(NSUInteger, WQMCleanItem *, BOOL, BOOL, unsigned long long) =
        ^(NSUInteger index, WQMCleanItem *item, BOOL finished, BOOL succeeded, unsigned long long itemFreed) {
            if (step) dispatch_async(dispatch_get_main_queue(), ^{ step(index, item, finished, succeeded, itemFreed); });
        };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        unsigned long long freed = 0;
        NSUInteger cleaned = 0, failed = 0;
        BOOL cancelled = NO;
#if DEBUG
        // The UI fixtures have no containers to clean: walk through them at a
        // pace that lets the progress be seen, and report every one as cleaned.
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
            for (NSUInteger i = 0; i < items.count && !cancelled; i++) {
                WQMCleanItem *item = items[i];
                if (cancellation.isCancelled) { cancelled = YES; break; }
                if (progress) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        progress([NSString stringWithFormat:WQML(@"CLEAN_PROGRESS", @"正在清理 %lu/%lu：%@"),
                                  (unsigned long)(i + 1), (unsigned long)items.count, item.name]);
                    });
                }
                report(i, item, NO, NO, 0);
                for (NSUInteger tick = 0; tick < 18 && !cancellation.isCancelled; tick++) usleep(50 * 1000);
                if (cancellation.isCancelled) {
                    cancelled = YES;
                    report(i, item, YES, NO, 0);
                    break;
                }
                freed += item.selectedBytes;
                cleaned++;
                report(i, item, YES, YES, item.selectedBytes);
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(freed, cleaned, failed, cancelled); });
            return;
        }
#endif
        for (NSUInteger i = 0; i < items.count; i++) {
            if (cancellation.isCancelled) { cancelled = YES; break; }
            WQMCleanItem *item = items[i];
            if (progress) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progress([NSString stringWithFormat:WQML(@"CLEAN_PROGRESS", @"正在清理 %lu/%lu：%@"),
                              (unsigned long)(i + 1), (unsigned long)items.count, item.name]);
                });
            }
            report(i, item, NO, NO, 0);
            WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindCleanCache
                                                                      appName:item.name
                                                             bundleIdentifier:item.bundleIdentifier];
            NSMutableArray<NSString *> *scopeParts = [NSMutableArray new];
            for (WQMCleanTarget *target in item.targets) {
                if (target.selected) [scopeParts addObject:target.relativePath];
            }
            operation.scope = [scopeParts componentsJoinedByString:@"、"];
            [WQMOperationStore updateRecord:operation];
            NSString *reason = nil;
            // The scan gave its grant back; borrow it again for the length of this clean.
            BOOL borrowed = item.containerPath.length && wq_grant_acquire(item.containerPath);
            BOOL ok = WQMValidateCleanItem(item, &reason);
            // A running app is using these directories; emptying them under it can break it.
            if (ok && wq_app_run_state(item.bundleIdentifier) == WQAppRunStateRunning) {
                ok = NO;
                reason = WQML(@"CLEAN_ERROR_APP_RUNNING", @"App 正在运行，没有清理。请在多任务界面关闭它后重试。");
            }
            if (!ok) {
                failed++;
                operation.status = WQMOperationStatusFailure;
                operation.errorMessage = reason ?: WQML(@"CLEAN_SAFETY_CHECK_FAILED", @"安全检查失败");
                operation.finishedAt = NSDate.date;
                [WQMOperationStore updateRecord:operation];
                report(i, item, YES, NO, 0);
                if (borrowed) wq_grant_release(item.containerPath);
                continue;
            }
            unsigned long long itemFreed = 0;
            BOOL allTargets = YES;
            for (WQMCleanTarget *target in item.targets) {
                if (!target.selected) continue;
                if (cancellation.isCancelled) { cancelled = YES; break; }
                if (!wq_purge_contents_cancellable(target.path, &itemFreed, cancellation)) {
                    allTargets = NO;
                    if (cancellation.isCancelled) cancelled = YES;
                }
            }
            if (borrowed) wq_grant_release(item.containerPath);
            freed += itemFreed;
            operation.bytes = itemFreed;
            operation.status = cancelled ? WQMOperationStatusCancelled
                : (allTargets ? WQMOperationStatusSuccess : WQMOperationStatusFailure);
            operation.message = allTargets
                ? WQML(@"CLEAN_SUCCESS_MESSAGE", @"缓存已清理")
                : WQML(@"CLEAN_PARTIAL_MESSAGE", @"部分缓存未能删除");
            operation.errorMessage = allTargets
                ? @""
                : (reason ?: WQML(@"CLEAN_DELETE_FAILED", @"目录内容删除失败"));
            operation.finishedAt = NSDate.date;
            [WQMOperationStore updateRecord:operation];
            if (allTargets) cleaned++; else failed++;
            report(i, item, YES, allTargets && !cancelled, itemFreed);
            if (cancelled) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(freed, cleaned, failed, cancelled);
        });
    });
}

@end

