#import "WQMAppScanner.h"
#import "WQMScanConcurrency.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"
#import "WQMContainerAccess.h"

#import <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *const kWQMAppDataRoot = @"/private/var/mobile/Containers/Data/Application";

#if WQM_PERF_ENABLED
static NSString *WQMScanDiagPath(void)
{
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // It names the installed apps: kept in Caches, out of the Files app.
        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        path = [caches stringByAppendingPathComponent:@"scan-diag-latest.log"];
    });
    return path;
}

// Diagnostics use raw file descriptors and volatile scalars on purpose: if the
// scan thread or the main thread wedges, a plain GCD watchdog can end up
// blocked behind the same machinery. A dedicated thread writing with write(2)
// keeps reporting as long as the process is alive.
static int gScanDiagFD = -1;
static volatile BOOL gScanDiagRunning = NO;
static volatile int32_t gScanDiagStage = 0;
static volatile int64_t gScanDiagIndex = 0;
static volatile double gScanDiagStarted = 0;
static volatile double gScanDiagMainPing = 0;
static dispatch_source_t gScanDiagPing;

static NSString *WQMScanDiagStageName(int32_t stage)
{
    switch (stage) {
        case 1: return @"enumerate";
        case 2: return @"grant";
        case 3: return @"label";
        case 4: return @"measure";
        case 5: return @"drop";
        case 6: return @"sort";
        default: return @"idle";
    }
}

static void WQMScanDiagWrite(NSString *line)
{
    if (gScanDiagFD < 0 || !line.length) return;
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return;
    const char *bytes = data.bytes;
    size_t remaining = data.length;
    while (remaining > 0) {
        ssize_t written = write(gScanDiagFD, bytes, remaining);
        if (written <= 0) break;
        bytes += written;
        remaining -= (size_t)written;
    }
}

static void WQMScanDiagAppend(NSString *line)
{
    WQMScanDiagWrite(line);
}

static void WQMScanDiagSetStage(NSInteger index, NSString *stage)
{
    int32_t value = 0;
    if ([stage isEqualToString:@"enumerate"]) value = 1;
    else if ([stage isEqualToString:@"grant"]) value = 2;
    else if ([stage isEqualToString:@"label"]) value = 3;
    else if ([stage isEqualToString:@"measure"]) value = 4;
    else if ([stage isEqualToString:@"drop"]) value = 5;
    else if ([stage isEqualToString:@"sort"]) value = 6;
    gScanDiagIndex = index;
    gScanDiagStage = value;
}

static void WQMScanDiagStart(NSUInteger total)
{
    if (gScanDiagFD >= 0) close(gScanDiagFD);
    NSString *path = WQMScanDiagPath();
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    gScanDiagFD = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
    gScanDiagRunning = YES;
    gScanDiagStarted = CFAbsoluteTimeGetCurrent();
    gScanDiagMainPing = gScanDiagStarted;
    gScanDiagIndex = 0;
    gScanDiagStage = 1;
    WQMScanDiagWrite([NSString stringWithFormat:@"scan diag start %@ total=%lu pid=%d\n",
                      NSDate.date, (unsigned long)total, getpid()]);

    if (gScanDiagPing) dispatch_source_cancel(gScanDiagPing);
    gScanDiagPing = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(gScanDiagPing, dispatch_time(DISPATCH_TIME_NOW, 0),
                              1 * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gScanDiagPing, ^{
        gScanDiagMainPing = CFAbsoluteTimeGetCurrent();
    });
    dispatch_resume(gScanDiagPing);

    [NSThread detachNewThreadWithBlock:^{
        while (gScanDiagRunning) {
            [NSThread sleepForTimeInterval:2.0];
            if (!gScanDiagRunning) break;
            double elapsed = CFAbsoluteTimeGetCurrent() - gScanDiagStarted;
            double age = CFAbsoluteTimeGetCurrent() - gScanDiagMainPing;
            WQMScanDiagWrite([NSString stringWithFormat:
                @"watchdog idx=%lld stage=%@ elapsed=%.0fs main=%@\n",
                (long long)gScanDiagIndex, WQMScanDiagStageName(gScanDiagStage),
                elapsed, age > 3.0 ? @"blocked" : @"alive"]);
        }
    }];
}

static void WQMScanDiagStop(NSString *note)
{
    gScanDiagRunning = NO;
    if (gScanDiagPing) { dispatch_source_cancel(gScanDiagPing); gScanDiagPing = nil; }
    WQMScanDiagWrite([NSString stringWithFormat:@"scan diag stop %@ %@\n", note, NSDate.date]);
    if (gScanDiagFD >= 0) { close(gScanDiagFD); gScanDiagFD = -1; }
}
#else
#define WQMScanDiagStart(...) ((void)0)
#define WQMScanDiagStop(...) ((void)0)
#define WQMScanDiagAppend(...) ((void)0)
#define WQMScanDiagSetStage(...) ((void)0)
#endif

static BOOL WQMBundleIdentifierLooksValid(NSString *identifier)
{
    if (identifier.length < 3 || identifier.length > 255 ||
        [identifier containsString:@".."] ||
        [identifier hasPrefix:@"."] || [identifier hasSuffix:@"."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    return [identifier rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

@implementation WQMAppScanResult

- (instancetype)init
{
    self = [super init];
    if (self) {
        _apps = @[];
        _status = @"";
    }
    return self;
}

@end


static dispatch_queue_t WQMScanQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("mumu.wqmanager.scan", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

NSNotificationName const WQMHomeScanDidFinishNotification = @"WQMHomeScanDidFinish";

static BOOL gWQMHomeScanInProgress = NO;

@implementation WQMAppScanner

+ (BOOL)homeScanInProgress
{
    @synchronized (self) { return gWQMHomeScanInProgress; }
}

+ (void)setHomeScanInProgress:(BOOL)running
{
    @synchronized (self) { gWQMHomeScanInProgress = running; }
    if (!running) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter
                postNotificationName:WQMHomeScanDidFinishNotification object:nil];
        });
    }
}
- (void)refreshApp:(WQMAppModel *)app cancellation:(WQScanCancellation *)cancellation completion:(void (^)(WQMAppModel *))completion
{
    WQMAppModel *snapshot = [app snapshotCopy];
    dispatch_async(WQMScanQueue(), ^{
        int fd = WQMBorrowAppContainer(snapshot);
        BOOL valid = fd >= 0;
        if (valid) close(fd);
        unsigned long long bytes = 0;
        WQMeasureResult measured = valid ? wq_measure_tree(snapshot.containerPath, cancellation, &bytes) : WQMeasureResultLimited;
        if (valid) wq_grant_release(snapshot.containerPath);
        snapshot.dataSize = bytes;
        snapshot.sizeKnown = valid && measured == WQMeasureResultKnown;
        snapshot.accessAvailable = valid;
        if (!valid) snapshot.identityKnown = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cancellation.cancelled ? nil : snapshot); });
    });
}
- (void)scanWithCancellation:(WQScanCancellation *)cancellation progress:(void (^)(NSString *))progress completion:(void (^)(WQMAppScanResult *))completion
{
    [self scanWithCancellation:cancellation progress:progress partial:nil completion:completion];
}

- (void)scanWithCancellation:(WQScanCancellation *)cancellation
                    progress:(void (^_Nullable)(NSString *status))progress
                     partial:(void (^_Nullable)(NSArray<WQMAppModel *> *apps))partial
                  completion:(void (^)(WQMAppScanResult *result))completion
{
    [WQMAppScanner setHomeScanInProgress:YES];
    dispatch_async(WQMScanQueue(), ^{
        void (^finish)(WQMAppScanResult *) = ^(WQMAppScanResult *result) {
            [WQMAppScanner setHomeScanInProgress:NO];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
        };
        void (^report)(NSString *) = ^(NSString *status) {
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
        };

        void (^publish)(NSArray *) = ^(NSArray *apps) {
            if (!partial || cancellation.cancelled) return;
            NSMutableArray *copies = [NSMutableArray new];
            for (WQMAppModel *app in apps) [copies addObject:[app snapshotCopy]];
            dispatch_async(dispatch_get_main_queue(), ^{ if (!cancellation.cancelled) partial(copies); });
        };
        WQMAppScanResult *result = [WQMAppScanResult new];
        report(WQML(@"SCAN_FINDING_CONTAINERS", @"正在查找 App 容器…"));
        WQMScanDiagStart(0);
        WQM_PERF_BEGIN(perfScan);
        WQM_PERF_BEGIN(perfStage);


        NSArray<NSString *> *containers = wq_enumerate(kWQMAppDataRoot, 0, cancellation,
            ^(int64_t done, int64_t total, NSUInteger found) {
                NSString *status = total > 0
                    ? [NSString stringWithFormat:WQML(@"SCAN_FINDING_PROGRESS", @"正在查找 App… %lld%%"),
                       (long long)(done * 100 / total)]
                    : [NSString stringWithFormat:WQML(@"SCAN_FINDING_FOUND", @"正在查找 App… 已找到 %lu 个"),
                       (unsigned long)found];
                report(status);
            });
        WQM_PERF_END(perfStage, @"apps.enumerate", @"%lu containers", (unsigned long)containers.count);

        if (cancellation.isCancelled) {
            result.cancelled = YES;
            result.status = WQML(@"SCAN_CANCELLED", @"扫描已取消");
            WQMScanDiagStop(@"cancelled after enumerate");
            finish(result);
            return;
        }

        if (!containers) {
            result.fullScanDeclined = wq_full_scan_was_declined();
            // On an iOS build that closed the way in, say so: an empty list there is not a fault.
            result.status = wq_worse_query_patched()
                ? WQML(@"SCAN_SYSTEM_PATCHED", @"这个 iOS 版本已不允许 WQManager 读取其他 App 的数据，所以找不到 App。")
                : result.fullScanDeclined
                ? WQML(@"SCAN_DATABASE_UNAVAILABLE",
                       @"未找到可用的 App 数据库；本阶段不启动耗时的全盘扫描。")
                : WQML(@"SCAN_ENUMERATION_FAILED", @"无法枚举 App 容器，请查看日志或稍后重试。");
            WQMScanDiagStop(@"no containers");
            finish(result);
            return;
        }

        report(WQML(@"SCAN_READING_NAMES", @"正在读取 App 名称…"));
        WQM_PERF_RESTART(perfStage);
        BOOL namesWereLoaded = wq_display_names_loaded();
        // Only the explicit refresh action invalidates the miss cache; an
        // ordinary scan keeps it, so a complete earlier miss is not
        // re-searched on every scan.
        if (!namesWereLoaded) wq_load_display_names();
        WQM_PERF_END(perfStage, @"apps.names", @"%@", namesWereLoaded ? @"already loaded" : @"loaded now");
        (void)namesWereLoaded;
        WQM_PERF_RESTART(perfStage);

        WQMScanDiagSetStage(0, @"loop");
        WQMScanDiagAppend([NSString stringWithFormat:@"enumerated=%lu\n",
                           (unsigned long)containers.count]);
        NSMutableArray<WQMAppModel *> *apps = [NSMutableArray arrayWithCapacity:containers.count];
        NSMutableArray<WQMAppModel *> *deferred = [NSMutableArray new];
        NSUInteger limited = 0;
        // Several apps are read at once (WQMScanWidth): the grant, label and size of
        // one app do not depend on another's. Everything shared below is changed
        // under `gate`; the list is still sorted at the end.
        NSObject *gate = [NSObject new];
        __block NSUInteger reached = 0;
        __block BOOL stopped = NO;
        NSUInteger width = WQMScanWidth();
        BOOL (^shouldStop)(void) = ^BOOL {
            if (cancellation.isCancelled) return YES;
            @synchronized (gate) { return stopped; }
        };

        WQMRunConcurrently(containers.count, width, QOS_CLASS_USER_INITIATED, shouldStop, ^(NSUInteger offset) {
            NSString *container = containers[offset];
            NSUInteger index = offset + 1;
            NSUInteger position;
            @synchronized (gate) { position = ++reached; }
            report([NSString stringWithFormat:WQML(@"SCAN_READING_PROGRESS", @"正在读取 %lu/%lu…"),
                    (unsigned long)position, (unsigned long)containers.count]);

            // Watchdog: one container hung in grant/label/measure must not
            // hold the whole scan. After ~10 s it is listed as restricted
            // and the rest proceed; the abandoned work discards its result.
            NSObject *itemGate = [NSObject new];
            __block BOOL itemFinished = NO;
            __block BOOL itemAbandoned = NO;
            dispatch_semaphore_t itemDone = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            WQM_PERF_BEGIN(perfItem);
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            WQMScanDiagAppend([NSString stringWithFormat:@"enter %lu/%lu %@\n",
                               (unsigned long)index, (unsigned long)containers.count,
                               container.lastPathComponent]);
            WQMScanDiagSetStage(index, @"grant");
            BOOL granted = wq_grant_acquire(container);
            CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
            WQMScanDiagSetStage(index, @"label");
            NSString *bundleID = wq_container_label(container);
            CFAbsoluteTime t2 = CFAbsoluteTimeGetCurrent();
            if (!WQMBundleIdentifierLooksValid(bundleID)) bundleID = nil;

            struct stat identity = {0};
            BOOL hasIdentity = granted && wq_stat(container, &identity) && S_ISDIR(identity.st_mode);
            NSString *name = bundleID.length
                ? (wq_display_name(bundleID) ?: bundleID)
                : WQML(@"UNKNOWN_CONTAINER", @"未知容器");

            WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:bundleID ?: @""
                                                                  displayName:name
                                                                containerPath:container
                                                                     dataSize:0];
            app.accessAvailable = granted;
            app.identityKnown = hasIdentity;
            app.containerDevice = hasIdentity ? identity.st_dev : 0;
            app.containerInode = hasIdentity ? identity.st_ino : 0;

            unsigned long long bytes = 0;
            BOOL overBudget = NO;
            WQMScanDiagSetStage(index, @"measure");
            if (granted && hasIdentity) {
                // Time only: with bulk listing the largest containers measured on a
                // device take under 0.7 s, while 12,000 entries was hit by every large
                // app, which then measured from scratch again in the deferred pass
                // (docs/SCAN_INDEX_PLAN.md §9.7). A container still going after 1.5 s
                // is left to the deferred pass, so it cannot hold up the list.
                WQMeasureBudget budget = { .maxEntries = 0, .maxSeconds = 1.5 };
                WQMeasureResult measured = wq_measure_tree_budgeted(container, cancellation, &bytes, budget);
                if (measured == WQMeasureResultCancelled) {
                    wq_grant_release(container);
                    @synchronized (gate) { stopped = YES; }
                    dispatch_semaphore_signal(itemDone);
                    return;
                }
                app.dataSize = bytes;
                app.sizeKnown = measured == WQMeasureResultKnown;
                // Huge or badly fragmented trees are measured after the quick
                // pass so one container cannot stall the whole scan.
                overBudget = measured == WQMeasureResultBudgetExceeded;
            } else {
                app.sizeKnown = NO;
            }
            // Holding one sandbox extension per app makes the kernel release
            // and re-query tokens once the LRU limit is reached, which stalls
            // large scans. The measurement is done, so give the token back.
            CFAbsoluteTime t3 = CFAbsoluteTimeGetCurrent();
            WQMScanDiagSetStage(index, @"drop");
            if (granted) wq_grant_release(container);
            WQMScanDiagAppend([NSString stringWithFormat:
                @"%lu/%lu grant=%.0fms label=%.0fms measure=%.0fms ok=%d %@\n",
                (unsigned long)index, (unsigned long)containers.count,
                (t1 - t0) * 1000.0, (t2 - t1) * 1000.0, (t3 - t2) * 1000.0,
                granted, container.lastPathComponent]);
            WQM_PERF_ITEM(perfItem, @"apps.quick", bundleID ?: container.lastPathComponent,
                          @"grant %.0f label %.0f measure %.0f ms, %llu bytes%@",
                          (t1 - t0) * 1000.0, (t2 - t1) * 1000.0, (t3 - t2) * 1000.0, bytes,
                          overBudget ? @", over budget" : @"");
            @synchronized (itemGate) {
                if (itemAbandoned) { dispatch_semaphore_signal(itemDone); return; }
                itemFinished = YES;
            }
            @synchronized (gate) {
                [apps addObject:app];
                if (overBudget) [deferred addObject:app];
                if (apps.count % 12 == 0) publish([apps copy]);
            }
            dispatch_semaphore_signal(itemDone);
            });
            if (dispatch_semaphore_wait(itemDone,
                    dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
                BOOL abandon = NO;
                @synchronized (itemGate) {
                    if (!itemFinished) { itemAbandoned = YES; abandon = YES; }
                }
                if (abandon) {
                    WQMAppModel *limitedApp = [[WQMAppModel alloc]
                        initWithBundleIdentifier:@""
                                     displayName:WQML(@"UNKNOWN_CONTAINER", @"未知容器")
                                   containerPath:container
                                        dataSize:0];
                    limitedApp.accessAvailable = NO;
                    limitedApp.identityKnown = NO;
                    limitedApp.sizeKnown = NO;
                    @synchronized (gate) {
                        [apps addObject:limitedApp];
                        if (apps.count % 12 == 0) publish([apps copy]);
                    }
                }
            }
        });
        if (cancellation.isCancelled || stopped) result.cancelled = YES;
        WQM_PERF_FLUSH(perfStage, @"apps.quick", @"%lu apps, %lu over budget, %lu at a time",
                       (unsigned long)apps.count, (unsigned long)deferred.count, (unsigned long)width);
        publish([apps copy]);

        WQM_PERF_RESTART(perfStage);
        if (!result.cancelled && deferred.count > 0) {
            __block NSUInteger done = 0;
            NSArray<WQMAppModel *> *large = [deferred copy];
            WQMRunConcurrently(large.count, width, QOS_CLASS_USER_INITIATED, shouldStop, ^(NSUInteger offset) {
                WQMAppModel *app = large[offset];
                NSUInteger position;
                @synchronized (gate) { position = ++done; }
                report([NSString stringWithFormat:
                        WQML(@"SCAN_DEFERRED_PROGRESS", @"正在统计大型 App %lu/%lu…"),
                        (unsigned long)position, (unsigned long)large.count]);
                // Same ~10 s watchdog as the quick pass: a hung large
                // container keeps its partial size, marked not fully known.
                dispatch_semaphore_t itemDone = dispatch_semaphore_create(0);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                WQM_PERF_BEGIN(perfItem);
                NSString *path = app.containerPath;
                BOOL borrowed = path.length && wq_grant_acquire(path);
                if (borrowed) {
                    unsigned long long bytes = 0;
                    WQMeasureResult measured = wq_measure_tree(path, cancellation, &bytes);
                    wq_grant_release(path);
                    if (measured == WQMeasureResultCancelled) {
                        @synchronized (gate) { stopped = YES; }
                        dispatch_semaphore_signal(itemDone);
                        return;
                    }
                    app.dataSize = bytes;
                    app.sizeKnown = measured != WQMeasureResultLimited;
                }
                WQM_PERF_ITEM(perfItem, @"apps.deferred", app.bundleIdentifier, @"%llu bytes", app.dataSize);
                @synchronized (gate) { publish([apps copy]); }
                dispatch_semaphore_signal(itemDone);
                });
                if (dispatch_semaphore_wait(itemDone,
                        dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
                    app.sizeKnown = NO;
                }
            });
            if (cancellation.isCancelled || stopped) result.cancelled = YES;
            WQM_PERF_FLUSH(perfStage, @"apps.deferred", @"%lu apps", (unsigned long)done);
        }

        for (WQMAppModel *app in apps) {
            if (!app.accessAvailable || !app.bundleIdentifier.length ||
                !app.identityKnown || !app.sizeKnown) limited++;
        }

        if (result.cancelled) {
            result.status = WQML(@"SCAN_CANCELLED", @"扫描已取消");
        } else {
            [apps sortUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
                if (!a.sizeKnown && b.sizeKnown) return NSOrderedDescending;
                if (a.sizeKnown && !b.sizeKnown) return NSOrderedAscending;
                if (a.dataSize == b.dataSize) {
                    return [a.displayName localizedStandardCompare:b.displayName];
                }
                return a.dataSize > b.dataSize ? NSOrderedAscending : NSOrderedDescending;
            }];
            result.apps = [apps copy];
            result.limitedCount = limited;
            if (limited > 0 && wq_worse_query_patched()) {
                result.status = [NSString stringWithFormat:
                                 WQML(@"SCAN_LIMITED_PATCHED_STATUS",
                                      @"%lu 个 App · 这个 iOS 版本已不允许读取它们的数据"),
                                 (unsigned long)apps.count];
            } else if (limited > 0) {
                result.status = [NSString stringWithFormat:
                                 WQML(@"SCAN_LIMITED_STATUS",
                                      @"%lu 个 App · %lu 个项目的访问、身份或大小受限"),
                                 (unsigned long)apps.count, (unsigned long)limited];
            } else {
                result.status = [NSString stringWithFormat:WQML(@"APP_COUNT", @"%lu 个 App"),
                                 (unsigned long)apps.count];
            }
        }

        WQM_PERF_END(perfScan, @"apps.scan", @"%lu apps, %lu limited%@", (unsigned long)apps.count,
                     (unsigned long)limited, result.cancelled ? @", cancelled" : @"");
        WQMScanDiagStop(result.cancelled ? @"cancelled" : @"done");
        // Cancellation may arrive after the worker finishes but before delivery.
        if (cancellation.cancelled) { result.cancelled = YES; result.apps = @[]; }
        finish(result);
    });
}

@end

