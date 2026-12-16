#import "WQMAppScanner.h"
#import "WQMFixtureNames.h"
#import "WQMScanConcurrency.h"
#import "WQMPerf.h"
#import "WQMScanHistory.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"
#import "WQMContainerAccess.h"

#import <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *const kWQMAppDataRoot = @"/private/var/mobile/Containers/Data/Application";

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

#if DEBUG
static void WQMWriteSparseFile(NSString *path, unsigned long long bytes)
{
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager createDirectoryAtPath:path.stringByDeletingLastPathComponent
       withIntermediateDirectories:YES attributes:nil error:nil];
    [manager createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    [handle truncateFileAtOffset:bytes];
    [handle closeFile];
}

// A synthetic container so the space lens has something to draw in the
// simulator, where no real app container can be read.
static NSString *WQMSeedContainerFixture(void)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainerFixture"];
    if ([NSFileManager.defaultManager fileExistsAtPath:root]) return root;
    unsigned long long GB = 1024ULL * 1024ULL * 1024ULL;
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Documents/Work Files/chat.db"], 2.4 * GB);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Documents/Work Files/video/2026-11.mp4"], 2.1 * GB);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Documents/Download/books.epub"], 620 * 1024 * 1024);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Library/WorkMedia/video/moments.mp4"], 4.3 * GB);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Library/WorkMedia/image/stickers.zip"], 1.5 * GB);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Library/Caches/player.buffer"], 1.1 * GB);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"Library/Preferences/com.example.social.plist"], 12 * 1024);
    WQMWriteSparseFile([root stringByAppendingPathComponent:@"tmp/upload.part"], 780 * 1024 * 1024);
    NSString *json = @"{\n  \"account\": \"wx_1024\",\n  \"nickname\": \"木木\",\n  \"theme\": \"dark\",\n"
                      "  \"sync\": { \"enabled\": true, \"interval\": 30, \"lastAt\": \"2026-11-13T09:29:00Z\" },\n"
                      "  \"folders\": [\"Documents\", \"Library\", \"tmp\"],\n  \"version\": 8\n}\n";
    [json writeToFile:[root stringByAppendingPathComponent:@"Documents/settings.json"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSData *png = [[NSData alloc] initWithBase64EncodedString:@"iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAYAAABXAvmHAAAATUlEQVR4nO3PAQnAMBDAwPqrkgmcu0EnIw+9wAnIWpIkaWDP3mcSA7X7Btb7nVEM1AzUDNQM1AzUDNQM1AzUDNQM1AzUDNTuG5Ak3dAPBFDy933JBvYAAAAASUVORK5CYII=" options:0];
    [png writeToFile:[root stringByAppendingPathComponent:@"Documents/avatar.png"] atomically:YES];
    return root;
}
#endif

static dispatch_queue_t WQMScanQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("mumu.wqmanager.scan", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

@implementation WQMAppScanner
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
    dispatch_async(WQMScanQueue(), ^{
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

#if DEBUG
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
            // A deliberately slow fixture run, so UI tests can leave the tab
            // mid-scan and prove the scan is not aborted by navigation.
            NSTimeInterval slowScan =
                [NSProcessInfo.processInfo.environment[@"WQM_UI_SLOW_SCAN"] doubleValue];
            // Report once and then stay quiet: a progress callback ten times a
            // second keeps the main thread churning, and XCUITest then refuses
            // to tap anything until the operation ends — the exact interaction
            // these tests need to perform mid-scan.
            report(WQML(@"SCANNING_APPS", @"正在扫描"));
            for (NSTimeInterval elapsed = 0; elapsed < slowScan; elapsed += 0.1) {
                if (cancellation.isCancelled) {
                    result.cancelled = YES;
                    completion(result);
                    return;
                }
                [NSThread sleepForTimeInterval:0.1];
            }
            NSArray<NSArray *> *fixtures = @[
                @[@"社交", @"com.example.social", @(12884901888ULL)],
                @[@"照片", @"com.apple.mobileslideshow", @(8697308774ULL)],
                @[@"剪辑", @"com.example.editor", @(4939212390ULL)],
                @[@"短视频", @"com.example.video", @(3758096384ULL)],
                @[@"文件", @"com.apple.DocumentsApp", @(2473901162ULL)],
            ];
            NSMutableArray<WQMAppModel *> *apps = [NSMutableArray new];
            BOOL limitedFixture =
                [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES_LIMITED"] boolValue];
            for (NSArray *fixture in fixtures) {
                WQMAppModel *app = [[WQMAppModel alloc]
                    initWithBundleIdentifier:fixture[1]
                                displayName:WQMFixtureName(fixture[0])
                              containerPath:(apps.count == 0
                                             ? WQMSeedContainerFixture()
                                             : [@"/private/var/mobile/Containers/Data/Application/"
                                                stringByAppendingString:NSUUID.UUID.UUIDString])
                                   dataSize:[fixture[2] unsignedLongLongValue]];
                app.accessAvailable = YES;
                app.identityKnown = YES;
                app.containerDevice = 1;
                app.containerInode = 1;
                struct stat fixtureIdentity;
                if (apps.count == 0 && lstat(app.containerPath.fileSystemRepresentation, &fixtureIdentity) == 0) {
                    app.containerDevice = fixtureIdentity.st_dev;
                    app.containerInode = fixtureIdentity.st_ino;
                }
                if (limitedFixture && apps.count == 1) {
                    app.accessAvailable = NO;
                    app.identityKnown = NO;
                    app.sizeKnown = NO;
                    app.dataSize = 0;
                }
                [apps addObject:app];
            }
            // A fixture run must not inherit the history a previous run left in
            // the container: the same six seeded samples are what makes the trend
            // chart and its delta predictable.
            static BOOL resetFixtureHistory;
            if (!resetFixtureHistory) {
                resetFixtureHistory = YES;
                [WQMScanHistory resetHistory];
            }
            if ((NSProcessInfo.processInfo.environment[@"WQM_UI_FEATURE"].length ||
                 [NSProcessInfo.processInfo.environment[@"WQM_UI_GROWTH_HISTORY"] boolValue]) &&
                [WQMScanHistory samplesForApp:apps.firstObject].count == 0) {
                WQMAppModel *first = apps.firstObject;
                unsigned long long original = first.dataSize;
                for (NSUInteger index = 0; index < 6; index++) {
                    first.dataSize = original - (6 - index) * 100ULL * 1024 * 1024;
                    // Keep the arithmetic in floating point: `-3600 * (6 - index)` mixes
                    // a signed literal with an unsigned count and wraps into a date
                    // far past 2038, which the plist writer then cannot serialise.
                    NSTimeInterval offset = -3600.0 * (NSTimeInterval)(6 - index);
                    [WQMScanHistory recordApps:apps atDate:[NSDate dateWithTimeIntervalSinceNow:offset]];
                }
                first.dataSize = original;
            }
            result.apps = apps;
            result.limitedCount = limitedFixture ? 1 : 0;
            result.status = limitedFixture
                ? [NSString stringWithFormat:
                   WQML(@"SCAN_LIMITED_STATUS",
                        @"%lu 个 App · %lu 个项目的访问、身份或大小受限"),
                   (unsigned long)apps.count, 1UL]
                : [NSString stringWithFormat:
                   WQML(@"SCAN_FIXTURE_STATUS", @"%lu 个 App · UI 测试数据"),
                   (unsigned long)apps.count];
            WQMScanDiagStop(@"fixtures");
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ completion(result); });
            return;
        }
#endif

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
            dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
            return;
        }

        if (!containers) {
            result.fullScanDeclined = wq_full_scan_was_declined();
            result.status = result.fullScanDeclined
                ? WQML(@"SCAN_DATABASE_UNAVAILABLE",
                       @"未找到可用的 App 数据库；本阶段不启动耗时的全盘扫描。")
                : WQML(@"SCAN_ENUMERATION_FAILED", @"无法枚举 App 容器，请查看日志或稍后重试。");
            WQMScanDiagStop(@"no containers");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
            return;
        }

        report(WQML(@"SCAN_READING_NAMES", @"正在读取 App 名称…"));
        WQM_PERF_RESTART(perfStage);
        BOOL namesWereLoaded = wq_display_names_loaded();
        if (!namesWereLoaded) wq_load_display_names();
        WQM_PERF_END(perfStage, @"apps.names", @"%@", namesWereLoaded ? @"already loaded" : @"loaded now");
        (void)namesWereLoaded;
        WQM_PERF_RESTART(perfStage);

        NSString *home = [NSHomeDirectory() stringByResolvingSymlinksInPath];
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
            if ([[container stringByResolvingSymlinksInPath] isEqualToString:home]) return;
            NSUInteger position;
            @synchronized (gate) { position = ++reached; }
            report([NSString stringWithFormat:WQML(@"SCAN_READING_PROGRESS", @"正在读取 %lu/%lu…"),
                    (unsigned long)position, (unsigned long)containers.count]);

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
            @synchronized (gate) {
                [apps addObject:app];
                if (overBudget) [deferred addObject:app];
                if (apps.count % 12 == 0) publish([apps copy]);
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
                WQM_PERF_BEGIN(perfItem);
                NSString *path = app.containerPath;
                BOOL borrowed = path.length && wq_grant_acquire(path);
                if (borrowed) {
                    unsigned long long bytes = 0;
                    WQMeasureResult measured = wq_measure_tree(path, cancellation, &bytes);
                    wq_grant_release(path);
                    if (measured == WQMeasureResultCancelled) {
                        @synchronized (gate) { stopped = YES; }
                        return;
                    }
                    app.dataSize = bytes;
                    app.sizeKnown = measured != WQMeasureResultLimited;
                }
                WQM_PERF_ITEM(perfItem, @"apps.deferred", app.bundleIdentifier, @"%llu bytes", app.dataSize);
                @synchronized (gate) { publish([apps copy]); }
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
            if (limited > 0) {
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
        dispatch_async(dispatch_get_main_queue(), ^{
            // Cancellation may arrive after the worker finishes but before delivery.
            if (cancellation.cancelled) { result.cancelled = YES; result.apps = @[]; }
            completion(result);
        });
    });
}

@end

