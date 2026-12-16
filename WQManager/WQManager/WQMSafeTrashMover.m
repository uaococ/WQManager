//
//  WQMSafeTrashMover.m
//  WQManager
//

#import "WQMSafeTrashMover.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMLanguageManager.h"
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

// Folders in our own sandbox (the Debug UI fixtures) need no grant; asking the
// container manager for one would only swap our own Caches for nothing.
static BOOL WQMSafeTrashNeedsGrant(NSString *path)
{
    return WQRelativePathInside(NSTemporaryDirectory(), path) == nil;
}

@implementation WQMSafeTrashContainer

- (instancetype)initWithPath:(NSString *)path
                      device:(dev_t)device
                       inode:(ino_t)inode
                  identifier:(NSString *)identifier
    runningBundleIdentifiers:(NSArray<NSString *> *)runningBundleIdentifiers
{
    if ((self = [super init])) {
        _path = [path copy];
        _device = device;
        _inode = inode;
        _identifier = identifier.length ? [identifier copy] : nil;
        _runningBundleIdentifiers = [runningBundleIdentifiers copy] ?: @[];
    }
    return self;
}

+ (instancetype)captureAtPath:(NSString *)path
                   identifier:(NSString *)identifier
     runningBundleIdentifiers:(NSArray<NSString *> *)runningBundleIdentifiers
{
    if (!path.length) return nil;
    if (WQMSafeTrashNeedsGrant(path)) wq_grant(path);
    int fd = WQOpenDirectoryNoLinks(path);
    if (fd < 0) return nil;
    struct stat st;
    BOOL ok = fstat(fd, &st) == 0 && S_ISDIR(st.st_mode);
    close(fd);
    if (!ok) return nil;
    return [[self alloc] initWithPath:path device:st.st_dev inode:st.st_ino
                           identifier:identifier runningBundleIdentifiers:runningBundleIdentifiers];
}

@end

@interface WQMSafeTrashItem ()
@property (nonatomic, copy, readwrite) NSString *originalPath;
@property (nonatomic, copy, readwrite) NSString *displayName;
@property (nonatomic, copy, readwrite) NSString *storedName;
@property (nonatomic, readwrite) BOOL captured;
@property (nonatomic, readwrite) BOOL directory;
@end

@implementation WQMSafeTrashItem {
    struct stat _snapshot;
}

- (void)captureStat:(const struct stat *)st
{
    _snapshot = *st;
    self.captured = YES;
    self.directory = S_ISDIR(st->st_mode);
}

// Same object, same kind. A regular file must also keep its size and
// modification time: a rewrite in place is a different file to the user.
- (BOOL)matchesStat:(const struct stat *)st
{
    if (!self.captured) return NO;
    if (!WQSameObject(st, &_snapshot)) return NO;
    if ((st->st_mode & S_IFMT) != (_snapshot.st_mode & S_IFMT)) return NO;
    if (S_ISREG(st->st_mode)) {
        if (st->st_size != _snapshot.st_size) return NO;
        if (st->st_mtimespec.tv_sec != _snapshot.st_mtimespec.tv_sec ||
            st->st_mtimespec.tv_nsec != _snapshot.st_mtimespec.tv_nsec) return NO;
    }
    return YES;
}

- (NSDictionary<NSString *, id> *)manifestEntryForContainer:(WQMSafeTrashContainer *)container
{
    return @{
        @"Name": self.storedName,
        @"DisplayName": self.displayName,
        @"OriginalPath": self.originalPath,
        @"BundleID": container.identifier ?: @"",
        @"Owners": container.runningBundleIdentifiers,
        @"Container": container.path,
        @"ContainerDevice": @((unsigned long long)container.device),
        @"ContainerInode": @((unsigned long long)container.inode),
        @"Bytes": @(self.bytes),
        @"Directory": @(self.directory),
    };
}

@end

@implementation WQMSafeTrashMover

+ (WQMSafeTrashAppsState)containerAppsState:(WQMSafeTrashContainer *)container
{
    return [self containerAppsState:container appsConfirmedClosed:NO];
}

+ (WQMSafeTrashAppsState)containerAppsState:(WQMSafeTrashContainer *)container
                        appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    BOOL unknown = NO, listed = NO;
    for (NSString *bundleIdentifier in container.runningBundleIdentifiers) {
        if (!bundleIdentifier.length) continue;
        listed = YES;
        switch (wq_app_run_state(bundleIdentifier)) {
            case WQAppRunStateRunning: return WQMSafeTrashAppsRunning;
            case WQAppRunStateUnknown: unknown = YES; break;
            case WQAppRunStateNotRunning: break;
        }
    }
    // Nobody on the list is not proof that nobody uses the container.
    if (!listed) unknown = YES;
    return unknown && !appsConfirmedClosed ? WQMSafeTrashAppsUnknown : WQMSafeTrashAppsClosed;
}

/// Opens the container and proves it is still the one the user chose. Returns
/// -1 and sets `outcome` otherwise.
+ (int)openContainer:(WQMSafeTrashContainer *)container
         checkLabel:(BOOL)checkLabel
            outcome:(WQMSafeTrashOutcome *)outcome
{
    if (WQMSafeTrashNeedsGrant(container.path)) wq_grant(container.path);
    int fd = WQOpenDirectoryNoLinks(container.path);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) ||
        st.st_dev != container.device || st.st_ino != container.inode) {
        if (fd >= 0) close(fd);
        *outcome = WQMSafeTrashOutcomeContainerChanged;
        return -1;
    }
    if (checkLabel && container.identifier.length &&
        ![wq_container_label(container.path) isEqualToString:container.identifier]) {
        close(fd);
        *outcome = WQMSafeTrashOutcomeContainerChanged;
        return -1;
    }
    return fd;
}

+ (BOOL)validLeaf:(NSString *)leaf
{
    return leaf.length && ![leaf isEqualToString:@"."] && ![leaf isEqualToString:@".."] &&
        [leaf rangeOfString:@"/"].location == NSNotFound &&
        [leaf rangeOfString:@"\0"].location == NSNotFound;
}

+ (NSArray<WQMSafeTrashItem *> *)captureItemsNamed:(NSArray<NSString *> *)names
                                           inLevel:(NSString *)level
                                         container:(WQMSafeTrashContainer *)container
{
    NSMutableArray<WQMSafeTrashItem *> *items = [NSMutableArray arrayWithCapacity:names.count];
    WQMSafeTrashOutcome ignored = WQMSafeTrashOutcomeMoved;
    int root = [self openContainer:container checkLabel:NO outcome:&ignored];
    NSString *relative = WQRelativePathInside(container.path, level);
    int parent = (root >= 0 && relative) ? WQOpenDirectoryBelow(root, relative) : -1;
    if (root >= 0) close(root);
    for (NSString *name in names) {
        WQMSafeTrashItem *item = [WQMSafeTrashItem new];
        item.displayName = name;
        item.storedName = [NSString stringWithFormat:@"item-%lu", (unsigned long)items.count];
        item.originalPath = [level stringByAppendingPathComponent:name];
        struct stat st;
        if (parent >= 0 && [self validLeaf:name] &&
            fstatat(parent, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0) {
            [item captureStat:&st];
        }
        [items addObject:item];
    }
    if (parent >= 0) close(parent);
    return items;
}

+ (WQMSafeTrashOutcome)moveItem:(WQMSafeTrashItem *)item
                  fromContainer:(WQMSafeTrashContainer *)container
                      toSession:(int)session
            appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    if (!item.captured) return WQMSafeTrashOutcomeItemChanged;
    // Checked per item: an app can be launched while a long batch is moving.
    // Not being able to tell is not the same as closed: nothing moves on a
    // guess, only on the user's word that the apps are closed.
    switch ([self containerAppsState:container appsConfirmedClosed:appsConfirmedClosed]) {
        case WQMSafeTrashAppsRunning: return WQMSafeTrashOutcomeAppRunning;
        case WQMSafeTrashAppsUnknown: return WQMSafeTrashOutcomeAppStateUnknown;
        case WQMSafeTrashAppsClosed: break;
    }

    WQMSafeTrashOutcome outcome = WQMSafeTrashOutcomeMoved;
    int root = [self openContainer:container checkLabel:YES outcome:&outcome];
    if (root < 0) return outcome;

    NSString *leaf = item.originalPath.lastPathComponent;
    NSString *relative = WQRelativePathInside(container.path, item.originalPath.stringByDeletingLastPathComponent);
    if (!relative || ![self validLeaf:leaf] || ![self validLeaf:item.storedName]) {
        close(root);
        return WQMSafeTrashOutcomeUnsafePath;
    }
    int parent = WQOpenDirectoryBelow(root, relative);
    close(root);
    if (parent < 0) return WQMSafeTrashOutcomeUnsafePath;

    struct stat st;
    if (fstatat(parent, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0 || ![item matchesStat:&st]) {
        close(parent);
        return WQMSafeTrashOutcomeItemChanged;
    }
    // RENAME_EXCL: never replace something already in the session.
    if (renameatx_np(parent, leaf.fileSystemRepresentation,
                     session, item.storedName.fileSystemRepresentation, RENAME_EXCL) != 0) {
        int err = errno;
        close(parent);
        if (err == EXDEV) return WQMSafeTrashOutcomeCrossDevice;
        if (err == ENOENT) return WQMSafeTrashOutcomeItemChanged;
        return WQMSafeTrashOutcomeFailed;
    }
    WQSyncDirectory(parent);
    close(parent);
    return WQMSafeTrashOutcomeMoved;
}

+ (NSArray<NSNumber *> *)moveItems:(NSArray<WQMSafeTrashItem *> *)items
                     fromContainer:(WQMSafeTrashContainer *)container
                       intoSession:(NSString *)sessionPath
{
    return [self moveItems:items fromContainer:container intoSession:sessionPath appsConfirmedClosed:NO];
}

+ (NSArray<NSNumber *> *)moveItems:(NSArray<WQMSafeTrashItem *> *)items
                     fromContainer:(WQMSafeTrashContainer *)container
                       intoSession:(NSString *)sessionPath
               appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    NSMutableArray<NSNumber *> *outcomes = [NSMutableArray arrayWithCapacity:items.count];
    int session = WQOpenDirectoryNoLinks(sessionPath);
    for (WQMSafeTrashItem *item in items) {
        WQMSafeTrashOutcome outcome = session >= 0
            ? [self moveItem:item fromContainer:container toSession:session appsConfirmedClosed:appsConfirmedClosed]
            : WQMSafeTrashOutcomeFailed;
        [outcomes addObject:@(outcome)];
    }
    if (session >= 0) {
        WQSyncDirectory(session);
        close(session);
    }
    return outcomes;
}

+ (NSString *)failureSummaryForOutcomes:(NSArray<NSNumber *> *)outcomes
{
    NSUInteger counts[WQMSafeTrashOutcomeFailed + 1] = {0};
    for (NSNumber *outcome in outcomes) {
        NSInteger value = outcome.integerValue;
        if (value < 0 || value > WQMSafeTrashOutcomeFailed) value = WQMSafeTrashOutcomeFailed;
        counts[value] += 1;
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    if (counts[WQMSafeTrashOutcomeAppRunning]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_RUNNING",
            @"%lu 项未移动：相关 App 正在运行。请先在多任务界面完全关闭它，再重试。"),
            (unsigned long)counts[WQMSafeTrashOutcomeAppRunning]]];
    }
    if (counts[WQMSafeTrashOutcomeAppStateUnknown]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_UNKNOWN",
            @"%lu 项未移动：无法确认相关 App 是否已关闭。"),
            (unsigned long)counts[WQMSafeTrashOutcomeAppStateUnknown]]];
    }
    if (counts[WQMSafeTrashOutcomeContainerChanged]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_CONTAINER",
            @"%lu 项未移动：容器已被替换或无法访问。请返回刷新后重试。"),
            (unsigned long)counts[WQMSafeTrashOutcomeContainerChanged]]];
    }
    if (counts[WQMSafeTrashOutcomeUnsafePath]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_PATH",
            @"%lu 项未移动：路径不在容器内，或途经的文件夹是链接。"),
            (unsigned long)counts[WQMSafeTrashOutcomeUnsafePath]]];
    }
    if (counts[WQMSafeTrashOutcomeItemChanged]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_CHANGED",
            @"%lu 项未移动：确认之后它已被修改、替换或删除。请刷新后重试。"),
            (unsigned long)counts[WQMSafeTrashOutcomeItemChanged]]];
    }
    if (counts[WQMSafeTrashOutcomeCrossDevice]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_VOLUME",
            @"%lu 项未移动：它和回收站不在同一个磁盘卷上，WQManager 不会改用复制再删除。"),
            (unsigned long)counts[WQMSafeTrashOutcomeCrossDevice]]];
    }
    if (counts[WQMSafeTrashOutcomeFailed]) {
        [lines addObject:[NSString stringWithFormat:WQML(@"TRASH_OUTCOME_FAILED",
            @"%lu 项移动失败，原位置没有改动。"),
            (unsigned long)counts[WQMSafeTrashOutcomeFailed]]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

@end
