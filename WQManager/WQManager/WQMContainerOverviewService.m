//
//  WQMContainerOverviewService.m
//  WQManager
//

#import "WQMContainerOverviewService.h"
#import "WQMPerf.h"
#import "WQAccessSafety.h"
#import "WQLaunchServices.h"

#import <Security/Security.h>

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
        // The LaunchServices database names each app's group folders too
        // (official 0.7.2+ name parsing); only a folder every record names
        // with the same single id is mapped, so this never guesses.
        if (!identifier.length) identifier = wq_group_id_for_container(path);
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
    return result;
}




@end
