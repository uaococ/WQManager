//
//  WQMContainerOverviewService.m
//  WQManager
//

#import "WQMContainerOverviewService.h"
#import "WQMPerf.h"
#import "WQAccessSafety.h"
#import "WQLaunchServices.h"

#import <Security/Security.h>
#import <dlfcn.h>

// SecTask is not in the public SDK headers; WQAccess.m declares the same pair.
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

/// Budgets are per container, not per device: the overview is an inventory,
/// not an audit. Anything larger is reported as a lower bound instead of a
/// wrong number.
// Extensions are normally small. A large budget for each of them would freeze
// the screen on a device with a dozen of them.
static const unsigned long WQMContainerExtensionMeasureMaxEntries = 60000;
static const double WQMContainerExtensionMeasureMaxSeconds = 4.0;

/// A device can carry hundreds of App Group containers. Measuring each one with
/// the shared-container budget would take minutes, so groups get a smaller
/// per-container budget and a shared deadline; anything past it is listed as not
/// measured rather than as unreadable.
static const unsigned long WQMContainerGroupMaxCount = 400;
static const unsigned long WQMContainerGroupMeasureMaxEntries = 20000;
static const double WQMContainerGroupMeasureMaxSeconds = 1.5;
static const double WQMContainerGroupMeasureDeadlineSeconds = 20.0;


@interface WQMContainerOverviewResult ()
@property (nonatomic, strong) WQMContainerOverview *overview;
@property (nonatomic) WQMContainerSource sources;
@property (nonatomic) BOOL cancelled;
@property (nonatomic) BOOL appGroupEntitled;
@property (nonatomic, copy) NSArray<NSString *> *entitlementGroups;
@property (nonatomic) BOOL truncatedGroups;
@property (nonatomic) NSUInteger limitedSizeCount;
@property (nonatomic, copy, nullable) NSString *failureText;
@end

@implementation WQMContainerOverviewResult

- (instancetype)init
{
    if ((self = [super init])) {
        _overview = [WQMContainerOverviewBuilder.new build];
    }
    return self;
}

@end

#if DEBUG
// Synthetic containers for the simulator: no real App Group container can be
// read there, and the overview UI still has to show every ownership state.
static void WQMWriteFixtureFile(NSString *path, NSString *text)
{
    [NSFileManager.defaultManager createFileAtPath:path
                                          contents:[text dataUsingEncoding:NSUTF8StringEncoding]
                                        attributes:nil];
}

static NSDictionary<NSString *, NSString *> *WQMSeedContainerOverviewFixtures(void)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainersFixture"];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *folders = @[
        @"own/Documents", @"own/Library/Caches",
        @"family/Documents", @"family/Library/Preferences", @"family/tmp",
        @"appxin/Documents", @"appxin/share/Documents",
    ];
    for (NSString *folder in folders) {
        [manager createDirectoryAtPath:[root stringByAppendingPathComponent:folder]
           withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"own/Documents/settings.json"],
                        @"{\"version\": 1, \"shared\": false}\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"own/Library/Caches/index.cache"], @"cache\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"family/Documents/plan.db"], @"family data\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"family/Documents/notes.txt"], @"shared by two apps\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"family/Library/Preferences/group.com.example.family.plist"], @"prefs\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"family/tmp/upload.part"], @"partial\n");
    WQMWriteFixtureFile([root stringByAppendingPathComponent:@"appxin/share/Documents/export.log"], @"extension export\n");
    return @{
        @"own": [root stringByAppendingPathComponent:@"own"],
        @"family": [root stringByAppendingPathComponent:@"family"],
        @"app": [root stringByAppendingPathComponent:@"appxin"],
        @"extension": [root stringByAppendingPathComponent:@"appxin/share"],
    };
}
#endif

@implementation WQMContainerOverviewService

- (void)buildWithCancellation:(WQScanCancellation *)cancellation
                     progress:(void (^)(NSString *stage))progress
                   completion:(void (^)(WQMContainerOverviewResult *result))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfBuild);
        WQMContainerOverviewResult *result = [self buildSynchronouslyWithCancellation:cancellation
                                                                             progress:progress];
        WQM_PERF_END(perfBuild, @"containers.overview", @"%@", cancellation.isCancelled ? @"cancelled" : @"done");
        if (completion) completion(result);
    });
}

- (WQMContainerOverviewResult *)buildSynchronouslyWithCancellation:(WQScanCancellation *)cancellation
                                                          progress:(void (^)(NSString *stage))progress
{
    WQMContainerOverviewResult *result = [WQMContainerOverviewResult new];
    void (^report)(NSString *) = ^(NSString *stage) { if (progress) progress(stage); };
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
        report(@"launchservices");
        return [self fixtureResult];
    }
#endif


    report(@"launchservices");
    if (!wq_display_names_loaded()) wq_load_display_names();

    NSMutableDictionary<NSString *, NSString *> *apps = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *extensions = [NSMutableDictionary dictionary];
    NSMutableArray<WQMContainerObservation *> *observations = [NSMutableArray array];
    NSMutableOrderedSet<NSString *> *observedGroupPaths = [NSMutableOrderedSet orderedSet];

    NSArray<NSString *> *lsPaths = wq_ls_container_paths(nil);
    if (lsPaths.count) result.sources |= WQMContainerSourceLaunchServices;
    NSUInteger index = 0;
    for (NSString *path in lsPaths) {
        if (cancellation.isCancelled) { result.cancelled = YES; break; }
        if ((++index % 64) == 0) report(@"launchservices");
        NSString *canonical = WQCanonicalVarPath(path);
        if (!canonical.length) continue;
        NSString *bundleID = wq_bundle_id_for_container(canonical);
        if (!bundleID.length) continue;
        if ([canonical containsString:@"/Data/PluginKitPlugin/"]) {
            extensions[bundleID] = canonical;
        } else if ([canonical containsString:@"/Data/Application/"]) {
            apps[bundleID] = canonical;
        } else if ([canonical containsString:@"/Shared/AppGroup/"]) {
            // The database names the path but does not say whose it is; the
            // identifier is read from the container itself below.
            [observedGroupPaths addObject:canonical];
        }
    }
    result.entitlementGroups = wq_own_app_group_identifiers();
    report(@"query");
    NSDictionary<NSString *, NSString *> *queriedGroups = wq_app_group_container_map();
    if (queriedGroups.count) result.sources |= WQMContainerSourceContainerQuery;
    [queriedGroups enumerateKeysAndObjectsUsingBlock:^(NSString *path, NSString *identifier, BOOL *stop) {
        [observedGroupPaths addObject:path];
    }];

    // Own group: the profile decides which groups this build owns. `wq_app_group`
    // returns the identifier, not a path, so the container URL is what turns it
    // into a directory the rest of this file can stat and list.
    NSArray<NSString *> *ownGroupNames = wq_own_app_group_identifiers();
    NSString *ownGroupIdentifier = wq_app_group();
    if (!ownGroupIdentifier.length && ownGroupNames.count) ownGroupIdentifier = ownGroupNames.firstObject;
    NSString *ownGroupPath = ownGroupIdentifier.length
        ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:ownGroupIdentifier].path
        : nil;
    NSString *ownGroupID = nil;
    NSString *ownGroupCanonical = nil;
    if (ownGroupPath.length) {
        NSString *canonical = WQCanonicalVarPath(ownGroupPath);
        ownGroupCanonical = canonical;
        ownGroupID = ownGroupIdentifier;
        if (!ownGroupID.length) ownGroupID = queriedGroups[canonical];
        if (!ownGroupID.length) ownGroupID = wq_container_label(canonical);
        if (!ownGroupID.length && ownGroupNames.count == 1) ownGroupID = ownGroupNames.firstObject;
        if (ownGroupID.length) result.sources |= WQMContainerSourceOwnEntitlement;
    }
    result.appGroupEntitled = ownGroupNames.count > 0 || ownGroupPath.length > 0;

    // Every App Group container this process can enumerate, not just its own.
    // The parent directory answers on this runtime (a token is issued for it the
    // same way as for any container), and the LaunchServices database names the
    // groups of installed apps, so the two sets are merged. Only the own group's
    // ownership is provable; the rest stay unknown on purpose.
    NSMutableOrderedSet<NSString *> *groupPaths = [NSMutableOrderedSet orderedSet];
    NSString *groupListError = nil;
    NSString *groupParent = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSArray<NSString *> *listedGroups = wq_list(groupParent, &groupListError);
    for (NSString *entry in listedGroups) {
        // The listing answers with container names; the containers themselves
        // are the subdirectories of the parent.
        NSString *path = entry.isAbsolutePath ? entry : [groupParent stringByAppendingPathComponent:entry];
        NSString *canonical = WQCanonicalVarPath(path);
        if (canonical.length) [groupPaths addObject:canonical];
    }
    for (NSString *path in observedGroupPaths) {
        NSString *canonical = WQCanonicalVarPath(path);
        if (canonical.length) [groupPaths addObject:canonical];
    }
    if (ownGroupCanonical.length) [groupPaths addObject:ownGroupCanonical];
    if (groupPaths.count > WQMContainerGroupMaxCount) {
        // A device with hundreds of groups must still open quickly: the list is
        // an inventory, and a truncated one says so instead of pretending.
        NSMutableOrderedSet<NSString *> *kept = [NSMutableOrderedSet orderedSet];
        if (ownGroupCanonical.length) [kept addObject:ownGroupCanonical];
        for (NSString *path in groupPaths) {
            if (kept.count >= WQMContainerGroupMaxCount) break;
            [kept addObject:path];
        }
        groupPaths = kept;
        result.truncatedGroups = YES;
    }

    report(@"identify");
    for (NSString *path in groupPaths) {
        if (cancellation.isCancelled) { result.cancelled = YES; break; }
        NSString *identifier = queriedGroups[path];
        if (!identifier.length) identifier = wq_container_label(path);
        if (!identifier.length) {
            // Telegram's group container carries no readable identifier on
            // this runtime; its telegram-data directory names it.
            struct stat telegramStat;
            if (wq_stat([path stringByAppendingPathComponent:@"telegram-data"], &telegramStat) &&
                S_ISDIR(telegramStat.st_mode))
                identifier = @"group.ph.telegra.Telegraph";
        }
        if (!identifier.length && [path isEqualToString:ownGroupCanonical]) identifier = ownGroupID;
        WQMContainerObservation *observation =
            [WQMContainerObservation observationWithPath:path identifier:identifier
                                               sizeBytes:0 sizeKnown:NO readable:NO
                                                  device:0 inode:0];
        [observations addObject:observation];
    }

    // Identifiers are known before any measuring: write the evidence here so a
    // slow device measurement cannot hide why a build reported no group.
    [self writeDiagnosticReportForResult:result observations:observations
                                 ownPath:ownGroupPath canonical:ownGroupCanonical
                                  groups:ownGroupNames];

    report(@"measure");
    NSMutableArray<WQMContainerObservation *> *measured = [NSMutableArray array];
    NSDate *groupDeadline = [NSDate dateWithTimeIntervalSinceNow:WQMContainerGroupMeasureDeadlineSeconds];
    for (WQMContainerObservation *observation in observations) {
        if (cancellation.isCancelled) { result.cancelled = YES; break; }
        if ([groupDeadline timeIntervalSinceNow] <= 0) {
            // Out of time: keep the container, say its size was not measured.
            [measured addObject:
                [WQMContainerObservation observationWithPath:observation.path
                                                   identifier:observation.identifier
                                                    sizeBytes:0 sizeKnown:NO readable:NO
                                                       device:0 inode:0]];
            continue;
        }
        struct stat st;
        BOOL exists = wq_stat(observation.path, &st);
        unsigned long long bytes = 0;
        WQMeasureResult measuredResult = WQMeasureResultMissing;
        if (exists && S_ISDIR(st.st_mode)) {
            WQMeasureBudget budget = { WQMContainerGroupMeasureMaxEntries,
                                       WQMContainerGroupMeasureMaxSeconds };
            measuredResult = wq_measure_tree_budgeted(observation.path, cancellation, &bytes, budget);
            if (measuredResult != WQMeasureResultKnown && !cancellation.isCancelled) {
                // A huge container (Telegram) blows the per-group budget and
                // the bulk walk can return nothing; measuring child by child
                // grants each subtree and gets the real total.
                WQMeasureResult childResult = WQMeasureResultMissing;
                WQMeasureBudget unlimited = {0, 0};
                NSArray<NSDictionary<NSString *, id> *> *children =
                    wq_measure_children(observation.path, cancellation, unlimited, &childResult);
                if (children.count) {
                    unsigned long long childBytes = 0;
                    for (NSDictionary<NSString *, id> *child in children)
                        childBytes += [child[WQChildBytesKey] unsignedLongLongValue];
                    if (childBytes > bytes) bytes = childBytes;
                    if (childResult == WQMeasureResultKnown) measuredResult = WQMeasureResultKnown;
                    else if (bytes > 0 && measuredResult == WQMeasureResultMissing)
                        measuredResult = WQMeasureResultLimited;
                }
            }
        }
        if (measuredResult == WQMeasureResultCancelled) { result.cancelled = YES; break; }
        BOOL readable = exists && measuredResult != WQMeasureResultMissing;
        BOOL sizeKnown = measuredResult == WQMeasureResultKnown;
        if (measuredResult == WQMeasureResultLimited || measuredResult == WQMeasureResultBudgetExceeded) {
            result.limitedSizeCount += 1;
        }
        [measured addObject:
            [WQMContainerObservation observationWithPath:observation.path
                                               identifier:observation.identifier
                                                sizeBytes:bytes
                                                sizeKnown:sizeKnown
                                                 readable:readable
                                                   device:exists ? (unsigned long long)st.st_dev : 0
                                                    inode:exists ? (unsigned long long)st.st_ino : 0]];
        // Keep the process far below the kernel's extension limit: every
        // container here was only needed for its identifier and size.
        wq_drop_grant(observation.path);
    }

    // Extensions are containers too; measuring them keeps "unreadable" a fact
    // rather than an assumption about a path we never opened.
    NSMutableArray<WQMContainerObservation *> *measuredExtensions = [NSMutableArray array];
    for (NSString *extensionID in extensions) {
        if (cancellation.isCancelled) { result.cancelled = YES; break; }
        NSString *path = extensions[extensionID];
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        unsigned long long bytes = 0;
        WQMeasureResult measuredResult = WQMeasureResultMissing;
        if (exists && S_ISDIR(st.st_mode)) {
            WQMeasureBudget budget = { WQMContainerExtensionMeasureMaxEntries,
                                       WQMContainerExtensionMeasureMaxSeconds };
            measuredResult = wq_measure_tree_budgeted(path, cancellation, &bytes, budget);
        }
        if (measuredResult == WQMeasureResultCancelled) { result.cancelled = YES; break; }
        if (measuredResult == WQMeasureResultLimited || measuredResult == WQMeasureResultBudgetExceeded) {
            result.limitedSizeCount += 1;
        }
        [measuredExtensions addObject:
            [WQMContainerObservation observationWithPath:path
                                               identifier:extensionID
                                                sizeBytes:bytes
                                               sizeKnown:measuredResult == WQMeasureResultKnown
                                                 readable:exists && measuredResult != WQMeasureResultMissing
                                                   device:exists ? (unsigned long long)st.st_dev : 0
                                                    inode:exists ? (unsigned long long)st.st_ino : 0]];
        wq_drop_grant(path);
    }

    WQMContainerOverviewBuilder *builder = [WQMContainerOverviewBuilder new];
    builder.applicationContainers = apps;
    builder.extensionContainers = extensions;
    builder.sharedGroupContainers = measured;
    builder.extensionObservations = measuredExtensions;
    builder.ownBundleIdentifier = NSBundle.mainBundle.bundleIdentifier;
    builder.ownGroupIdentifiers = ownGroupNames.count ? ownGroupNames
                                                       : (ownGroupID.length ? @[ownGroupID] : @[]);
    // No readable source names apps for a shared group on iOS; leaving this
    // empty is what keeps every other container honestly "ownership unknown".
    builder.membershipRecords = @{};
    result.overview = [builder build];
    [self writeDiagnosticReportForResult:result observations:measured
                                 ownPath:ownGroupPath canonical:ownGroupCanonical
                                  groups:ownGroupNames];
    if (result.sources == WQMContainerSourceNone) {
        result.failureText = @"no-container-source";
    }
    return result;
}

- (NSDictionary<NSString *, id> *)probeSources
{
    NSMutableDictionary<NSString *, id> *probe = [NSMutableDictionary dictionary];

    NSString *error = nil;
    NSArray<NSString *> *direct = wq_list(@"/private/var/mobile/Containers/Shared/AppGroup", &error);
    NSMutableArray<NSString *> *sample = [NSMutableArray array];
    for (NSString *entry in direct) {
        if (sample.count >= 5) break;
        [sample addObject:entry.lastPathComponent];
    }
    probe[@"listAppGroupParent"] = @{ @"ok": @(direct != nil),
                                      @"count": @(direct.count),
                                      @"sample": sample,
                                      @"error": error ?: @"" };

    NSArray<NSString *> *lsPaths = wq_ls_container_paths(nil);
    NSUInteger groups = 0, apps = 0, extensions = 0;
    for (NSString *path in lsPaths) {
        if ([path containsString:@"/Shared/AppGroup/"]) groups++;
        else if ([path containsString:@"/Data/Application/"]) apps++;
        else if ([path containsString:@"/Data/PluginKitPlugin/"]) extensions++;
    }
    probe[@"launchServices"] = @{ @"total": @(lsPaths.count), @"groups": @(groups),
                                  @"apps": @(apps), @"extensions": @(extensions) };

    // Can this process write inside other apps' group containers? Asked without
    // touching them: access(2) goes through the same sandbox decision as open(2).
    NSUInteger writable = 0;
    NSMutableArray<NSString *> *writableSample = [NSMutableArray array];
    for (NSString *path in wq_list(@"/private/var/mobile/Containers/Shared/AppGroup", NULL)) {
        NSString *full = path.isAbsolutePath
            ? path : [@"/private/var/mobile/Containers/Shared/AppGroup" stringByAppendingPathComponent:path];
        if (access(full.fileSystemRepresentation, W_OK) != 0) continue;
        writable++;
        if (writableSample.count < 3) [writableSample addObject:full.lastPathComponent];
    }
    probe[@"groupWriteAccess"] = @{ @"writable": @(writable), @"sample": writableSample };

    // access(2) is advisory: the sandbox can still refuse open(2). The only
    // honest answer comes from creating one uniquely named file in a foreign
    // container and unlinking it in the same breath.
    NSString *ownRoot = [NSFileManager.defaultManager
        containerURLForSecurityApplicationGroupIdentifier:wq_app_group()].path;
    NSString *createdIn = @"";
    int createdErrno = 0;
    for (NSString *entry in wq_list(@"/private/var/mobile/Containers/Shared/AppGroup", NULL)) {
        NSString *full = entry.isAbsolutePath
            ? entry : [@"/private/var/mobile/Containers/Shared/AppGroup" stringByAppendingPathComponent:entry];
        if (ownRoot.length && [WQCanonicalVarPath(full) isEqualToString:WQCanonicalVarPath(ownRoot)]) continue;
        NSString *name = [NSString stringWithFormat:@".wq-write-probe-%@", NSUUID.UUID.UUIDString];
        NSString *probePath = [full stringByAppendingPathComponent:name];
        int fd = open(probePath.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
        createdErrno = fd < 0 ? errno : 0;
        if (fd >= 0) { close(fd); unlink(probePath.fileSystemRepresentation); }
        createdIn = full.lastPathComponent;
        break;
    }
    probe[@"foreignWriteProbe"] = @{ @"container": createdIn, @"errno": @(createdErrno) };

    typedef void *(*cq_create_fn)(void);
    typedef void (*cq_u64_fn)(void *, uint64_t);
    typedef void (*cq_iterate_fn)(void *, bool (^)(void *));
    typedef void (*cq_free_fn)(void *);
    typedef const char *(*co_path_fn)(void *);
    NSMutableDictionary<NSString *, id> *classes = [NSMutableDictionary dictionary];
    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (mgr) {
        cq_create_fn create = (cq_create_fn)dlsym(mgr, "container_query_create");
        cq_u64_fn setClass = (cq_u64_fn)dlsym(mgr, "container_query_set_class");
        cq_iterate_fn iterate = (cq_iterate_fn)dlsym(mgr, "container_query_iterate_results_sync");
        cq_free_fn freeQuery = (cq_free_fn)dlsym(mgr, "container_query_free");
        co_path_fn getPath = (co_path_fn)dlsym(mgr, "container_object_get_path");
        if (create && setClass && iterate && freeQuery && getPath) {
            for (uint64_t cls = 1; cls <= 14; cls++) {
                void *query = create();
                if (!query) continue;
                __block NSUInteger count = 0;
                __block NSUInteger shared = 0;
                setClass(query, cls);
                iterate(query, ^bool(void *object) {
                    const char *path = object ? getPath(object) : NULL;
                    if (!path || !path[0]) return true;
                    count++;
                    if (strstr(path, "/Shared/AppGroup/")) shared++;
                    return true;
                });
                freeQuery(query);
                if (count) {
                    classes[[NSString stringWithFormat:@"%llu", (unsigned long long)cls]] =
                        @{ @"objects": @(count), @"shared": @(shared) };
                }
            }
        }
        dlclose(mgr);
    }
    probe[@"containerQueryClasses"] = classes;
    return probe;
}

/// Opt-in evidence dump for a device install: when the defaults key
/// `WQMContainerReport` is set (a launch argument is enough) the raw inputs and
/// the resulting verdicts are written to the app's own Caches. `devicectl` can
/// copy that container back, which is the only way to see why a build reports
/// zero shared containers without a debugger attached.
- (void)writeDiagnosticReportForResult:(WQMContainerOverviewResult *)result
                          observations:(NSArray<WQMContainerObservation *> *)observations
                               ownPath:(NSString *)ownPath
                             canonical:(NSString *)canonical
                                groups:(NSArray<NSString *> *)groups
{
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"WQMContainerReport"]) return;
    NSMutableDictionary<NSString *, id> *report = [NSMutableDictionary dictionary];
    report[@"bundleIdentifier"] = NSBundle.mainBundle.bundleIdentifier ?: @"";
    report[@"entitlementGroups"] = groups ?: @[];
    report[@"ownGroupPath"] = ownPath ?: @"";
    report[@"ownGroupCanonical"] = canonical ?: @"";
    report[@"appGroupEntitled"] = @(result.appGroupEntitled);
    report[@"sources"] = @(result.sources);
    report[@"failureText"] = result.failureText ?: @"";
    NSMutableArray<NSDictionary *> *observed = [NSMutableArray array];
    for (WQMContainerObservation *observation in observations) {
        [observed addObject:@{@"path": observation.path ?: @"",
                              @"identifier": observation.identifier ?: @"",
                              @"sizeKnown": @(observation.sizeKnown),
                              @"readable": @(observation.readable)}];
    }
    report[@"observations"] = observed;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (WQMContainerEntry *entry in result.overview.entries) {
        [entries addObject:@{@"kind": @(entry.kind),
                             @"ownership": @(entry.ownership),
                             @"evidence": @(entry.evidence),
                             @"unknownReason": @(entry.unknownReason),
                             @"identifier": entry.identifier ?: @"",
                             @"path": entry.canonicalPath ?: @"",
                             @"sizeKnown": @(entry.sizeKnown),
                             @"readable": @(entry.readable)}];
    }
    report[@"entries"] = entries;
    report[@"probe"] = [self probeSources];
    NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [caches stringByAppendingPathComponent:@"container-report.json"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:report
                                                   options:NSJSONWritingPrettyPrinted error:NULL];
    [data writeToFile:path atomically:YES];
}

#if DEBUG
/// One container per ownership state plus a host/extension pair and an orphan
/// extension, so every section and footer can be exercised without a device.
- (WQMContainerOverviewResult *)fixtureResult
{
    NSDictionary<NSString *, NSString *> *paths = WQMSeedContainerOverviewFixtures();
    NSString *missing = [@"/private/var/mobile/Containers/Shared/AppGroup/"
        stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *orphan = [@"/private/var/mobile/Containers/Data/PluginKitPlugin/"
        stringByAppendingString:NSUUID.UUID.UUIDString];

    WQMContainerObservation *(^observe)(NSString *, NSString *, unsigned long long, BOOL, BOOL) =
        ^WQMContainerObservation *(NSString *path, NSString *identifier, unsigned long long bytes,
                                   BOOL sizeKnown, BOOL readable) {
        struct stat st;
        BOOL exists = lstat(path.fileSystemRepresentation, &st) == 0;
        return [WQMContainerObservation observationWithPath:path identifier:identifier
                                                  sizeBytes:bytes sizeKnown:sizeKnown
                                                   readable:readable
                                                     device:exists ? (unsigned long long)st.st_dev : 0
                                                      inode:exists ? (unsigned long long)st.st_ino : 0];
    };

    WQMContainerOverviewBuilder *builder = [WQMContainerOverviewBuilder new];
    builder.ownBundleIdentifier = @"com.example.one";
    // com.example.social is installed as far as the overview knows, but the group
    // named after it is still only a naming convention: no membership record.
    NSString *unknownApp = [@"/private/var/mobile/Containers/Data/Application/"
        stringByAppendingString:NSUUID.UUID.UUIDString];
    builder.applicationContainers = @{@"com.example.one": paths[@"app"],
                                      @"com.example.social": unknownApp};
    builder.extensionContainers = @{@"com.example.one.share": paths[@"extension"],
                                    @"com.example.orphan.widget": orphan};
    builder.ownGroupIdentifiers = @[@"group.mumu.wqmanager"];
    builder.membershipRecords = @{@"group.com.example.family": @[@"com.example.one", @"com.example.two"]};
    builder.sharedGroupContainers = @[
        observe(paths[@"own"], @"group.mumu.wqmanager", 24 * 1024, YES, YES),
        observe(paths[@"family"], @"group.com.example.family", 148 * 1024, YES, YES),
        observe(missing, @"group.com.example.social", 0, NO, NO),
        observe([missing stringByAppendingString:@"/other"], @"group.com.example.unlisted", 0, NO, NO),
    ];

    builder.extensionObservations = @[
        observe(paths[@"extension"], @"com.example.one.share", 5 * 1024, YES, YES),
    ];

    WQMContainerOverviewResult *result = [WQMContainerOverviewResult new];
    result.overview = [builder build];
    result.appGroupEntitled = YES;
    result.entitlementGroups = @[@"group.mumu.wqmanager"];
    result.sources = WQMContainerSourceOwnEntitlement | WQMContainerSourceContainerQuery
                   | WQMContainerSourceLaunchServices;
    result.limitedSizeCount = 0;
    return result;
}
#endif

@end
