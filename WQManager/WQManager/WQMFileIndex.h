#import <Foundation/Foundation.h>
#import <sys/types.h>
#import "WQMFileCatalog.h"

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// What a catalog was built from: the container's identity and the recursive
/// generation count of its root, which APFS raises on any change anywhere below
/// it (docs/SCAN_INDEX_PLAN.md §9.5).
typedef struct {
    dev_t device;
    uint64_t inode;
    uint64_t generation;   ///< 0: unknown, never reused
} WQMFileIndexSignature;

/// Whether a catalog built under `stored` still describes a container that now
/// reads `current`. Only complete catalogs, or ones that stopped at a size cap
/// (which the same container would hit again), are reused.
static inline BOOL WQMFileIndexCanReuse(WQMFileIndexSignature stored, WQMFileCatalog *_Nullable catalog,
                                        WQMFileIndexSignature current)
{
    if (!catalog || !stored.generation || stored.generation != current.generation) return NO;
    if (stored.device != current.device || stored.inode != current.inode) return NO;
    if (catalog.complete) return YES;
    NSString *reason = catalog.incompleteReason;
    return [reason isEqualToString:@"over 50,000 files"] || [reason isEqualToString:@"over 100,000 entries"];
}

/// One file catalog per app container, shared by Large Files and Find Files.
/// Every request reads the container's signature again (about a millisecond)
/// and rebuilds the catalog only when it changed, so a second visit, or the
/// other page, does not walk unchanged apps again. Kept in memory only, and
/// dropped on a memory warning.
@interface WQMFileIndex : NSObject

+ (instancetype)shared;

/// The catalog of `app`, reused or rebuilt. Call it off the main thread. Opens
/// the container (grant and identity check) and gives the grant back. Nil when
/// the container cannot be opened. `reused` tells which happened.
/// A request for an app another caller is building waits for that build.
- (nullable WQMFileCatalog *)catalogForApp:(WQMAppModel *)app
                              cancellation:(WQMFileCatalogCancellation *)cancellation
                                    reused:(BOOL *_Nullable)reused;

/// The catalog of a shared (App Group) container at `path`, reused or
/// rebuilt the same way. Nil when the container cannot be opened.
- (nullable WQMFileCatalog *)catalogForSharedContainer:(NSString *)path
                                          cancellation:(WQMFileCatalogCancellation *)cancellation
                                                reused:(BOOL *_Nullable)reused;

- (void)removeAll;

@end

NS_ASSUME_NONNULL_END
