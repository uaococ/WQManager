#import "WQMFileIndex.h"
#import <UIKit/UIKit.h>
#import <sys/attr.h>
#import "WQMAppModel.h"
#import "WQMContainerAccess.h"
#import "WQAccessSafety.h"

/// The container's identity and its root's recursive generation count; the
/// count is 0 where the file system does not keep one.
static WQMFileIndexSignature WQMFileIndexReadSignature(int fd)
{
    WQMFileIndexSignature signature = {0};
    struct stat st;
    if (fstat(fd, &st) != 0) return signature;
    signature.device = st.st_dev;
    signature.inode = st.st_ino;
    struct attrlist request = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_RETURNED_ATTRS,
                                .forkattr = ATTR_CMNEXT_RECURSIVE_GENCOUNT };
    struct { uint32_t length; attribute_set_t returned; uint64_t generation; } __attribute__((packed)) reply = {0};
    if (fgetattrlist(fd, &request, &reply, sizeof(reply), FSOPT_ATTR_CMN_EXTENDED) == 0 &&
        (reply.returned.forkattr & ATTR_CMNEXT_RECURSIVE_GENCOUNT)) {
        signature.generation = reply.generation;
    }
    return signature;
}

@interface WQMFileIndexEntry : NSObject
@property (nonatomic) WQMFileIndexSignature signature;
@property (nonatomic, strong) WQMFileCatalog *catalog;
@end
@implementation WQMFileIndexEntry
@end

@implementation WQMFileIndex {
    NSMutableDictionary<NSString *, WQMFileIndexEntry *> *_entries;
    NSMutableDictionary<NSString *, NSObject *> *_locks;
}

+ (instancetype)shared
{
    static WQMFileIndex *index;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ index = [WQMFileIndex new]; });
    return index;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _entries = [NSMutableDictionary new];
        _locks = [NSMutableDictionary new];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(removeAll)
                                                   name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    }
    return self;
}

- (void)removeAll
{
    @synchronized (self) { [_entries removeAllObjects]; }
}

/// The cache/lock key for a container path: the /var alias canonicalised
/// and trailing slashes dropped, so the same container reached as
/// /var/... and /private/var/... shares one entry and one lock instead
/// of building (and holding) two catalogs.
static NSString *WQMFileIndexKey(NSString *path)
{
    NSString *key = WQCanonicalVarPath(path);
    while (key.length > 1 && [key hasSuffix:@"/"]) {
        key = [key substringToIndex:key.length - 1];
    }
    return key;
}

/// One lock per container, so two pages asking for the same app build it once.
/// Locks are never dropped: a caller may be holding one while another
/// page asks, and handing out a second lock for the same container
/// would let both build at once. The dictionary is bounded by the
/// number of containers seen this launch.
- (NSObject *)lockForKey:(NSString *)key
{
    @synchronized (self) {
        NSObject *lock = _locks[key];
        if (!lock) _locks[key] = lock = [NSObject new];
        return lock;
    }
}

- (WQMFileCatalog *)catalogForApp:(WQMAppModel *)app
                     cancellation:(WQMFileCatalogCancellation *)cancellation
                           reused:(BOOL *)reused
{
    if (reused) *reused = NO;
    if (!app.containerPath.length) return nil;
    NSString *key = WQMFileIndexKey(app.containerPath);
    @synchronized ([self lockForKey:key]) {
        int access = WQMBorrowAppContainer(app);
        if (access < 0) return nil;
        WQMFileIndexSignature current = WQMFileIndexReadSignature(access);
        WQMFileIndexEntry *entry;
        @synchronized (self) { entry = _entries[key]; }
        WQMFileCatalog *catalog = nil;
        if (entry && WQMFileIndexCanReuse(entry.signature, entry.catalog, current)) {
            catalog = entry.catalog;
            if (reused) *reused = YES;
        } else {
            catalog = [WQMFileCatalog scanRoot:app.containerPath cancellation:cancellation];
            // A cancelled walk describes nothing worth keeping.
            if (!cancellation.cancelled && catalog) {
                WQMFileIndexEntry *fresh = [WQMFileIndexEntry new];
                fresh.signature = current;
                fresh.catalog = catalog;
                @synchronized (self) { _entries[key] = fresh; }
            }
        }
        close(access);
        wq_grant_release(app.containerPath);
        return catalog;
    }
}

- (WQMFileCatalog *)catalogForSharedContainer:(NSString *)path
                                 cancellation:(WQMFileCatalogCancellation *)cancellation
                                       reused:(BOOL *)reused
{
    if (reused) *reused = NO;
    if (!path.length) return nil;
    NSString *key = WQMFileIndexKey(path);
    @synchronized ([self lockForKey:key]) {
        if (!wq_grant_acquire(path)) return nil;
        int access = WQOpenDirectoryNoLinks(path);
        if (access < 0) {
            wq_grant_release(path);
            return nil;
        }
        WQMFileIndexSignature current = WQMFileIndexReadSignature(access);
        close(access);
        WQMFileIndexEntry *entry;
        @synchronized (self) { entry = _entries[key]; }
        WQMFileCatalog *catalog = nil;
        if (entry && WQMFileIndexCanReuse(entry.signature, entry.catalog, current)) {
            catalog = entry.catalog;
            if (reused) *reused = YES;
        } else {
            catalog = [WQMFileCatalog scanRoot:path cancellation:cancellation];
            if (!cancellation.cancelled && catalog) {
                WQMFileIndexEntry *fresh = [WQMFileIndexEntry new];
                fresh.signature = current;
                fresh.catalog = catalog;
                @synchronized (self) { _entries[key] = fresh; }
            }
        }
        wq_grant_release(path);
        return catalog;
    }
}

@end
