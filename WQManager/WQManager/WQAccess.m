//
//  WQAccess.m
//  WQ Files
//
//  Sandbox extension technique: worse_query by Taj C (forcequit),
//  https://github.com/forcequitOS/worse_query, GPL-3.0-or-later.
//
//  Notes from testing on 27.0.1:
//  - An extension covers the folder it was issued for. A container root
//    extension was not enough to open a file two levels down for writing, so
//    writes always ask for the file's own folder first.
//  - /var/containers/Shared/SystemGroup itself gets no token; its children do.
//

#import "WQAccess.h"
#import "Hotd0gShim.h"
#import <UIKit/UIKit.h>
#import "WQMBackupStorage.h"
#import "WQMSafetyPolicy.h"
#import "WQMFileCopy.h"
#import "WQGrantTable.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQAccessSafety.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <stdatomic.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/mount.h>
#import <sys/xattr.h>
#import <unistd.h>
#import <xpc/xpc.h>

@implementation WQScanCancellation {
    _Atomic BOOL _cancelled;
}

- (BOOL)isCancelled
{
    return atomic_load_explicit(&_cancelled, memory_order_relaxed);
}

- (void)cancel
{
    atomic_store_explicit(&_cancelled, YES, memory_order_relaxed);
}

@end

#pragma mark - Log

// The access and scan log goes to stderr: a launch with an attached console
// (devicectl --console, Xcode) shows it, and nothing is kept or persisted.
#if WQM_PERF_ENABLED
void wq_log(NSString *format, ...)
{
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    // One line at a time, so lines from different threads do not interleave.
    [lock lock];
    fprintf(stderr, "[WQ] %s\n", line.UTF8String ?: "");
    [lock unlock];
}
#endif

static NSString *wq_errno(int err) { return [NSString stringWithFormat:@"%s (errno %d)", strerror(err), err]; }

#pragma mark - App group

typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

NSString *wq_app_group(void)
{
    static NSString *group;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *groups = nil;
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (task) {
            CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL);
            if (value) groups = (__bridge_transfer NSArray *)value;
            CFRelease(task);
        }
        for (id candidate in groups) {
            if (![candidate isKindOfClass:NSString.class]) continue;
            NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:candidate];
            if (root) {
                group = candidate;
                if (!WQRecoverCacheSwapAtPath([root.path stringByAppendingPathComponent:@"Library"]))
                    wq_log(@"App-group cache recovery requires attention; preserved contents retained: %@ (%@)", root.path, wq_errno(errno));
                break;
            }
        }
        wq_log(@"App group: %@ (entitled: %@)", group ?: @"NONE",
               groups.count ? [groups componentsJoinedByString:@", "] : @"none");
    });
    return group;
}

NSArray<NSString *> *wq_own_app_group_identifiers(void)
{
    static NSArray<NSString *> *identifiers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (task) {
            CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL);
            if (value) {
                NSArray *groups = (__bridge_transfer NSArray *)value;
                for (id candidate in groups) {
                    if ([candidate isKindOfClass:NSString.class] && [candidate length]) {
                        [names addObject:candidate];
                    }
                }
            }
            CFRelease(task);
        }
        identifiers = names.copy;
    });
    return identifiers ?: @[];
}

#pragma mark - worse_query

typedef void *(*cq_create_fn)(void);
typedef void (*cq_set_u64_fn)(void *, uint64_t);
typedef void (*cq_set_ids_fn)(void *, xpc_object_t);
typedef void *(*cq_result_fn)(void *);
typedef void (*cq_free_fn)(void *);
typedef char *(*cq_token_fn)(void *);
typedef int64_t (*ext_consume_fn)(const char *);
// The callback returns true to continue; a void block leaves that value undefined.
typedef void (*cq_iterate_fn)(void *, bool (^)(void *));
typedef const char *(*co_get_path_fn)(void *);
typedef const char *(*co_get_id_fn)(void *);

static void wq_release_handle(int64_t handle);

static int64_t wq_query_token(NSString *group, BOOL altFlags)
{
    static void *mgr;
    static cq_create_fn create;
    static cq_set_u64_fn setClass, setFlags, setPart;
    static cq_set_ids_fn setGroups;
    static cq_result_fn single;
    static cq_free_fn freeQuery;
    static cq_token_fn copyToken;
    static ext_consume_fn consume;
    if (!mgr) {
        mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!mgr) return -2;
        create = (cq_create_fn)dlsym(mgr, "container_query_create");
        setClass = (cq_set_u64_fn)dlsym(mgr, "container_query_set_class");
        setGroups = (cq_set_ids_fn)dlsym(mgr, "container_query_set_group_identifiers");
        setFlags = (cq_set_u64_fn)dlsym(mgr, "container_query_operation_set_flags");
        setPart = (cq_set_u64_fn)dlsym(mgr, "container_query_operation_set_part");
        single = (cq_result_fn)dlsym(mgr, "container_query_get_single_result");
        freeQuery = (cq_free_fn)dlsym(mgr, "container_query_free");
        copyToken = (cq_token_fn)dlsym(mgr, "container_copy_sandbox_token");
        consume = (ext_consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume");
    }
    if (!create || !setClass || !setGroups || !setFlags || !setPart || !single || !freeQuery || !copyToken || !consume) return -2;

    void *query = create();
    if (!query) return -3;
    char *token = NULL;
    @try {
        setClass(query, 7);  // app group container
        xpc_object_t ident = xpc_string_create(group.UTF8String);
        setGroups(query, ident);
        setPart(query, 3);   // Library/Caches
        setFlags(query, altFlags ? 0x0000000800000000ULL : 0x0000008000000000ULL);
        void *result = single(query);
        token = result ? copyToken(result) : NULL;
        int64_t handle = token ? consume(token) : (result ? -6 : -5);
        return token && handle < 0 ? -7 : handle;
    } @finally {
        if (token) free(token);
        freeQuery(query);
    }
}

/// The process id FrontBoardServices reports for a bundle, or 0. `answered` is
/// set to whether the service could be asked at all.
static int wq_process_lookup(NSString *bundleID, BOOL *answered)
{
    if (answered) *answered = NO;
    if (!bundleID.length) return 0;
    static dispatch_once_t onceToken;
    static SEL pidSelector;
    static int (*pidFunction)(id, SEL, NSString *);
    static id (*sharedServiceFunction)(id, SEL);
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices",
                              RTLD_LAZY | RTLD_LOCAL);
        (void)handle;
        Class serviceClass = NSClassFromString(@"FBSSystemService");
        SEL sharedSelector = NSSelectorFromString(@"sharedService");
        SEL pid = NSSelectorFromString(@"pidForApplication:");
        if (serviceClass && [serviceClass respondsToSelector:sharedSelector]) {
            sharedServiceFunction = (id (*)(id, SEL))[serviceClass methodForSelector:sharedSelector];
            id service = sharedServiceFunction(serviceClass, sharedSelector);
            if (service && [service respondsToSelector:pid]) {
                pidSelector = pid;
                pidFunction = (int (*)(id, SEL, NSString *))[service methodForSelector:pid];
            }
        }
    });
    if (!pidFunction || !sharedServiceFunction) return 0;
    Class serviceClass = NSClassFromString(@"FBSSystemService");
    if (!serviceClass) return 0;
    id service = sharedServiceFunction(serviceClass, NSSelectorFromString(@"sharedService"));
    if (!service) return 0;
    int pid = pidFunction(service, pidSelector, bundleID);
    if (answered) *answered = YES;
    return pid > 0 ? pid : 0;
}

int wq_process_id_for_bundle(NSString *bundleID)
{
    return wq_process_lookup(bundleID, NULL);
}

WQAppRunState wq_app_run_state(NSString *bundleID)
{
    BOOL answered = NO;
    int pid = wq_process_lookup(bundleID, &answered);
    if (!answered) return WQAppRunStateUnknown;
    return pid > 0 ? WQAppRunStateRunning : WQAppRunStateNotRunning;
}

BOOL wq_system_areas_reachable(void)
{
    // worse_query reaches System Data, the system groups and the App Groups
    // parent only on iOS 27; on iOS 26 it reaches the individual app,
    // extension, daemon and app group containers.
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27;
}

NSString *wq_os_build(void)
{
    static NSString *build;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#if TARGET_OS_SIMULATOR
        // There kern.osversion is the Mac's build; the iOS runtime's is in its SystemVersion.plist.
        NSString *runtimeRoot = NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"];
        NSDictionary *runtime = runtimeRoot.length ? [NSDictionary dictionaryWithContentsOfFile:
            [runtimeRoot stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"]] : nil;
        if ([runtime[@"ProductBuildVersion"] isKindOfClass:NSString.class]) build = runtime[@"ProductBuildVersion"];
#else
        char value[32] = {0};
        size_t length = sizeof(value) - 1;
        if (sysctlbyname("kern.osversion", value, &length, NULL, 0) == 0) build = [NSString stringWithUTF8String:value];
#endif
    });
    return build;
}

BOOL wq_worse_query_patched(void)
{
    static BOOL patched;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *build = wq_os_build();
        patched = build && WQWorseQueryPatchedBuild(build);
        if (patched) wq_log(@"grant: iOS build %@ has worse_query patched (27.3 beta 2 and later); other apps' data cannot be opened", build);
    });
    return patched;
}

static int64_t wq_query(NSString *target, BOOL altFlags)
{
    NSString *group = wq_app_group();
    if (!group) return -1;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *root = [files containerURLForSecurityApplicationGroupIdentifier:group];
    if (!root) return -1;
    NSString *libraryPath = [root.path stringByAppendingPathComponent:@"Library"];
    if (![files createDirectoryAtPath:libraryPath withIntermediateDirectories:YES attributes:nil error:nil]) return -4;
    int library = WQOpenDirectoryNoLinks(libraryPath);
    if (library < 0) return -4;
    // A process suspended while it holds a file lock in a shared container is killed
    // by the system (0xdead10cc): ask for a moment more until the lock is released.
    // This only covers the lock, not the work around it.
    __block UIBackgroundTaskIdentifier hold = UIBackgroundTaskInvalid;
    hold = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQManager caches lock" expirationHandler:^{
        UIBackgroundTaskIdentifier expired = hold;
        hold = UIBackgroundTaskInvalid;
        if (expired != UIBackgroundTaskInvalid) [UIApplication.sharedApplication endBackgroundTask:expired];
    }];
    void (^release)(void) = ^{
        UIBackgroundTaskIdentifier ending = hold;
        hold = UIBackgroundTaskInvalid;
        if (ending != UIBackgroundTaskInvalid) [UIApplication.sharedApplication endBackgroundTask:ending];
    };
    int lock = WQOpenRegularAt(library, ".wq-caches-lock", O_RDWR | O_CREAT, 0600);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
        if (lock >= 0) close(lock);
        close(library);
        release();
        return -4;
    }
    int64_t handle = -4;
    @try {
        // Keep the exact Caches swap point required by worse_query, but preserve
        // its original inode and nested contents. Next acquisition recovers an
        // interrupted swap from the durable marker, before doing another query.
        if (WQCacheSwapBegin(library, target)) handle = wq_query_token(group, altFlags);
    } @catch (NSException *exception) {
        wq_log(@"token query exception: %@", exception.reason);
        handle = -9;
    } @finally {
        if (!WQCacheSwapRecover(library)) {
            wq_log(@"token cache recovery failed: %@; preserved contents retained", libraryPath);
            if (handle >= 0) wq_release_handle(handle);
            handle = -8;
        }
        close(lock);
        close(library);
        release();
    }
    return handle;
}

// Which paths hold a grant, in what order, and how many borrows each has; a
// borrowed grant is neither dropped nor evicted (WQGrantTable).
static WQGrantTable *gGrantTable;
// The kernel limits how many sandbox extensions a process may hold. Keep a
// bounded working set and release the oldest; released paths are simply
// granted again when they are next used.
static const NSUInteger kMaxGrants = 192;

static void wq_release_handle(int64_t handle)
{
    typedef int (*ext_release_fn)(int64_t);
    static ext_release_fn release;
    if (!release) release = (ext_release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
    if (release && handle >= 0) release(handle);
}
static NSRecursiveLock *gGrantLock;
// Serialises only the worse_query round trip itself (which swaps the app
// group's Caches folder under an flock, so queries cannot overlap anyway).
// The grant table lock above is held only for table operations, so touching
// an existing grant, borrowing, releasing and dropping no longer wait
// behind another path's slow query.
static NSLock *gQueryLock;

static NSString *wq_norm(NSString *path)
{
    NSString *p = path.stringByStandardizingPath;
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
}

// Whether the target can now be opened. Only a sandbox denial (EPERM) counts
// as "the token didn't help": EACCES is ordinary file permissions (root-owned
// system containers), which a token never changes.
static BOOL wq_grant_opens(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd >= 0) { close(fd); return YES; }
    return errno != EPERM;
}

static NSArray<NSString *> *wq_facet_allowed_roots(void)
{
    static NSArray<NSString *> *roots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        roots = @[
            @"/private/var/mobile/Containers/Data/Application",
            @"/private/var/mobile/Containers/Shared/AppGroup",
            @"/private/var/mobile/Media",
            @"/private/var/mobile/Library",
        ];
    });
    return roots;
}

static BOOL wq_facet_path_allowed(NSString *path)
{
    NSString *key = wq_norm(path);
    if (!key.length) return NO;
    for (NSString *root in wq_facet_allowed_roots()) {
        if ([key isEqualToString:root] || [key hasPrefix:[root stringByAppendingString:@"/"]]) return YES;
    }
    return NO;
}

/// Facet's Hotd0g shim returns a consumed sandbox-extension handle. Keep that
/// handle under the same grant-table borrow and release rules as worse_query.
static BOOL wq_facet_grant_handle(NSString *path, int64_t *handleOut)
{
    if (handleOut) *handleOut = -1;
    if (!wq_facet_path_allowed(path)) {
        wq_log(@"Facet grant refused outside supported roots: %@", wq_norm(path));
        return NO;
    }
    @try {
        NSDictionary *result = hd_grant_path(path);
        if (![result[@"ok"] boolValue]) {
            wq_log(@"Facet grant %@ failed at %@: %@", path,
                   result[@"stage"] ?: @"unknown", result[@"detail"] ?: @"no detail");
            return NO;
        }
        id rawHandle = result[@"handle"];
        if (![rawHandle isKindOfClass:[NSNumber class]]) {
            wq_log(@"Facet grant %@ returned no handle", path);
            return NO;
        }
        int64_t handle = [rawHandle longLongValue];
        if (handle < 0 || !wq_grant_opens(path)) {
            int failure = errno;
            if (handle >= 0) wq_release_handle(handle);
            wq_log(@"Facet grant %@ did not open target (%@)", path, wq_errno(failure));
            errno = failure;
            return NO;
        }
        if (handleOut) *handleOut = handle;
        else wq_release_handle(handle);
        return YES;
    } @catch (NSException *exception) {
        wq_log(@"Facet grant exception for %@: %@", path, exception.reason ?: @"unknown");
        return NO;
    }
}

BOOL wq_grant(NSString *path)
{
    return wq_grant_with_diagnostics(path, NULL, NULL);
}

// Optional hook used by the shared tree helpers in WQAppsSupport.h. The
// helpers are also compiled into the macOS fixtures, where WQAccess.m is not
// linked; dlsym keeps that build valid without changing their signatures.
// Goes through wq_grant, using the same worse_query/Facet access flow as file operations.
__attribute__((used, visibility("default")))
BOOL WQAppsSupportRequestAccess(NSString *path)
{
    return path.length ? wq_grant(path) : NO;
}

BOOL wq_grant_with_diagnostics(NSString *path, NSInteger *failureCode, int *systemError)
{
    if (failureCode) *failureCode = 0;
    if (systemError) *systemError = 0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gGrantTable = [[WQGrantTable alloc] initWithLimit:kMaxGrants
                                           releaseHandler:^(int64_t handle) { wq_release_handle(handle); }];
        gGrantLock = [NSRecursiveLock new];
        gQueryLock = [NSLock new];
    });
    NSString *key = wq_norm(path);
    [gGrantLock lock];
    if ([gGrantTable touch:key]) {   // most recently used goes last
        [gGrantLock unlock];
        return YES;
    }
    [gGrantLock unlock];
    struct stat st;
    if (lstat(key.fileSystemRepresentation, &st) != 0) {
        int metadataError = errno;
        if (metadataError == EPERM) {
            if (wq_facet_path_allowed(key)) {
                [gQueryLock lock];
                [gGrantLock lock];
                BOOL grantedElsewhere = [gGrantTable touch:key];
                if (!grantedElsewhere) [gGrantTable makeRoom];
                [gGrantLock unlock];
                if (grantedElsewhere) {
                    [gQueryLock unlock];
                    return YES;
                }
                int64_t facetHandle = -1;
                BOOL facetGranted = wq_facet_grant_handle(key, &facetHandle);
                if (facetGranted) {
                    [gGrantLock lock];
                    [gGrantTable store:facetHandle forKey:key];
                    [gGrantLock unlock];
                }
                [gQueryLock unlock];
                if (facetGranted) return YES;
            }
        } else {
            if (failureCode) *failureCode = -11;
            if (systemError) *systemError = metadataError;
            errno = metadataError;
            return NO;  // worse_query needs an existing target
        }
    }
    [gQueryLock lock];
    [gGrantLock lock];
    if ([gGrantTable touch:key]) {
        // Granted by another thread while this one waited for the query.
        [gGrantLock unlock];
        [gQueryLock unlock];
        return YES;
    }
    [gGrantTable makeRoom];
    [gGrantLock unlock];
    BOOL facetFirst = wq_facet_path_allowed(key);
    if (facetFirst) {
        int64_t facetHandle = -1;
        if (wq_facet_grant_handle(key, &facetHandle)) {
            [gGrantLock lock];
            [gGrantTable store:facetHandle forKey:key];
            [gGrantLock unlock];
            [gQueryLock unlock];
            return YES;
        }
    }
    // iOS 26 needs the alternative query flags; try the likely ones first so
    // a grant costs one query, and the other set only when that fails. A
    // token can also be issued and consumed yet not open the target (seen on
    // 27.0.1 with a sideloading tool's app group): check, and then try the other flags.
    // The set that works is remembered for the rest of the run.
    static int preferAlt = -1;
    BOOL altFirst = preferAlt >= 0 ? (BOOL)preferAlt : !wq_system_areas_reachable();
    int64_t handle = wq_query(key, altFirst);
    BOOL usedAlt = altFirst;
    BOOL usedFacet = NO;
    if (handle >= 0 && !wq_grant_opens(key)) {
        static BOOL logged;
        if (!logged) {
            logged = YES;
            wq_log(@"grant: the token for %@ doesn't open it (%@ query flags); trying the other flags", key,
                   altFirst ? @"alternative" : @"standard");
        }
        wq_release_handle(handle);
        handle = -10;
    }
    if (handle < 0 && handle != -1 && handle != -2) {
        int64_t alt = wq_query(key, !altFirst);
        if (alt >= 0 && !wq_grant_opens(key)) {
            wq_release_handle(alt);
            alt = -10;
        }
        if (alt >= 0) {
            handle = alt;
            usedAlt = !altFirst;
        } else {
            // Diagnostics report the last attempted query's failure stage.
            handle = alt;
        }
    }
    if (handle < 0 && !facetFirst) {
        int64_t facetHandle = -1;
        if (wq_facet_grant_handle(key, &facetHandle)) {
            handle = facetHandle;
            usedFacet = YES;
        }
    }
    // Decided once, by the first grant that works: some targets refuse to
    // open for their own reasons, and a per-target fallback already covers
    // the rest, so flipping the preference back and forth only costs queries.
    if (handle >= 0 && !usedFacet && preferAlt < 0) {
        preferAlt = usedAlt;
        if (usedAlt != !wq_system_areas_reachable())
            wq_log(@"grant: the %@ query flags work on this device", usedAlt ? @"alternative" : @"standard");
    }
    if (handle >= 0) {
        [gGrantLock lock];
        [gGrantTable store:handle forKey:key];  // failures are retried next time
        [gGrantLock unlock];
    }
    if (handle < 0 && failureCode) *failureCode = (NSInteger)handle;
    if (handle == -10 && systemError) *systemError = EPERM;
    [gQueryLock unlock];
    return handle >= 0;
}

BOOL wq_grant_acquire(NSString *path)
{
    NSString *key = wq_norm(path);
    // Grant first, then borrow under the table lock only. The table lock is
    // never held across a query (that could deadlock against a query that
    // needs the table lock to store its result, and would stall every
    // other grant behind it). If the grant was evicted in the gap, grant again.
    for (int attempt = 0; attempt < 3; attempt++) {
        if (!wq_grant(path)) return NO;   // also creates the locks on first use
        [gGrantLock lock];
        BOOL borrowed = [gGrantTable borrow:key];
        [gGrantLock unlock];
        if (borrowed) return YES;
    }
    return NO;
}

void wq_grant_release(NSString *path)
{
    if (!gGrantLock) return;
    [gGrantLock lock];
    [gGrantTable giveBack:wq_norm(path)];
    [gGrantLock unlock];
}

void wq_drop_grant(NSString *path)
{
    if (!gGrantLock) return;
    [gGrantLock lock];
    // Someone is still using it: the last wq_grant_release releases it.
    [gGrantTable drop:wq_norm(path)];
    [gGrantLock unlock];
}

static BOOL wq_is_denied(int err) { return err == EPERM || err == EACCES; }

#pragma mark - Backups

#ifdef WQ_ACCESS_TESTING
static NSString *wq_test_backup_root;
static NSString *wq_test_app_backup_root;
static int64_t wq_test_volume_limit = -1;
static void (^wq_test_tree_hook)(NSString *stage, NSString *path);
#define WQ_TREE_HOOK(stage, path) do { if (wq_test_tree_hook) wq_test_tree_hook(stage, path); } while (0)
#else
#define WQ_TREE_HOOK(stage, path) do {} while (0)
#endif

NSString *wq_backup_root(void)
{
#ifdef WQ_ACCESS_TESTING
    if (wq_test_backup_root) return wq_test_backup_root;
#endif
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"Backups"];
}

NSString *wq_app_backup_root(void)
{
#ifdef WQ_ACCESS_TESTING
    if (wq_test_app_backup_root) return wq_test_app_backup_root;
#endif
    return WQMBackupStorage.libraryPath;
}

BOOL wq_is_backup_storage_path(NSString *path)
{
    NSString *original = WQCanonicalVarPath(path);
    NSMutableArray<NSString *> *roots = [NSMutableArray new];
    NSString *fileRoot = WQCanonicalVarPath(wq_backup_root());
    NSString *appRoot = WQCanonicalVarPath(wq_app_backup_root());
    if (fileRoot.length) [roots addObject:fileRoot];
    if (appRoot.length) [roots addObject:appRoot];
#ifndef WQ_ACCESS_TESTING
    // The library's other place, journals, staging, the recycle bin, keys, and
    // where 0.7.0 kept them.
    for (NSString *root in WQMBackupStorage.protectedRoots) {
        NSString *canonical = WQCanonicalVarPath(root);
        if (canonical.length) [roots addObject:canonical];
    }
#endif
    // Text, then symlink-resolved: a link inside an allowed folder that
    // points into the backup library is backup storage too.
    NSString *resolved = WQMResolvedPathForSafetyCheck(path);
    for (NSString *root in roots) {
        NSString *prefix = [root stringByAppendingString:@"/"];
        if ([original isEqualToString:root] || [original hasPrefix:prefix] ||
            [resolved isEqualToString:root] || [resolved hasPrefix:prefix]) return YES;
    }
    return NO;
}

static int wq_open(NSString *path, int flags, mode_t mode);
static int wq_open_directory_flags(NSString *path, int flags);

#pragma mark - File operations

NSArray<NSString *> *wq_list(NSString *dir, NSString **errorText)
{
    NSError *error = nil;
    NSArray *items = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&error];
    if (!items && wq_grant_acquire(dir)) {
        items = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&error];
        wq_grant_release(dir);
    }
    if (!items && errorText) *errorText = error.localizedDescription ?: @"无法列出此文件夹";
    return items;
}

static int wq_open(NSString *path, int flags, mode_t mode)
{
    if (flags & O_TRUNC) { errno = EINVAL; return -1; }
    int fd = WQOpenRegularAt(AT_FDCWD, path.fileSystemRepresentation, flags, mode);
    if (fd >= 0 || !wq_is_denied(errno)) return fd;
    // The file's own folder first, then the file itself.
    if (wq_grant(path.stringByDeletingLastPathComponent)) {
        fd = WQOpenRegularAt(AT_FDCWD, path.fileSystemRepresentation, flags, mode);
        if (fd >= 0 || !wq_is_denied(errno)) return fd;
    }
    if (!(flags & O_CREAT) && wq_grant(path)) fd = WQOpenRegularAt(AT_FDCWD, path.fileSystemRepresentation, flags, mode);
    if (fd < 0) {
        // Say why: a sandbox refusal (EPERM) and plain Unix permissions
        // (EACCES: owner/mode don't allow it) need different fixes.
        int err = errno;
        struct stat st;
        BOOL have = lstat(path.fileSystemRepresentation, &st) == 0;
        wq_log(@"open %@ for %@ -> %@; file uid %d mode %o, we are uid %d", path,
               (flags & O_ACCMODE) == O_RDONLY ? @"reading" : @"writing", wq_errno(err),
               have ? (int)st.st_uid : -1, have ? (int)(st.st_mode & 07777) : 0, (int)getuid());
        errno = err;
    }
    return fd;
}

NSData *wq_read(NSString *path, NSUInteger maxBytes, NSString **errorText)
{
    int fd = wq_open(path, O_RDONLY, 0);
    if (fd < 0) {
        if (errorText) *errorText = wq_errno(errno);
        return nil;
    }
    NSMutableData *data = [NSMutableData new];
    uint8_t buf[65536];
    for (;;) {
        size_t want = sizeof(buf);
        if (maxBytes && data.length + want > maxBytes) want = maxBytes - data.length;
        if (want == 0) break;
        ssize_t n = read(fd, buf, want);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errorText) *errorText = wq_errno(errno);
            close(fd);
            return nil;
        }
        if (n == 0) break;
        [data appendBytes:buf length:(NSUInteger)n];
    }
    close(fd);
    return data;
}

NSString *wq_permission_hint(NSString *path, BOOL forWriting)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return nil;
    uid_t me = getuid();
    mode_t need = forWriting ? 2 : 4;   // w / r
    BOOL allowed = st.st_uid == me ? (st.st_mode >> 6 & need) != 0
                 : (st.st_gid == getgid() ? (st.st_mode >> 3 & need) != 0 : (st.st_mode & need) != 0);
    if (allowed) return nil;
    NSString *owner = st.st_uid == 0 ? @"root" : [NSString stringWithFormat:@"uid %d", (int)st.st_uid];
    return [NSString stringWithFormat:@"此文件属于 %@（权限 %o），只有所有者可以%@。"
            "WQManager 以 mobile（uid %d）运行，所以无法%@此文件。",
            owner, st.st_mode & 07777, forWriting ? @"修改" : @"读取", (int)me, forWriting ? @"修改" : @"打开"];
}

static int wq_open_directory_flags(NSString *path, int flags)
{
    int fd = WQOpenDirectoryNoLinksFlags(path, flags);
    if (fd < 0 && wq_is_denied(errno) && wq_grant(path)) fd = WQOpenDirectoryNoLinksFlags(path, flags);
    return fd;
}

static int wq_open_directory(NSString *path)
{
    return wq_open_directory_flags(path, O_RDONLY);
}

// fsgetpath: resolve a filesystem object id to a path. Not in the public SDK.
extern ssize_t fsgetpath(char *buf, size_t buflen, fsid_t *fsid, uint64_t objid);

// Highest object id in use on the volume, roughly: APFS hands out ids in
// increasing order, so a file created now gets one of the newest. Containers
// of apps installed long after setup sit far above the ids of Apple's own
// apps; a fixed limit misses them on a well-used device.
static const int64_t kWQInodeMargin = 100000;

static int64_t wq_volume_max_inode(fsid_t fsid, int64_t *probeInode)
{
    if (probeInode) *probeInode = 0;
#ifdef WQ_ACCESS_TESTING
    if (wq_test_volume_limit >= 0) return wq_test_volume_limit;
#endif
    NSArray<NSString *> *directories = @[
        NSTemporaryDirectory() ?: @"",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"],
        [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject] ?: @"",
    ];
    for (NSString *directory in directories) {
        if (!directory.length) continue;
        NSString *probe = [directory stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"wq-inode-%u", arc4random()]];
        int fd = open(probe.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
        if (fd < 0) {
            wq_log(@"inode probe: cannot create %@ (%@)", probe, wq_errno(errno));
            continue;
        }
        struct stat st = {0};
        struct statfs sfs = {0};
        BOOL ok = fstat(fd, &st) == 0 && fstatfs(fd, &sfs) == 0;
        int err = errno;
        close(fd);
        unlink(probe.fileSystemRepresentation);
        if (!ok) {
            wq_log(@"inode probe: cannot inspect %@ (%@)", probe, wq_errno(err));
            continue;
        }
        if (memcmp(&sfs.f_fsid, &fsid, sizeof(fsid)) != 0) {
            wq_log(@"inode probe: %@ is on a different volume", probe);
            continue;
        }
        if ((uint64_t)st.st_ino > (uint64_t)INT64_MAX - (uint64_t)kWQInodeMargin) return 0;
        if (probeInode) *probeInode = (int64_t)st.st_ino;
        return (int64_t)st.st_ino + kWQInodeMargin;
    }
    return 0;
}

// Scans object ids first...last once and collects the direct children of every
// base in `bases` (each a /private/var/... path), as path -> object id. Uses at
// most 4 worker threads (half the cores) at `qos`: a full scan of a well-used
// device is millions of ids, and running it on every core made phones hot.
// progress gets the ids done, the range size and the hits per base. Returns
// one dictionary per base, or nil when cancelled.
typedef void (^WQScanProgress)(int64_t done, int64_t total, const NSUInteger *counts);
static NSArray<NSMutableDictionary<NSString *, NSNumber *> *> *wq_scan_children(fsid_t fsid, int64_t firstId, int64_t lastId,
                                                                               NSArray<NSString *> *bases,
                                                                               WQScanCancellation *cancellation,
                                                                               qos_class_t qos, BOOL allCores,
                                                                               WQScanProgress progress)
{
    NSUInteger baseCount = MIN(bases.count, (NSUInteger)8);
    // Heap tables: blocks can't capture C arrays.
    char **prefixes = calloc(8, sizeof(char *));
    size_t *prefixLens = calloc(8, sizeof(size_t));
    NSUInteger *counts = calloc(8, sizeof(NSUInteger));
    if (!prefixes || !prefixLens || !counts) { free(prefixes); free(prefixLens); free(counts); return nil; }
    NSMutableArray<NSMutableDictionary<NSString *, NSNumber *> *> *found = [NSMutableArray new];
    for (NSUInteger i = 0; i < baseCount; i++) {
        prefixes[i] = strdup(bases[i].fileSystemRepresentation);
        prefixLens[i] = strlen(prefixes[i]);
        [found addObject:[NSMutableDictionary new]];
    }
    if (firstId < 1) firstId = 1;
    int64_t total = lastId >= firstId ? lastId - firstId + 1 : 0;
    NSLock *lock = [NSLock new];
    const int64_t chunk = 32768;
    int64_t chunks = (total + chunk - 1) / chunk;
    __block int64_t nextChunk = 0, done = 0;
    NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    // A full scan the user agreed to wait for uses all but two cores; the
    // short incremental scans stay at half the cores.
    size_t workers = allCores ? (size_t)MAX((NSUInteger)2, MIN((NSUInteger)8, cores > 2 ? cores - 2 : 1))
                              : (size_t)MAX((NSUInteger)1, MIN((NSUInteger)4, cores / 2));
    dispatch_apply(workers, dispatch_get_global_queue(qos, 0), ^(size_t __unused w) {
        fsid_t id = fsid;
        char buf[1200];
        for (;;) {
            if (cancellation.isCancelled) return;
            [lock lock];
            int64_t c = nextChunk++;
            [lock unlock];
            if (c >= chunks) return;
            int64_t first = firstId + c * chunk, last = MIN(first + chunk - 1, lastId);
            NSMutableDictionary *local[8] = {nil};
            for (int64_t ino = first; ino <= last; ino++) {
                if ((ino & 127) == 0 && cancellation.isCancelled) return;
                ssize_t n = fsgetpath(buf, sizeof(buf), &id, (uint64_t)ino);
                if (n <= 0) continue;
                // fsgetpath returns /private/var/...; bases are normalized the same way.
                for (NSUInteger i = 0; i < baseCount; i++) {
                    if (strncmp(buf, prefixes[i], prefixLens[i]) == 0 && buf[prefixLens[i]] == '/' &&
                        strchr(buf + prefixLens[i] + 1, '/') == NULL) {
                        if (!local[i]) local[i] = [NSMutableDictionary new];
                        local[i][[NSString stringWithUTF8String:buf]] = @(ino);
                        break;
                    }
                }
            }
            NSUInteger snapshot[8] = {0};
            [lock lock];
            for (NSUInteger i = 0; i < baseCount; i++) {
                if (local[i]) [found[i] addEntriesFromDictionary:local[i]];
                snapshot[i] = counts[i] = found[i].count;
            }
            done += last - first + 1;
            int64_t nowDone = done;
            [lock unlock];
            if (progress && !cancellation.isCancelled) progress(nowDone, total, snapshot);
        }
    });
    for (NSUInteger i = 0; i < baseCount; i++) free(prefixes[i]);
    free(prefixes);
    free(prefixLens);
    free(counts);
    if (cancellation.isCancelled) return nil;
    return found;
}

static NSArray<NSString *> *wq_sorted_paths(NSDictionary<NSString *, NSNumber *> *hits)
{
    return [hits.allKeys sortedArrayUsingSelector:@selector(compare:)];
}

static void wq_check_scan_completion(fsid_t fsid, int64_t probeInode, NSString *what)
{
    if (probeInode <= 0) return;
    int64_t afterProbe = 0;
    if (wq_volume_max_inode(fsid, &afterProbe) <= 0 || afterProbe <= 0) {
        // A completion probe failure must not turn a usable partial list
        // into "no apps at all". The initial bound still found what it
        // scanned; callers can refresh later.
        wq_log(@"enumerate %@: completion probe unavailable; returning the scanned subset", what);
    } else if (afterProbe > probeInode + kWQInodeMargin) {
        wq_log(@"enumerate %@: inode IDs advanced beyond the scanned bound; the list may be incomplete until refreshed", what);
    }
}

// The three container parents that can only be listed by scanning. One scan
// collects all three and is reused for a while: the Cache Cleaner alone used to
// scan the whole id range three times (apps, extensions, and the daemon scan
// that finds the app name database).
static NSArray<NSString *> *wq_shared_scan_roots(void)
{
    return @[ @"/private/var/mobile/Containers/Data/Application",
              @"/private/var/mobile/Containers/Data/PluginKitPlugin",
              @"/private/var/mobile/Containers/Data/InternalDaemon" ];
}

#pragma mark - Persistent container scan
//
// APFS hands out object ids in increasing order and never reuses them, so a
// container created after a scan has an id above that scan's probe id. The
// result is kept on disk with the probe id: the next scan only checks the
// ids created since, and confirms each remembered container by resolving
// its id again (gone or moved containers are dropped). A full scan still
// runs once a week, or when the volume or its ids don't match.

static const NSTimeInterval kWQFullScanInterval = 7 * 24 * 3600;
static const NSInteger kWQScanCacheVersion = 1;

static NSString *wq_scan_cache_path(void)
{
#ifdef WQ_ACCESS_TESTING
    return nil;
#else
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return dir.length ? [dir stringByAppendingPathComponent:@"wq-container-scan.plist"] : nil;
#endif
}

static NSDictionary *wq_scan_cache_load(fsid_t fsid, int64_t probeInode, NSTimeInterval now, NSString **whyFull)
{
    NSString *path = wq_scan_cache_path();
    if (!path) return nil;
    NSDictionary *cache = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![cache isKindOfClass:NSDictionary.class]) { *whyFull = @"no saved scan"; return nil; }
    NSNumber *version = cache[@"version"], *f0 = cache[@"fsid0"], *f1 = cache[@"fsid1"], *probe = cache[@"probe"], *fullAt = cache[@"fullAt"];
    NSDictionary *roots = cache[@"roots"];
    for (id value in @[version ?: NSNull.null, f0 ?: NSNull.null, f1 ?: NSNull.null, probe ?: NSNull.null, fullAt ?: NSNull.null])
        if (![value isKindOfClass:NSNumber.class]) { *whyFull = @"saved scan unreadable"; return nil; }
    if (version.integerValue != kWQScanCacheVersion || ![roots isKindOfClass:NSDictionary.class]) { *whyFull = @"saved scan unreadable"; return nil; }
    if (f0.intValue != fsid.val[0] || f1.intValue != fsid.val[1]) { *whyFull = @"different volume"; return nil; }
    if (probe.longLongValue <= 0 || probe.longLongValue > probeInode) { *whyFull = @"volume ids were reset"; return nil; }
    NSTimeInterval age = now - fullAt.doubleValue;
    if (age < 0 || age >= kWQFullScanInterval) { *whyFull = @"weekly full scan"; return nil; }
    for (NSString *root in wq_shared_scan_roots())
        if (![roots[root] isKindOfClass:NSDictionary.class]) { *whyFull = @"saved scan unreadable"; return nil; }
    return cache;
}

static void wq_scan_cache_save(fsid_t fsid, int64_t probeInode, NSTimeInterval fullAt, NSDictionary *roots)
{
    NSString *path = wq_scan_cache_path();
    if (!path) return;
    NSDictionary *cache = @{ @"version": @(kWQScanCacheVersion), @"fsid0": @(fsid.val[0]), @"fsid1": @(fsid.val[1]),
                             @"probe": @(probeInode), @"fullAt": @(fullAt), @"roots": roots };
    if (![cache writeToFile:path atomically:YES]) wq_log(@"scan: cannot save the container list to %@", path);
}

// Drops remembered containers whose id no longer resolves to the same path.
static NSMutableDictionary<NSString *, NSNumber *> *wq_scan_verify(fsid_t fsid, NSDictionary *remembered, NSUInteger *dropped)
{
    NSMutableDictionary *kept = [NSMutableDictionary new];
    char buf[1200];
    for (NSString *path in remembered) {
        NSNumber *ino = remembered[path];
        if (![path isKindOfClass:NSString.class] || ![ino isKindOfClass:NSNumber.class]) { (*dropped)++; continue; }
        fsid_t id = fsid;
        ssize_t n = fsgetpath(buf, sizeof(buf), &id, ino.unsignedLongLongValue);
        if (n > 0 && strcmp(buf, path.fileSystemRepresentation) == 0) kept[path] = ino;
        else (*dropped)++;
    }
    return kept;
}

// One shared scan runs at a time, detached from the screen that started it:
// leaving the screen no longer throws the work away. Waiters stop waiting when
// cancelled; the scan finishes and is reused by the next caller.
static const NSTimeInterval kWQSharedScanTTL = 600;
static NSObject *gSharedScanGuard;
static void (^gScanProgress)(int64_t, int64_t, NSUInteger);
static NSUInteger gScanProgressIndex;
static id gScanProgressOwner;

static void wq_shared_scan_setup(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gSharedScanGuard = [NSObject new]; });
}

static void wq_scan_slots_clear(void);

void wq_enumerate_invalidate(void)
{
    wq_shared_scan_setup();
    @synchronized (gSharedScanGuard) { wq_scan_slots_clear(); }
}


// The first few path components, with UUIDs collapsed, so the Log shows which
// areas are visible without listing individual files.
static NSString *wq_sample_area(NSString *path)
{
    NSArray<NSString *> *parts = path.pathComponents;
    NSMutableArray *kept = [NSMutableArray new];
    for (NSString *part in parts) {
        if (kept.count >= 7) break;
        BOOL uuid = part.length == 36 && [[NSUUID alloc] initWithUUIDString:part] != nil;
        [kept addObject:uuid ? @"*" : part];
        if (uuid && kept.count >= 6) break;
    }
    return [NSString pathWithComponents:kept];
}

// LaunchServices API: each app's and plug-in's data container, where the
// system lets this app ask (it refuses on iOS 27).
static NSDictionary<NSString *, NSString *> *gLSAPILabels;

static NSDictionary<NSString *, NSArray<NSString *> *> *wq_lsapi_list_containers(NSArray<NSString *> *roots, NSString **summary)
{
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL appsSel = NSSelectorFromString(@"allInstalledApplications");
    if (!workspaceClass || ![workspaceClass respondsToSelector:defaultSel]) { *summary = @"LaunchServices API: unavailable"; return nil; }
    NSMutableDictionary<NSString *, NSString *> *labels = [NSMutableDictionary new];
    NSUInteger proxies = 0, plugins = 0;
    @try {
        id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id workspace = send(workspaceClass, defaultSel);
        if (![workspace respondsToSelector:appsSel]) { *summary = @"LaunchServices API: no application list"; return nil; }
        NSArray *apps = send(workspace, appsSel);
        SEL containerSel = NSSelectorFromString(@"dataContainerURL"), idSel = NSSelectorFromString(@"bundleIdentifier");
        SEL pluginsSel = NSSelectorFromString(@"plugInKitPlugins");
        void (^add)(id) = ^(id proxy) {
            if (![proxy respondsToSelector:containerSel] || ![proxy respondsToSelector:idSel]) return;
            NSURL *url = send(proxy, containerSel);
            NSString *bid = send(proxy, idSel);
            if (![url isKindOfClass:NSURL.class] || ![bid isKindOfClass:NSString.class] || !url.path.length || !bid.length) return;
            NSString *path = wq_norm(url.path);
            if (!labels[path]) labels[path] = bid;
        };
        for (id app in [apps isKindOfClass:NSArray.class] ? apps : @[]) {
            proxies++;
            add(app);
            NSArray *appPlugins = [app respondsToSelector:pluginsSel] ? send(app, pluginsSel) : nil;
            for (id plugin in [appPlugins isKindOfClass:NSArray.class] ? appPlugins : @[]) { plugins++; add(plugin); }
        }
    } @catch (NSException *exception) {
        *summary = [NSString stringWithFormat:@"LaunchServices API: %@", exception.reason];
        return nil;
    }
    NSMutableDictionary<NSString *, NSMutableArray *> *found = [NSMutableDictionary new];
    for (NSString *root in roots) found[root] = [NSMutableArray new];
    for (NSString *path in labels) [found[path.stringByDeletingLastPathComponent] addObject:path];
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *root in roots) result[root] = [found[root] sortedArrayUsingSelector:@selector(compare:)];
    *summary = [NSString stringWithFormat:@"LaunchServices API: %lu apps and %lu plug-ins, %lu data containers (%lu apps, %lu extensions)",
                (unsigned long)proxies, (unsigned long)plugins, (unsigned long)labels.count,
                (unsigned long)[result[roots[0]] count], (unsigned long)[result[roots[1]] count]];
    @synchronized (NSNull.null) { gLSAPILabels = [labels copy]; }
    return result;
}

// The container manager can list containers directly (instant, no scan). On
// releases where it answers this app only with its own containers, the list
// has no other apps and the fsgetpath scan is used instead. Classes are not
// relied on: every class is asked and paths are sorted by their parent.
static NSDictionary<NSString *, NSArray<NSString *> *> *wq_mcm_list_containers(NSArray<NSString *> *roots, NSString **summary)
{
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *found = [NSMutableDictionary new];
    for (NSString *root in roots) found[root] = [NSMutableSet new];
    NSMutableArray *perClass = [NSMutableArray new];
    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) { *summary = @"container manager unavailable"; return nil; }
    cq_create_fn create = (cq_create_fn)dlsym(mgr, "container_query_create");
    cq_set_u64_fn setClass = (cq_set_u64_fn)dlsym(mgr, "container_query_set_class");
    cq_iterate_fn iterate = (cq_iterate_fn)dlsym(mgr, "container_query_iterate_results_sync");
    cq_free_fn freeQuery = (cq_free_fn)dlsym(mgr, "container_query_free");
    co_get_path_fn getPath = (co_get_path_fn)dlsym(mgr, "container_object_get_path");
    if (!create || !setClass || !iterate || !freeQuery || !getPath) {
        dlclose(mgr);
        *summary = @"container manager query unavailable";
        return nil;
    }
    for (uint64_t cls = 1; cls <= 14; cls++) {
        void *query = create();
        if (!query) continue;
        __block NSUInteger count = 0;
        setClass(query, cls);
        @try {
            iterate(query, ^bool(void *object) {
                const char *path = object ? getPath(object) : NULL;
                if (!path || !path[0]) return true;
                count++;
                NSString *norm = wq_norm([NSString stringWithUTF8String:path] ?: @"");
                NSString *parent = norm.stringByDeletingLastPathComponent;
                [found[parent] addObject:norm];
                return true;
            });
        } @catch (NSException *exception) {
            wq_log(@"scan: container manager class %llu: %@", cls, exception.reason);
        }
        freeQuery(query);
        if (count) [perClass addObject:[NSString stringWithFormat:@"%llu:%lu", cls, (unsigned long)count]];
    }
    dlclose(mgr);
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *root in roots) result[root] = [found[root].allObjects sortedArrayUsingSelector:@selector(compare:)];
    *summary = [NSString stringWithFormat:@"container manager: %lu apps, %lu extensions, %lu daemons (by class %@)",
                (unsigned long)[result[roots[0]] count], (unsigned long)[result[roots[1]] count],
                (unsigned long)[result[roots[2]] count], perClass.count ? [perClass componentsJoinedByString:@" "] : @"none"];
    return result;
}

// Samples ids across the volume. On some releases fsgetpath resolves only the
// caller's own files; then a full scan takes minutes and finds nothing.
static BOOL wq_fsgetpath_sees_others(fsid_t fsid, int64_t maxInode, double *idsPerSecond)
{
    NSMutableArray<NSString *> *own = [NSMutableArray arrayWithObject:wq_norm(NSHomeDirectory())];
    NSString *bundle = wq_norm(NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent);
    if (bundle.length) [own addObject:bundle];
    NSString *group = wq_app_group();
    NSURL *groupURL = group ? [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group] : nil;
    if (groupURL.path.length) [own addObject:wq_norm(groupURL.path)];
    int64_t stride = MAX((int64_t)1, maxInode / 20000);
    NSUInteger sampled = 0, resolved = 0, foreign = 0;
    NSCountedSet<NSString *> *areas = [NSCountedSet new];
    char buf[1200];
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    for (int64_t ino = 1 + (int64_t)arc4random_uniform((uint32_t)MIN(stride, (int64_t)UINT32_MAX)); ino <= maxInode; ino += stride) {
        sampled++;
        fsid_t id = fsid;
        if (fsgetpath(buf, sizeof(buf), &id, (uint64_t)ino) <= 0) continue;
        resolved++;
        NSString *path = [NSString stringWithUTF8String:buf];
        BOOL mine = NO;
        for (NSString *prefix in own) if ([path hasPrefix:prefix]) { mine = YES; break; }
        if (!mine) {
            foreign++;
            [areas addObject:wq_sample_area(path)];
        }
    }
    wq_log(@"scan: fsgetpath sample: %lu of %lu ids resolve, %lu outside WQ Files (ids up to %lld, %.1f s)",
           (unsigned long)resolved, (unsigned long)sampled, (unsigned long)foreign, (long long)maxInode,
           CFAbsoluteTimeGetCurrent() - started);
    if (areas.count) {
        NSArray *top = [areas.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSUInteger ca = [areas countForObject:a], cb = [areas countForObject:b];
            return ca > cb ? NSOrderedAscending : ca < cb ? NSOrderedDescending : [a compare:b];
        }];
        NSMutableArray *parts = [NSMutableArray new];
        for (NSString *area in [top subarrayWithRange:NSMakeRange(0, MIN(top.count, (NSUInteger)12))])
            [parts addObject:[NSString stringWithFormat:@"%@ x%lu", area, (unsigned long)[areas countForObject:area]]];
        wq_log(@"scan: resolvable areas: %@", [parts componentsJoinedByString:@", "]);
    }
    double elapsed = CFAbsoluteTimeGetCurrent() - started;
    if (idsPerSecond) *idsPerSecond = elapsed > 0 ? sampled / elapsed : 0;
    return foreign > 0;
}

// Full scans (every file id) take minutes on a well-used device. The UI
// confirms them first and shows their progress; without a UI hook (or when
// the app isn't in front) they don't start.
static BOOL (*gFullScanConfirm)(NSString *what, int64_t ids, double seconds);
static void (*gFullScanProgress)(int64_t done, int64_t total, BOOL finished);
static _Atomic BOOL gFullScanDeclined;

void wq_set_full_scan_ui(BOOL (*confirm)(NSString *what, int64_t ids, double seconds),
                         void (*progress)(int64_t done, int64_t total, BOOL finished))
{
    gFullScanConfirm = confirm;
    gFullScanProgress = progress;
}

BOOL wq_full_scan_was_declined(void)
{
    return atomic_load(&gFullScanDeclined);
}

// Asks before a full scan. Returns the scan's stop token, or nil when the user
// (or the missing UI) declined.
static WQScanCancellation *wq_full_scan_begin(NSString *what, int64_t ids, double seconds)
{
    if (!gFullScanConfirm || !gFullScanConfirm(what, ids, seconds)) {
        atomic_store(&gFullScanDeclined, YES);
        wq_log(@"scan: full scan of %@ not started (%lld ids, about %.0f s)", what, (long long)ids, seconds);
        return nil;
    }
    atomic_store(&gFullScanDeclined, NO);
    WQScanCancellation *stop = [WQScanCancellation new];
    return stop;
}

static void wq_full_scan_end(WQScanCancellation *stop)
{
    if (gFullScanProgress) gFullScanProgress(0, 0, YES);
    if (stop.isCancelled) wq_log(@"scan: full scan stopped");
}

// Rough duration of a full scan from a single-thread sample rate.
static double wq_full_scan_estimate(int64_t ids, double sampleRate)
{
    NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    double workers = MAX(2.0, MIN(8.0, cores > 2 ? (double)cores - 2 : 1.0));
    double rate = (sampleRate > 0 ? sampleRate : 15000.0) * workers * 0.8;
    return ids / rate;
}

static NSArray<NSString *> *(*gContainerListProvider)(NSString *storeHint);

void wq_set_container_list_provider(NSArray<NSString *> *(*provider)(NSString *storeHint))
{
    gContainerListProvider = provider;
}

static BOOL wq_is_ls_store_name(const char *path)
{
    const char *name = strrchr(path, '/');
    name = name ? name + 1 : path;
    size_t len = strlen(name);
    return len > 33 && strncmp(name, "com.apple.LaunchServices-", 25) == 0 && strcmp(name + len - 8, ".csstore") == 0;
}

// The LaunchServices database is rewritten on every app install or update, so
// its id is among the newest: scan down from the top and stop at the first.
static const CFTimeInterval kWQStoreSearchLimit = 20;

// *timedOut (when given): the search hit its time limit before covering
// every id, so finding nothing proves nothing. A complete search that
// finds nothing leaves it NO.
static NSString *wq_scan_for_ls_store(fsid_t fsid, int64_t maxInode, qos_class_t qos, WQScanProgress progress,
                                      BOOL *timedOut)
{
    if (timedOut) *timedOut = NO;
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    const int64_t chunk = 32768;
    int64_t chunks = (maxInode + chunk - 1) / chunk;
    __block int64_t nextChunk = 0, done = 0;
    __block NSString *found = nil;
    __block BOOL hitTimeLimit = NO;
    NSLock *lock = [NSLock new];
    WQScanCancellation *stop = [WQScanCancellation new];
    NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    size_t workers = (size_t)MAX((NSUInteger)1, MIN((NSUInteger)4, cores / 2));
    dispatch_apply(workers, dispatch_get_global_queue(qos, 0), ^(size_t __unused w) {
        fsid_t id = fsid;
        char buf[1200];
        NSUInteger none[8] = {0};
        for (;;) {
            if (stop.isCancelled) return;
            [lock lock];
            int64_t c = nextChunk++;
            [lock unlock];
            if (c >= chunks) return;
            // Normally found among the newest ids within seconds; past the
            // limit the full scan is the better way (and asks first).
            if (CFAbsoluteTimeGetCurrent() - started > kWQStoreSearchLimit) {
                [lock lock];
                hitTimeLimit = YES;
                [lock unlock];
                [stop cancel];
                return;
            }
            int64_t last = maxInode - c * chunk, first = MAX((int64_t)1, last - chunk + 1);
            for (int64_t ino = last; ino >= first; ino--) {
                if ((ino & 127) == 0 && stop.isCancelled) return;
                if (fsgetpath(buf, sizeof(buf), &id, (uint64_t)ino) <= 0 || !wq_is_ls_store_name(buf)) continue;
                [lock lock];
                if (!found) found = [NSString stringWithUTF8String:buf];
                [lock unlock];
                [stop cancel];
                return;
            }
            [lock lock];
            done += last - first + 1;
            int64_t nowDone = done;
            [lock unlock];
            if (progress && !stop.isCancelled) progress(nowDone, maxInode, none);
        }
    });
    if (timedOut) *timedOut = hitTimeLimit && !found;
    return found;
}

NSString *wq_locate_ls_store(BOOL *completed)
{
    if (completed) *completed = NO;
    struct statfs sfs = {0};
    if (statfs("/private/var/mobile", &sfs) != 0 && statfs("/private/var", &sfs) != 0) return nil;
    int64_t maxInode = wq_volume_max_inode(sfs.f_fsid, NULL);
    if (maxInode <= 0) return nil;
    BOOL timedOut = NO;
    NSString *path = wq_scan_for_ls_store(sfs.f_fsid, maxInode, QOS_CLASS_USER_INITIATED, nil, &timedOut);
    if (completed) *completed = !timedOut;
    return path;
}

// The LaunchServices database keeps containers of earlier installs that no
// longer exist. Drop those (lstat says ENOENT even without access); keep
// anything that exists or can't be checked.
static NSArray<NSString *> *wq_existing_containers(NSArray<NSString *> *paths, NSUInteger *dropped)
{
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:paths.count];
    struct stat st;
    for (NSString *path in paths) {
        if (lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT) { (*dropped)++; continue; }
        [kept addObject:path];
    }
    return kept;
}

// The App Data and Extensions lists from the LaunchServices database.
static NSDictionary<NSString *, NSArray<NSString *> *> *wq_containers_from_ls_store(NSArray<NSString *> *roots, fsid_t fsid,
                                                                                   qos_class_t qos, WQScanProgress progress)
{
    if (!gContainerListProvider) return nil;
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    NSArray<NSString *> *paths = gContainerListProvider(nil);
    NSString *how = @"remembered location";
    if (paths.count < 2) {
        int64_t probeInode = 0;
        int64_t maxInode = wq_volume_max_inode(fsid, &probeInode);
        if (maxInode <= 0) return nil;
        BOOL timedOut = NO;
        NSString *store = wq_scan_for_ls_store(fsid, maxInode, qos, progress, &timedOut);
        if (!store) {
            wq_log(@"scan: no LaunchServices database found by id (%.1f s%@)",
                   CFAbsoluteTimeGetCurrent() - started, timedOut ? @", search timed out" : @"");
            return nil;
        }
        paths = gContainerListProvider(store);
        how = [NSString stringWithFormat:@"found by id in %.1f s", CFAbsoluteTimeGetCurrent() - started];
        if (paths.count < 2) {
            wq_log(@"scan: the LaunchServices database at %@ lists no containers", store);
            return nil;
        }
    }
    NSUInteger stale = 0;
    NSMutableArray *normalized = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *path in paths) [normalized addObject:wq_norm(path)];
    paths = wq_existing_containers(normalized, &stale);
    if (stale) wq_log(@"scan: %lu containers in the LaunchServices database no longer exist (earlier installs); skipped", (unsigned long)stale);
    NSMutableDictionary<NSString *, NSMutableArray *> *byRoot = [NSMutableDictionary new];
    for (NSString *root in roots) byRoot[root] = [NSMutableArray new];
    for (NSString *path in paths) [byRoot[path.stringByDeletingLastPathComponent] addObject:path];
    if ([byRoot[roots[0]] count] < 2) return nil;
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *root in roots) result[root] = [byRoot[root] sortedArrayUsingSelector:@selector(compare:)];
    wq_log(@"scan: %lu apps, %lu extensions from the LaunchServices database (%@); daemon containers aren't listed there",
           (unsigned long)[result[roots[0]] count], (unsigned long)[result[roots[1]] count], how);
    return result;
}


// inodeOnly: skip the container manager and LaunchServices shortcuts and scan
// ids (iOS 26 Internal Daemons, which no database lists).
static NSDictionary<NSString *, NSArray<NSString *> *> *wq_run_shared_scan(fsid_t fsid, qos_class_t qos, BOOL inodeOnly)
{
    NSArray<NSString *> *roots = wq_shared_scan_roots();
    atomic_store(&gFullScanDeclined, NO);
    if (inodeOnly) goto inodeScan;
    {
    NSString *mcmSummary = nil;
    WQM_PERF_BEGIN(perfStep);
    NSDictionary<NSString *, NSArray<NSString *> *> *listed = wq_mcm_list_containers(roots, &mcmSummary);
    WQM_PERF_END(perfStep, @"containers.mcm", @"%lu apps", (unsigned long)[listed[roots[0]] count]);
    wq_log(@"scan: %@", mcmSummary);
    // Other apps' containers listed: no scan needed. A list with only this
    // app's own container is not enough.
    if ([listed[roots[0]] count] > 1) return listed;
    NSString *lsSummary = nil;
    WQM_PERF_RESTART(perfStep);
    NSDictionary<NSString *, NSArray<NSString *> *> *lsListed = wq_lsapi_list_containers(roots, &lsSummary);
    WQM_PERF_END(perfStep, @"containers.lsapi", @"%lu apps", (unsigned long)[lsListed[roots[0]] count]);
    wq_log(@"scan: %@", lsSummary);
    if (!wq_system_areas_reachable() && [lsListed[roots[0]] count] > 1) {
        // The API doesn't list daemon containers; those still need the scan
        // on releases where it works, so only skip it when apps are covered.
        NSMutableDictionary *merged = [lsListed mutableCopy];
        if (![merged[roots[2]] count]) merged[roots[2]] = @[];
        return merged;
    }
    {
        // A full scan is tens of millions of ids (minutes, up to most of an
        // hour); the database lists the same app and extension containers.
        WQScanProgress report = ^(int64_t done, int64_t total, const NSUInteger *__unused counts) {
            void (^progress)(int64_t, int64_t, NSUInteger) = nil;
            @synchronized (gSharedScanGuard) { progress = gScanProgress; }
            if (progress) progress(done, total, 0);
        };
        WQM_PERF_RESTART(perfStep);
        NSDictionary *fromStore = wq_containers_from_ls_store(roots, fsid, qos, report);
        WQM_PERF_END(perfStep, @"containers.lsstore", @"%lu apps", (unsigned long)[fromStore[roots[0]] count]);
        if (fromStore) return fromStore;
    }
    }
inodeScan:;
    WQM_PERF_BEGIN(perfProbe);
    int64_t probeInode = 0;
    int64_t maxInode = wq_volume_max_inode(fsid, &probeInode);
    WQM_PERF_END(perfProbe, @"containers.inode-probe", @"max id %lld%@", maxInode, inodeOnly ? @" (ids only)" : @"");
    if (maxInode <= 0) {
        wq_log(@"enumerate containers: dynamic inode limit unavailable; refusing to present a fixed-range partial scan as complete");
        return nil;
    }
    if (maxInode > INT64_MAX - 32768) {
        wq_log(@"enumerate containers: inode bound is too large to scan safely");
        return nil;
    }
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSString *whyFull = nil;
    NSDictionary *cache = wq_scan_cache_load(fsid, probeInode, now, &whyFull);
    int64_t firstId = 1;
    NSTimeInterval fullAt = now;
    NSUInteger dropped = 0;
    NSMutableArray<NSMutableDictionary<NSString *, NSNumber *> *> *known = [NSMutableArray new];
    for (NSString *root in roots) {
        [known addObject:cache ? wq_scan_verify(fsid, cache[@"roots"][root], &dropped) : [NSMutableDictionary new]];
    }
    if (cache) {
        firstId = [cache[@"probe"] longLongValue] + 1;
        fullAt = [cache[@"fullAt"] doubleValue];
    }
    double sampleRate = 0;
    if (!cache && !wq_fsgetpath_sees_others(fsid, maxInode, &sampleRate)) {
        wq_log(@"scan: on this iOS version fsgetpath only resolves WQ Files' own files, so containers can't be found by scanning");
        return nil;
    }
    WQScanCancellation *stop = nil;
    if (!cache) {
        stop = wq_full_scan_begin(inodeOnly ? @"Internal Daemons" : @"the app folders", maxInode,
                                  wq_full_scan_estimate(maxInode, sampleRate));
        if (!stop) return nil;
        qos = QOS_CLASS_USER_INITIATED;
    }
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    WQScanProgress report = ^(int64_t done, int64_t total, const NSUInteger *counts) {
        void (^progress)(int64_t, int64_t, NSUInteger) = nil;
        NSUInteger index = 0;
        @synchronized (gSharedScanGuard) { progress = gScanProgress; index = gScanProgressIndex; }
        if (progress) progress(done, total, (index < roots.count ? known[index].count : 0) + (index < 8 ? counts[index] : 0));
        if (stop && gFullScanProgress) gFullScanProgress(done, total, NO);
    };
    NSArray *lists = wq_scan_children(fsid, firstId, maxInode, roots, stop, qos, stop != nil, report);
    if (stop) wq_full_scan_end(stop);
    if (!lists) return nil;
    NSMutableDictionary *saved = [NSMutableDictionary new];
    NSMutableDictionary *scan = [NSMutableDictionary new];
    for (NSUInteger i = 0; i < roots.count; i++) {
        [known[i] addEntriesFromDictionary:lists[i]];
        saved[roots[i]] = known[i];
        scan[roots[i]] = wq_sorted_paths(known[i]);
    }
    double seconds = CFAbsoluteTimeGetCurrent() - started;
    int64_t ids = maxInode >= firstId ? maxInode - firstId + 1 : 0;
    wq_log(@"scan: %@ ids %lld-%lld (%lld ids) in %.1f s (%.0f ids/s, %@); %lu apps, %lu extensions, %lu daemons%@",
           cache ? @"new" : [NSString stringWithFormat:@"full (%@)", whyFull ?: @"no saved scan"],
           (long long)firstId, (long long)maxInode, (long long)ids, seconds, seconds > 0 ? ids / seconds : 0,
           qos == QOS_CLASS_USER_INITIATED ? @"foreground" : @"background",
           (unsigned long)known[0].count, (unsigned long)known[1].count, (unsigned long)known[2].count,
           dropped ? [NSString stringWithFormat:@"; %lu removed since the last scan", (unsigned long)dropped] : @"");
    wq_check_scan_completion(fsid, probeInode, @"containers");
    wq_scan_cache_save(fsid, probeInode, fullAt, saved);
    return scan;
}

// One scan per slot runs at a time. On iOS 26 the Internal Daemons id scan
// (most of an hour the first time) has its own slot, so the lists that come
// from the LaunchServices database never wait for it.
@interface WQScanSlot : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<NSString *> *> *scan;
@property (nonatomic) NSTimeInterval at;
/// Bumped by invalidation, so a scan that started before it cannot
/// refill the cache with pre-invalidation data when it finishes.
@property (nonatomic) NSUInteger generation;
@property (nonatomic, strong) dispatch_group_t group;
@property (nonatomic, strong) NSMutableDictionary *box;
@end
@implementation WQScanSlot
@end

static WQScanSlot *wq_scan_slot(BOOL inode)
{
    static WQScanSlot *slots[2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ slots[0] = [WQScanSlot new]; slots[1] = [WQScanSlot new]; });
    return slots[inode ? 1 : 0];
}

static void wq_scan_slots_clear(void)
{
    for (int i = 0; i < 2; i++) {
        WQScanSlot *slot = wq_scan_slot(i == 1);
        slot.scan = nil;
        slot.at = 0;
        slot.generation += 1;
    }
}

static NSArray<NSString *> *wq_shared_children(NSString *base, fsid_t fsid, WQScanCancellation *cancellation,
                                               void (^progress)(int64_t, int64_t, NSUInteger))
{
    wq_shared_scan_setup();
    NSUInteger baseIndex = [wq_shared_scan_roots() indexOfObject:base];
    // iOS 26 lists apps and extensions from the LaunchServices database; only
    // Internal Daemons need the (long) id scan.
    BOOL inodeOnly = [base isEqualToString:@"/private/var/mobile/Containers/Data/InternalDaemon"];
    WQScanSlot *slot = wq_scan_slot(inodeOnly);
    id owner = [NSObject new];
    dispatch_group_t group = nil;
    NSMutableDictionary *box = nil;
    @synchronized (gSharedScanGuard) {
        if (slot.scan && NSDate.date.timeIntervalSinceReferenceDate - slot.at < kWQSharedScanTTL) {
            NSArray *cached = slot.scan[base];
            WQM_PERF_BEGIN(perfCached);
            WQM_PERF_END(perfCached, @"containers.list", @"%@: %lu from the cached list",
                         base.lastPathComponent, (unsigned long)cached.count);
            if (progress) progress(1, 1, cached.count);
            return cached;
        }
        if (progress) {
            gScanProgress = [progress copy];
            gScanProgressIndex = baseIndex;
            gScanProgressOwner = owner;
        }
        if (!slot.group) {
            // A screen waiting for the result gets foreground priority; the
            // worker count stays at half the cores either way.
            qos_class_t qos = progress ? QOS_CLASS_USER_INITIATED : QOS_CLASS_UTILITY;
            dispatch_group_t started = dispatch_group_create();
            NSMutableDictionary *startedBox = [NSMutableDictionary new];
            NSUInteger generation = slot.generation;
            slot.group = started;
            slot.box = startedBox;
            dispatch_group_enter(started);
            dispatch_async(dispatch_get_global_queue(qos, 0), ^{
                NSDictionary *scan = nil;
                WQM_PERF_BEGIN(perfShared);
                @try {
                    scan = wq_run_shared_scan(fsid, qos, inodeOnly);
                } @catch (NSException *exception) {
                    wq_log(@"scan: exception %@", exception.reason);
                }
                WQM_PERF_END(perfShared, @"containers.list", @"%@ run: %@", inodeOnly ? @"ids only" : @"full",
                             scan ? @"listed" : @"failed");
                @synchronized (gSharedScanGuard) {
                    if (scan) {
                        // Waiters who asked before invalidation still get
                        // their result; it just must not become the cache.
                        startedBox[@"scan"] = scan;
                        if (slot.generation == generation) {
                            slot.scan = scan;
                            slot.at = NSDate.date.timeIntervalSinceReferenceDate;
                        }
                    }
                    slot.group = nil;
                    slot.box = nil;
                }
                dispatch_group_leave(started);
            });
        }
        group = slot.group;
        box = slot.box;
    }
    BOOL cancelled = NO;
    while (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC)) != 0) {
        if (cancellation.isCancelled) { cancelled = YES; break; }
    }
    NSArray<NSString *> *result = nil;
    @synchronized (gSharedScanGuard) {
        if (gScanProgressOwner == owner) { gScanProgress = nil; gScanProgressOwner = nil; }
        if (!cancelled) result = box[@"scan"][base];
    }
    return result;
}

NSArray<NSString *> *wq_enumerate(NSString *dir, int64_t maxInode, WQScanCancellation *cancellation,
                                  void (^progress)(int64_t, int64_t, NSUInteger))
{
    if (cancellation.isCancelled) return nil;
    NSString *base = wq_norm(dir);  // /private/var/... form
    struct stat baseStat = {0};
    int baseError = lstat(base.fileSystemRepresentation, &baseStat);
    if (baseError == 0 && !S_ISDIR(baseStat.st_mode)) {
        wq_log(@"enumerate %@: base is not a directory", dir);
        return nil;
    }
    if (baseError != 0 && errno != EACCES && errno != EPERM) {
        wq_log(@"enumerate %@: base is missing (%@)", dir, wq_errno(errno));
        return nil;
    }
    struct statfs sfs;
    if (statfs(base.fileSystemRepresentation, &sfs) != 0) {
        // The container parent may not even be stat-able without a token. In
        // that case fall back to the data volume's fsid and let fsgetpath do
        // the work; a denied parent is not the same thing as a missing parent.
        if (statfs("/private/var/mobile", &sfs) != 0) {
            wq_log(@"enumerate %@: statfs failed (%@)", dir, wq_errno(errno));
            return nil;
        }
    }
    fsid_t fsid = sfs.f_fsid;
    BOOL dynamicBound = maxInode <= 0;
    if (dynamicBound && [wq_shared_scan_roots() containsObject:base])
        return wq_shared_children(base, fsid, cancellation, progress);
    // iOS 26: a full scan takes about 40 minutes; the LaunchServices database
    // lists the group containers of installed apps.
    if (dynamicBound && !wq_system_areas_reachable() && gContainerListProvider &&
        [base isEqualToString:@"/private/var/mobile/Containers/Shared/AppGroup"]) {
        NSArray<NSString *> *all = gContainerListProvider(nil);
        if (all.count) {
            NSMutableArray *groups = [NSMutableArray new];
            for (NSString *path in all)
                if ([wq_norm(path).stringByDeletingLastPathComponent isEqualToString:base]) [groups addObject:wq_norm(path)];
            NSUInteger stale = 0;
            groups = [wq_existing_containers(groups, &stale) mutableCopy];
            [groups sortUsingSelector:@selector(compare:)];
            wq_log(@"enumerate %@: %lu group containers from the LaunchServices database%@", dir, (unsigned long)groups.count,
                   stale ? [NSString stringWithFormat:@" (%lu no longer exist, skipped)", (unsigned long)stale] : @"");
            if (progress) progress(1, 1, groups.count);
            return groups;
        }
    }
    int64_t probeInode = 0;
    if (dynamicBound) {
        maxInode = wq_volume_max_inode(fsid, &probeInode);
        if (maxInode <= 0) {
            wq_log(@"enumerate %@: dynamic inode limit unavailable; refusing to present a fixed-range partial scan as complete", dir);
            return nil;
        }
    }
    if (maxInode > INT64_MAX - 32768) {
        wq_log(@"enumerate %@: inode bound is too large to scan safely", dir);
        return nil;
    }
    WQScanCancellation *stop = nil;
    if (dynamicBound) {
        stop = wq_full_scan_begin(base.lastPathComponent, maxInode, wq_full_scan_estimate(maxInode, 0));
        if (!stop) return nil;
    }
    // Either the caller's cancellation or the scan window's Stop ends it.
    WQScanCancellation *either = stop ?: cancellation;
    if (stop && cancellation) {
        either = [WQScanCancellation new];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            while (!either.isCancelled) {
                if (stop.isCancelled || cancellation.isCancelled) { [either cancel]; break; }
                usleep(200000);
            }
        });
    }
    NSArray *lists = wq_scan_children(fsid, 1, maxInode, @[base], either, QOS_CLASS_USER_INITIATED, stop != nil,
        ^(int64_t done, int64_t total, const NSUInteger *counts) {
            if (progress) progress(done, total, counts[0]);
            if (stop && gFullScanProgress) gFullScanProgress(done, total, NO);
        });
    if (stop) { wq_full_scan_end(stop); [either cancel]; }
    if (!lists) return nil;
    if (dynamicBound) wq_check_scan_completion(fsid, probeInode, dir);
    return wq_sorted_paths(lists.firstObject);
}

BOOL wq_stat(NSString *path, struct stat *st)
{
    if (lstat(path.fileSystemRepresentation, st) == 0) return YES;
    if (!wq_is_denied(errno)) return NO;
    NSString *parent = path.stringByDeletingLastPathComponent;
    if (!wq_grant_acquire(parent)) return NO;
    int result = lstat(path.fileSystemRepresentation, st);
    int failure = errno;
    wq_grant_release(parent);
    if (result == 0) return YES;
    errno = failure;
    return NO;
}

static WQMeasureResult wq_measure_tree_budgeted_reporting(
    NSString *dir, WQScanCancellation *cancellation, unsigned long long *bytes,
    WQMeasureBudget budget, void (^directoryResult)(NSString *, unsigned long long, BOOL))
{
    if (cancellation.isCancelled) return WQMeasureResultCancelled;
    struct stat st = {0};
    if (!wq_stat(dir, &st)) {
        struct stat direct = {0};
        if (lstat(dir.fileSystemRepresentation, &direct) != 0 &&
            (errno == ENOENT || errno == ENOTDIR)) return WQMeasureResultMissing;
        return WQMeasureResultLimited;
    }
    if (!S_ISDIR(st.st_mode)) return WQMeasureResultLimited;
    // Listed with getattrlistbulk: many entries per system call. The system
    // enumerator used before was slower on a device and left some files out of
    // the total (docs/SCAN_INDEX_PLAN.md §9.1).
    int fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    BOOL borrowed = NO;
    if (fd < 0 && wq_is_denied(errno)) {
        borrowed = wq_grant_acquire(dir);
        if (borrowed) fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    }
    if (fd < 0) {
        int failure = errno;
        if (borrowed) wq_grant_release(dir);
        errno = failure;
        wq_log(@"measure: cannot open %@ (%@)", dir, wq_errno(errno));
        return WQMeasureResultLimited;
    }
    unsigned long long total = 0;
    WQBulkMeasureOutcome outcome;
    if (directoryResult) {
        outcome = WQBulkMeasureWithDirectoryResults(
            fd, budget.maxEntries, budget.maxSeconds,
            ^BOOL { return cancellation.isCancelled; },
            ^(NSString *relativePath, unsigned long long folderBytes, BOOL complete) {
                NSString *path = relativePath.length
                    ? [dir stringByAppendingPathComponent:relativePath] : dir;
                directoryResult(path, folderBytes, complete);
            }, &total, NULL);
    } else {
        outcome = WQBulkMeasure(fd, budget.maxEntries, budget.maxSeconds,
                                ^BOOL { return cancellation.isCancelled; }, &total, NULL);
    }
    close(fd);
    if (borrowed) wq_grant_release(dir);
    if (cancellation.isCancelled || outcome == WQBulkMeasureStopped) return WQMeasureResultCancelled;
    if (bytes) *bytes = total;
    if (outcome == WQBulkMeasureOverBudget) return WQMeasureResultBudgetExceeded;
    if (outcome == WQBulkMeasureLimited) {
        wq_log(@"measure: part of %@ could not be read", dir);
        return WQMeasureResultLimited;
    }
    return WQMeasureResultKnown;
}
WQMeasureResult wq_measure_tree_budgeted(NSString *dir, WQScanCancellation *cancellation,
                                         unsigned long long *bytes, WQMeasureBudget budget)
{
    return wq_measure_tree_budgeted_reporting(dir, cancellation, bytes, budget, nil);
}
WQMeasureResult wq_measure_tree(NSString *dir, WQScanCancellation *cancellation, unsigned long long *bytes)
{
    WQMeasureBudget unlimited = {0, 0};
    return wq_measure_tree_budgeted(dir, cancellation, bytes, unlimited);
}

NSString *const WQChildNameKey = @"name";
NSString *const WQChildPathKey = @"path";
NSString *const WQChildIsDirectoryKey = @"isDirectory";
NSString *const WQChildBytesKey = @"bytes";
NSString *const WQChildLimitedKey = @"limited";

NSArray<NSDictionary<NSString *, id> *> *wq_measure_children(NSString *dir, WQScanCancellation *cancellation,
                                                            WQMeasureBudget budget, WQMeasureResult *result)
{
    return wq_measure_children_cached(dir, cancellation, budget, nil, nil, result);
}
NSArray<NSDictionary<NSString *, id> *> *wq_measure_children_cached(
    NSString *dir, WQScanCancellation *cancellation, WQMeasureBudget budget,
    NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *cachedFolderSizes,
    NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> **measuredFolderSizes,
    WQMeasureResult *result)
{
    if (result) *result = WQMeasureResultMissing;
    if (measuredFolderSizes) *measuredFolderSizes = @{};
    if (cancellation.isCancelled) {
        if (result) *result = WQMeasureResultCancelled;
        return nil;
    }
    struct stat root = {0};
    if (!wq_stat(dir, &root)) {
        BOOL missing = lstat(dir.fileSystemRepresentation, &root) != 0 &&
                       (errno == ENOENT || errno == ENOTDIR);
        if (result) *result = missing ? WQMeasureResultMissing : WQMeasureResultLimited;
        return nil;
    }
    if (!S_ISDIR(root.st_mode)) {
        wq_log(@"measure children %@: not a directory", dir);
        if (result) *result = WQMeasureResultLimited;
        return nil;
    }
    NSString *errorText = nil;
    NSArray<NSString *> *names = wq_list(dir, &errorText);
    if (!names) {
        wq_log(@"measure children %@: cannot list (%@)", dir, errorText ?: @"unknown error");
        if (result) *result = WQMeasureResultLimited;
        return nil;
    }

    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    BOOL limited = NO;
    BOOL budgetHit = NO;
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *measured = [NSMutableDictionary new];
    NSMutableArray<NSDictionary<NSString *, id> *> *entries =
        [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        if (cancellation.isCancelled) {
            if (result) *result = WQMeasureResultCancelled;
            return nil;
        }
        if (name.length == 0) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        struct stat child = {0};
        if (!wq_stat(path, &child)) {
            limited = YES;
            continue;
        }
        BOOL isDirectory = S_ISDIR(child.st_mode) != 0;
        unsigned long long bytes = 0;
        BOOL childLimited = NO;
        if (isDirectory) {
            NSDictionary<NSString *, NSNumber *> *cached = cachedFolderSizes[path];
            NSNumber *cachedBytes = cached[WQChildBytesKey];
            if ([cachedBytes isKindOfClass:NSNumber.class]) {
                bytes = cachedBytes.unsignedLongLongValue;
                childLimited = [cached[WQChildLimitedKey] boolValue];
            } else {
                WQMeasureBudget remaining = budget;
                if (budget.maxSeconds > 0) {
                    double left = budget.maxSeconds - (CFAbsoluteTimeGetCurrent() - started);
                    if (left <= 0) { budgetHit = YES; break; }
                    remaining.maxSeconds = left;
                }
                void (^recordFolder)(NSString *, unsigned long long, BOOL) = measuredFolderSizes
                    ? ^(NSString *folderPath, unsigned long long folderBytes, BOOL complete) {
                        if (measured.count >= 20000 && !measured[folderPath]) return;
                        measured[folderPath] = @{
                            WQChildBytesKey: @(folderBytes),
                            WQChildLimitedKey: @(!complete),
                        };
                    } : nil;
                WQMeasureResult sub = wq_measure_tree_budgeted_reporting(
                    path, cancellation, &bytes, remaining, recordFolder);
                if (sub == WQMeasureResultCancelled) {
                    if (result) *result = WQMeasureResultCancelled;
                    return nil;
                }
                if (sub == WQMeasureResultBudgetExceeded) budgetHit = YES;
                if (sub != WQMeasureResultKnown) childLimited = YES;
            }
        } else if (S_ISREG(child.st_mode)) {
            bytes = WQMAllocatedBytesForStat(&child);
        } else {
            continue;  // links, sockets, pipes: not user-visible space
        }
        [entries addObject:@{
            WQChildNameKey: name,
            WQChildPathKey: path,
            WQChildIsDirectoryKey: @(isDirectory),
            WQChildBytesKey: @(bytes),
            WQChildLimitedKey: @(childLimited),
        }];
        if (childLimited) limited = YES;
    }

    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        unsigned long long left = [a[WQChildBytesKey] unsignedLongLongValue];
        unsigned long long right = [b[WQChildBytesKey] unsignedLongLongValue];
        if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
        return [a[WQChildNameKey] localizedStandardCompare:b[WQChildNameKey]];
    }];
    if (result) {
        *result = budgetHit ? WQMeasureResultBudgetExceeded
                            : (limited ? WQMeasureResultLimited : WQMeasureResultKnown);
    }
    if (measuredFolderSizes) *measuredFolderSizes = [measured copy];
    return entries;
}


static BOOL wq_directory_current(NSString *path, int fd)
{
    int current = WQOpenDirectoryNoLinksFlags(path, O_SEARCH);
    struct stat a, b;
    BOOL ok = current >= 0 && fstat(current, &a) == 0 && fstat(fd, &b) == 0 && WQSameObject(&a, &b);
    if (current >= 0) close(current);
    return ok;
}

static BOOL wq_remove_entry(int parent, NSString *name, NSString *path, unsigned long long *freed,
                            WQScanCancellation *cancellation);
static BOOL wq_purge_fd_excluding(int fd, NSString *path, NSSet<NSString *> *excludedNames,
                                  unsigned long long *freed, WQScanCancellation *cancellation);

// Purge uses fd-relative removal, so the path is only a swap detector. One
// lstat is enough; reopening every ancestor for every child is needlessly
// expensive on large caches.
static BOOL wq_purge_root_matches(NSString *path, int fd)
{
    struct stat pathStat, fdStat;
    return lstat(path.fileSystemRepresentation, &pathStat) == 0 &&
           fstat(fd, &fdStat) == 0 && WQSameObject(&pathStat, &fdStat);
}

static BOOL wq_purge_fd(int fd, NSString *path, unsigned long long *freed, WQScanCancellation *cancellation)
{
    return wq_purge_fd_excluding(fd, path, nil, freed, cancellation);
}

static BOOL wq_purge_fd_excluding(int fd, NSString *path, NSSet<NSString *> *excludedNames,
                                  unsigned long long *freed, WQScanCancellation *cancellation)
{
    int listing = dup(fd);
    if (listing < 0) return NO;
    DIR *dir = fdopendir(listing);
    if (!dir) { close(listing); return NO; }
    BOOL ok = YES;
    for (;;) {
        if (cancellation.isCancelled) { ok = NO; break; }
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { if (errno) ok = NO; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
        if (!name) { ok = NO; break; }
        if ([excludedNames containsObject:name]) continue;
        WQ_TREE_HOOK(@"purgeChild", path);
        // Fail closed on changed ancestry; all removal remains fd-relative even
        // in the final race window. Symlink children are unlinked, never followed.
        if (!wq_purge_root_matches(path, fd)) { ok = NO; break; }
        if (!wq_remove_entry(fd, name, [path stringByAppendingPathComponent:name], freed, cancellation)) ok = NO;
    }
    if (closedir(dir) != 0) ok = NO;
    return ok;
}

static BOOL wq_remove_entry(int parent, NSString *name, NSString *path, unsigned long long *freed,
                            WQScanCancellation *cancellation)
{
    if (cancellation.isCancelled) return NO;
    const char *item = name.fileSystemRepresentation;
    struct stat before, current;
    if (fstatat(parent, item, &before, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT;
    BOOL directory = S_ISDIR(before.st_mode);
    if (directory) {
        int child = openat(parent, item, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (child < 0 && wq_is_denied(errno) && wq_grant(path))
            child = openat(parent, item, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (child < 0) return NO;
        BOOL ok = fstat(child, &current) == 0 && WQSameObject(&before, &current) &&
            wq_purge_root_matches(path, child) && wq_purge_fd(child, path, freed, cancellation);
        close(child);
        if (!ok) return NO;
    }
    if (fstatat(parent, item, &current, AT_SYMLINK_NOFOLLOW) != 0 || !WQSameObject(&before, &current) ||
        (current.st_mode & S_IFMT) != (before.st_mode & S_IFMT)) return NO;
    int rc = unlinkat(parent, item, directory ? AT_REMOVEDIR : 0);
    if (rc != 0 && wq_is_denied(errno) && wq_grant(path.stringByDeletingLastPathComponent)) {
        if (fstatat(parent, item, &current, AT_SYMLINK_NOFOLLOW) != 0 || !WQSameObject(&before, &current)) return NO;
        rc = unlinkat(parent, item, directory ? AT_REMOVEDIR : 0);
    }
    if (rc == 0 && !directory && freed) *freed += WQMAllocatedBytesForStat(&before);
    if (rc != 0) wq_log(@"purge: %@ -> %@", path, wq_errno(errno));
    return rc == 0;
}

BOOL wq_purge_contents_cancellable(NSString *dir, unsigned long long *freed, WQScanCancellation *cancellation)
{
    if (cancellation.isCancelled) return NO;
    if (!WQAbsolutePathGrammar(WQCanonicalVarPath(dir))) return NO;
    int fd = wq_open_directory(dir);
    if (fd < 0) {
        if (errno == ENOENT) return YES;
        wq_log(@"purge: %@ -> unsafe ancestry or inaccessible (%@)", dir, wq_errno(errno));
        return NO;
    }
    BOOL ok = wq_purge_fd(fd, dir, freed, cancellation);
    close(fd);
    return ok;
}

BOOL wq_purge_contents(NSString *dir, unsigned long long *freed)
{
    return wq_purge_contents_cancellable(dir, freed, nil);
}

BOOL wq_purge_contents_excluding(NSString *dir, NSSet<NSString *> *excludedNames,
                                 unsigned long long *freed)
{
    if (!excludedNames.count) return wq_purge_contents(dir, freed);
    if (!WQAbsolutePathGrammar(WQCanonicalVarPath(dir))) return NO;
    int fd = wq_open_directory(dir);
    if (fd < 0) {
        if (errno == ENOENT) return YES;
        wq_log(@"purge: %@ -> unsafe ancestry or inaccessible (%@)", dir, wq_errno(errno));
        return NO;
    }
    BOOL ok = wq_purge_fd_excluding(fd, dir, excludedNames, freed, nil);
    close(fd);
    return ok;
}

// Flush a completed staging tree without following any links or opening special
// files. This does not claim to snapshot a concurrently changing source tree.
static BOOL wq_sync_entry(int parent, NSString *name, void (^consumeEntry)(void))
{
    if (consumeEntry) consumeEntry();
    struct stat st;
    if (fstatat(parent, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) return NO;
    if (S_ISLNK(st.st_mode)) return YES;
    if (S_ISREG(st.st_mode)) {
        int fd = WQOpenRegularAt(parent, name.fileSystemRepresentation, O_RDONLY, 0);
        if (fd < 0) return NO;
        struct stat current;
        BOOL ok = fstat(fd, &current) == 0 && WQSameObject(&st, &current) && fsync(fd) == 0;
        close(fd); return ok;
    }
    if (!S_ISDIR(st.st_mode)) { errno = EINVAL; return NO; }
    int fd = openat(parent, name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return NO;
    int listing = dup(fd);
    DIR *dir = listing >= 0 ? fdopendir(listing) : NULL;
    if (!dir) { if (listing >= 0) close(listing); close(fd); return NO; }
    BOOL ok = YES;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { if (errno) ok = NO; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *child = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
        if (!child || !wq_sync_entry(fd, child, consumeEntry)) { ok = NO; break; }
    }
    if (closedir(dir) != 0) ok = NO;
    if (ok && fsync(fd) != 0) ok = NO;
    close(fd);
    return ok;
}

static BOOL wq_copy_contents_impl(NSString *srcDir, NSString *dstDir, NSSet<NSString *> *excludedNames,
                                 void (^consumeEntry)(void), NSString **errorText)
{
    srcDir = WQCanonicalVarPath(srcDir);
    dstDir = WQCanonicalVarPath(dstDir);
    if (!WQAbsolutePathGrammar(srcDir) || !WQAbsolutePathGrammar(dstDir) || [srcDir isEqual:dstDir] ||
        [srcDir hasPrefix:[dstDir stringByAppendingString:@"/"]] || [dstDir hasPrefix:[srcDir stringByAppendingString:@"/"]]) {
        if (errorText) *errorText = @"源和目标目录重叠或路径无效";
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    int source = wq_open_directory(srcDir);
    if (source < 0) { if (errorText) *errorText = wq_errno(errno); return NO; }
    int destination = WQCreateDirectoriesNoLinksMode(dstDir, 0755);
    if (destination < 0 && wq_is_denied(errno) && wq_grant(dstDir.stringByDeletingLastPathComponent))
        destination = WQCreateDirectoriesNoLinksMode(dstDir, 0755);
    struct stat srcStat, dstStat;
    if (destination < 0 || fstat(source, &srcStat) != 0 || fstat(destination, &dstStat) != 0 || WQSameObject(&srcStat, &dstStat)) {
        if (errorText) *errorText = @"无法安全打开源和目标文件夹";
        close(source); if (destination >= 0) close(destination); return NO;
    }
    NSError *error = nil;
    NSArray *children = [fm contentsOfDirectoryAtPath:srcDir error:&error];
    if (!children) {
        if (errorText) *errorText = error.localizedDescription ?: @"无法读取源文件夹";
        close(source); close(destination); return NO;
    }
    BOOL allOk = YES;
    NSString *firstFailure = nil;
    // Copies leave out sockets, pipes and device nodes (WQMFileCopy.h), at any depth.
    NSFileManager *copier = WQMCopyingFileManager();
    for (NSString *name in children) {
        if ([excludedNames containsObject:name]) continue;
        if (WQMIsSpecialFileAtPath([srcDir stringByAppendingPathComponent:name])) continue;
        if (!wq_directory_current(srcDir, source) || !wq_directory_current(dstDir, destination)) {
            allOk = NO; firstFailure = firstFailure ?: @"A copy root changed during copying"; break;
        }
        NSString *src = [srcDir stringByAppendingPathComponent:name];
        NSString *dst = [dstDir stringByAppendingPathComponent:name];
        NSString *stageName = [@".wq-copy-stage-" stringByAppendingString:NSUUID.UUID.UUIDString];
        NSString *stagePath = [dstDir stringByAppendingPathComponent:stageName];
        if (mkdirat(destination, stageName.fileSystemRepresentation, 0700) != 0) {
            allOk = NO; firstFailure = firstFailure ?: wq_errno(errno); continue;
        }
        int stage = openat(destination, stageName.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (stage < 0) { allOk = NO; firstFailure = firstFailure ?: wq_errno(errno); continue; }
        NSString *newPath = [stagePath stringByAppendingPathComponent:@"New"];
        WQ_TREE_HOOK(@"copyReady", src);
        NSError *copyError = nil;
        BOOL ok = wq_directory_current(stagePath, stage) && [copier copyItemAtPath:src toPath:newPath error:&copyError];
        if (!ok && wq_grant(src) && wq_directory_current(srcDir, source) && wq_directory_current(stagePath, stage)) {
            if (wq_remove_entry(stage, @"New", newPath, NULL, nil)) {
                NSError *retryError = nil;
                ok = [copier copyItemAtPath:src toPath:newPath error:&retryError];
                if (!ok) copyError = retryError ?: copyError;
            }
        }
        if (ok) ok = wq_sync_entry(stage, @"New", consumeEntry) && fsync(stage) == 0;
        WQ_TREE_HOOK(@"copyStaged", dst);
        if (ok) ok = wq_directory_current(srcDir, source) && wq_directory_current(dstDir, destination) && wq_directory_current(stagePath, stage);
        BOOL installed = NO;
        if (ok) {
            // Under exactly the name the source has (WQMExactPath): through
            // -fileSystemRepresentation a composed character (é, 한, が) would be
            // stored decomposed, the copy would be listed under another name than
            // its source, and the content signature, which covers names, would
            // describe a tree the app never had.
            const char *installName = WQMExactPath(name);
            struct stat previous;
            BOOL exists = fstatat(destination, installName, &previous, AT_SYMLINK_NOFOLLOW) == 0;
            if (!exists && errno != ENOENT) ok = NO;
            if (ok) {
                // Swap retains the previous destination at stage/New until the
                // copy has completed and the new namespace has been flushed.
                installed = renameatx_np(stage, "New", destination, installName, exists ? RENAME_SWAP : RENAME_EXCL) == 0;
                ok = installed && fsync(destination) == 0 && fsync(stage) == 0;
            }
        }
        NSString *failure = ok ? nil : copyError.localizedDescription ?: wq_errno(errno);
        // Never erase the preserved destination if installation durability failed.
        BOOL cleaned = !installed || ok;
        if (cleaned) cleaned = wq_remove_entry(stage, @"New", newPath, NULL, nil);
        close(stage);
        if (cleaned) cleaned = unlinkat(destination, stageName.fileSystemRepresentation, AT_REMOVEDIR) == 0 && fsync(destination) == 0;
        if (!ok || !cleaned) {
            allOk = NO;
            NSString *message = cleaned ? failure : [NSString stringWithFormat:@"%@; staging/recovery contents retained at %@", failure ?: wq_errno(errno), stagePath];
            firstFailure = firstFailure ?: message;
            wq_log(@"copy: %@ -> %@: %@", src, dst, message);
        }
    }
    close(source); close(destination);
    if (errorText && !allOk) *errorText = firstFailure;
    wq_log(@"copy: %@ -> %@ (%lu items) %@", srcDir, dstDir, (unsigned long)children.count, allOk ? @"OK" : @"with errors");
    return allOk;
}

BOOL wq_copy_contents_paced(NSString *srcDir, NSString *dstDir,
                            void (^consumeEntry)(void), NSString **errorText)
{
    return wq_copy_contents_impl(srcDir, dstDir, nil, consumeEntry, errorText);
}

BOOL wq_copy_contents_paced_excluding(NSString *srcDir, NSString *dstDir, NSSet<NSString *> *excludedNames,
                                      void (^consumeEntry)(void), NSString **errorText)
{
    return wq_copy_contents_impl(srcDir, dstDir, excludedNames, consumeEntry, errorText);
}

BOOL wq_copy_entry(NSString *src, NSString *dst, NSString **errorText)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSFileManager *copier = WQMCopyingFileManager();
    NSString *parent = dst.stringByDeletingLastPathComponent;
    NSString *staged = [parent stringByAppendingPathComponent:
                        [@".wq-recopy-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *error = nil;
    BOOL copied = [copier copyItemAtPath:src toPath:staged error:&error];
    if (!copied && wq_grant(src)) {
        [fm removeItemAtPath:staged error:nil];
        error = nil;
        copied = [copier copyItemAtPath:src toPath:staged error:&error];
    }
    if (!copied) {
        [fm removeItemAtPath:staged error:nil];
        if (errorText) *errorText = error.localizedDescription ?: wq_errno(errno);
        return NO;
    }
    // The copy gets exactly the name asked for (WQMExactPath), as in wq_copy_contents_impl.
    struct stat existing;
    BOOL exists = lstat(WQMExactPath(dst), &existing) == 0;
    // Swap when something is already there, so the old copy is never lost
    // before the new one is in place; then drop the old one.
    if (renamex_np(staged.fileSystemRepresentation, WQMExactPath(dst),
                   exists ? RENAME_SWAP : RENAME_EXCL) != 0) {
        if (errorText) *errorText = wq_errno(errno);
        [fm removeItemAtPath:staged error:nil];
        return NO;
    }
    if (exists) [fm removeItemAtPath:staged error:nil];
    return YES;
}

// Container-manager enumeration is a second, permission-independent way to
// map a container path to its identifier. The enumeration pattern is the one
// used by terminal_worse (GPL-3.0); no part-domain traversal is involved. The UUID xattr and the root-only
// metadata plist are the fast paths; this query is the fallback for devices
// or containers where either is unavailable. Paths and identifiers stay in a
// short-lived cache because labels are requested for every row.
static NSObject *gContainerMapLock;
static NSDictionary<NSString *, NSString *> *gContainerMapCache;
static NSTimeInterval gContainerMapCachedAt;

static NSDictionary<NSString *, NSString *> *wq_container_identifier_map(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gContainerMapLock = [NSObject new]; });
    @synchronized (gContainerMapLock) {
        NSTimeInterval now = NSDate.date.timeIntervalSinceReferenceDate;
        if (gContainerMapCache && now - gContainerMapCachedAt < 60)
            return gContainerMapCache;

        NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary new];
        void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
        if (mgr) {
            cq_create_fn create = (cq_create_fn)dlsym(mgr, "container_query_create");
            cq_set_u64_fn setClass = (cq_set_u64_fn)dlsym(mgr, "container_query_set_class");
            cq_iterate_fn iterate = (cq_iterate_fn)dlsym(mgr, "container_query_iterate_results_sync");
            cq_free_fn freeQuery = (cq_free_fn)dlsym(mgr, "container_query_free");
            co_get_path_fn getPath = (co_get_path_fn)dlsym(mgr, "container_object_get_path");
            co_get_id_fn getIdentifier = (co_get_id_fn)dlsym(mgr, "container_object_get_identifier");
            if (!getIdentifier) getIdentifier = (co_get_id_fn)dlsym(mgr, "container_result_get_identifier");
            if (create && setClass && iterate && freeQuery && getPath) {
                const uint64_t classes[] = { 0, 2, 5, 7, 8, 10, 11, 13 };
                for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
                    void *query = create();
                    if (!query) continue;
                    setClass(query, classes[i]);
                    iterate(query, ^bool(void *object) {
                        if (!object) return true;
                        const char *path = getPath(object);
                        const char *ident = getIdentifier ? getIdentifier(object) : NULL;
                        if (!path || !path[0] || !ident || !ident[0]) return true;
                        NSString *p = [NSString stringWithUTF8String:path];
                        NSString *v = [NSString stringWithUTF8String:ident];
                        if (!p.length || !v.length) return true;
                        NSString *key = WQCanonicalVarPath(p);
                        if (key.length && !map[key]) map[key] = v;
                        return true;
                    });
                    freeQuery(query);
                }
            }
            dlclose(mgr);
        }
        gContainerMapCache = map;
        gContainerMapCachedAt = now;
        return gContainerMapCache;
    }
}

void wq_access_clear_caches(void)
{
    // Saved container scan (wq-container-scan.plist in Caches) and
    // the in-memory shared scan.
    NSString *scanPath = wq_scan_cache_path();
    if (scanPath.length)
        [NSFileManager.defaultManager removeItemAtPath:scanPath error:nil];
    wq_enumerate_invalidate();
    // Container identifier map (60-second cache).
    if (gContainerMapLock) {
        @synchronized (gContainerMapLock) {
            gContainerMapCache = nil;
            gContainerMapCachedAt = 0;
        }
    }
    // LaunchServices-API container labels.
    @synchronized (NSNull.null) { gLSAPILabels = nil; }
}

NSDictionary<NSString *, NSString *> *wq_app_group_container_map(void)
{
    NSDictionary<NSString *, NSString *> *all = wq_container_identifier_map();
    if (!all.count) return nil;
    NSMutableDictionary<NSString *, NSString *> *groups = [NSMutableDictionary dictionary];
    for (NSString *path in all) {
        // Only shared group containers; app and extension containers are listed
        // through LaunchServices and must not be relabelled here.
        if ([path containsString:@"/Shared/AppGroup/"]) groups[path] = all[path];
    }
    return groups.count ? groups : nil;
}

static NSString *(*gContainerLabelResolver)(NSString *path);

void wq_set_container_label_resolver(NSString *(*resolver)(NSString *path))
{
    gContainerLabelResolver = resolver;
}

NSString *wq_container_label(NSString *dir)
{
    char buf[512];
    ssize_t len = getxattr(dir.fileSystemRepresentation, "com.apple.containermanager.identifier", buf, sizeof(buf) - 1, 0, 0);
    if (len > 0) {
        buf[len] = 0;
        return [NSString stringWithUTF8String:buf];
    }
    // Reading the attribute can need a token on the container: ask, try again.
    if (wq_grant(dir)) {
        len = getxattr(dir.fileSystemRepresentation, "com.apple.containermanager.identifier", buf, sizeof(buf) - 1, 0, 0);
        if (len > 0) {
            buf[len] = 0;
            return [NSString stringWithUTF8String:buf];
        }
    }
    // Prefer the container-manager query over the metadata plist: it needs no
    // file permission and can also label containers whose plist is root-only.
    NSString *fromAPI = nil;
    @synchronized (NSNull.null) { fromAPI = gLSAPILabels[wq_norm(dir)]; }
    if (fromAPI.length) return fromAPI;
    NSString *queried = wq_container_identifier_map()[WQCanonicalVarPath(dir)];
    if (queried.length) return queried;
    // The LaunchServices database maps app and extension data containers to
    // bundle ids (set by the app; this file doesn't depend on that module).
    NSString *resolved = gContainerLabelResolver ? gContainerLabelResolver(WQCanonicalVarPath(dir)) : nil;
    if (resolved.length) return resolved;
    // The metadata plist is usually root-only (mode 600); only try it when the
    // owner and mode let this app read it, so the Log isn't flooded.
    NSString *meta = [dir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
    if (wq_permission_hint(meta, NO)) return nil;
    NSData *data = wq_read(meta, 256 * 1024, NULL);
    if (!data) return nil;
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
    id ident = [plist isKindOfClass:NSDictionary.class] ? plist[@"MCMMetadataIdentifier"] : nil;
    return [ident isKindOfClass:NSString.class] ? ident : nil;
}
