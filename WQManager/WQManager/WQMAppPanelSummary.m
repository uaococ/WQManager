#import "WQMAppPanelSummary.h"
#import "WQMPerf.h"

#import "WQAccess.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMScanHistory.h"
#import "WQMTrashStore.h"

@implementation WQMAppPanelSummary






- (NSString *)compactDataValue
{
    return _sizeKnown ? WQMFormatBytes(_dataBytes) : WQML(@"APP_OVERVIEW_VALUE_UNKNOWN", @"—");
}

- (NSString *)compactGrowthValue
{
    if (!_sevenDayChange) return WQML(@"APP_OVERVIEW_GROWTH_NO_SAMPLE", @"无样本");
    long long change = _sevenDayChange.longLongValue;
    if (change == 0) return WQML(@"APP_OVERVIEW_GROWTH_FLAT_SHORT", @"持平");
    NSString *value = WQMFormatBytes((unsigned long long)(change > 0 ? change : -change));
    return change > 0 ? [@"+" stringByAppendingString:value]
                      : [@"-" stringByAppendingString:value];
}

- (NSString *)compactBackupValue
{
    if (_backupCount == 0) return WQML(@"APP_OVERVIEW_VALUE_NONE", @"无");
    return [NSString stringWithFormat:WQML(@"APP_OVERVIEW_BACKUP_COUNT_SHORT", @"%lu 份"),
            (unsigned long)_backupCount];
}

- (NSString *)compactCacheValue
{
    if (!_cacheBytes) {
        return _cacheLimited ? WQML(@"APP_OVERVIEW_VALUE_UNKNOWN", @"—")
                             : WQML(@"APP_OVERVIEW_VALUE_LOADING", @"读取中");
    }
    if (_cacheBytes.unsignedLongLongValue == 0) return WQML(@"APP_OVERVIEW_VALUE_EMPTY", @"空");
    return WQMFormatBytes(_cacheBytes.unsignedLongLongValue);
}

- (NSString *)compactTrashValue
{
    if (_trashItemCount == 0) return WQML(@"APP_OVERVIEW_VALUE_EMPTY", @"空");
    return WQMFormatBytes(_trashBytes);
}

@end

@implementation WQMAppPanelSummaryLoader {
    WQScanCancellation *_cancellation;
}

- (instancetype)init
{
    self = [super init];
    if (self) _cancellation = [WQScanCancellation new];
    return self;
}

- (void)cancel
{
    [_cancellation cancel];
}

- (void)loadForApp:(WQMAppModel *)app
          progress:(void (^)(WQMAppPanelSummary *))progress
        completion:(void (^)(WQMAppPanelSummary *))completion
{
    WQScanCancellation *cancellation = _cancellation;
    NSString *bundleIdentifier = [app.bundleIdentifier copy];
    NSString *containerPath = [app.containerPath copy];
    unsigned long long dataBytes = app.dataSize;
    BOOL sizeKnown = app.sizeKnown;

    // 便宜的部分（读 plist）先出来，面板不必等缓存遍历。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (cancellation.isCancelled) return;
        WQM_PERF_BEGIN(perfStep);
        WQMAppPanelSummary *summary = [WQMAppPanelSummary new];
        summary.dataBytes = dataBytes;
        summary.sizeKnown = sizeKnown;
        summary.sevenDayChange = [WQMScanHistory changeForApp:app overDays:7];

        NSUInteger backupCount = 0;
        NSDate *latestBackupAt = nil;
        if (bundleIdentifier.length) {
            for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
                if (![record.bundleIdentifier isEqualToString:bundleIdentifier]) continue;
                backupCount++;
                if (!latestBackupAt || [record.createdAt compare:latestBackupAt] == NSOrderedDescending) {
                    latestBackupAt = record.createdAt;
                }
            }
        }
        summary.backupCount = backupCount;
        summary.latestBackupAt = latestBackupAt;

        for (WQMTrashSession *session in [WQMTrashStore sessions]) {
            for (WQMTrashItem *item in session.items) {
                if (![item.bundleIdentifier isEqualToString:bundleIdentifier]) continue;
                summary.trashBytes += item.bytes;
                summary.trashItemCount++;
            }
        }

        WQM_PERF_END(perfStep, @"panel.records", @"%@: history, %lu backups, trash",
                     bundleIdentifier, (unsigned long)backupCount);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (cancellation.isCancelled) return;
            if (progress) progress(summary);
        });

        // 缓存体积按需量一次；量到哪算哪，不阻塞上面的数字。
        WQM_PERF_RESTART(perfStep);
        if (containerPath.length) {
            unsigned long long cacheBytes = 0;
            BOOL limited = NO;
            NSArray<NSString *> *relative = @[@"Library/Caches", @"tmp"];
            for (NSString *part in relative) {
                if (cancellation.isCancelled) return;
                NSString *path = [containerPath stringByAppendingPathComponent:part];
                unsigned long long bytes = 0;
                WQMeasureResult result = wq_measure_tree_budgeted(
                    path, cancellation, &bytes, (WQMeasureBudget){200000, 2.0});
                if (result == WQMeasureResultKnown || result == WQMeasureResultMissing) {
                    cacheBytes += bytes;
                } else if (result == WQMeasureResultLimited ||
                           result == WQMeasureResultBudgetExceeded) {
                    cacheBytes += bytes;
                    limited = YES;
                }
            }
            summary.cacheBytes = @(cacheBytes);
            summary.cacheLimited = limited;
            WQM_PERF_END(perfStep, @"panel.cache", @"%@: %llu bytes%@", bundleIdentifier, cacheBytes,
                         limited ? @", limited" : @"");
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (cancellation.isCancelled) return;
            completion(summary);
        });
    });
}

@end
