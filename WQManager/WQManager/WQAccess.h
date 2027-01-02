//
//  WQAccess.h
//  WQ Files
//
//  File access outside the sandbox through the worse_query technique by
//  Taj C (forcequit), https://github.com/forcequitOS/worse_query,
//  GPL-3.0-or-later. This reimplementation is GPL-3.0-or-later as well.
//

#import <Foundation/Foundation.h>
#import "WQMPerf.h"
#import <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

// One line of the access and scan log, written to stderr. Debug/perf builds
// only: in a normal Release build the call and its arguments compile away.
#if WQM_PERF_ENABLED
void wq_log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
#else
#define wq_log(...) ((void)0)
#endif

// Picks the app group the signer actually gave us. Nil when there is none.
NSString *_Nullable wq_app_group(void);

/// App Group names this build was signed with, in entitlement order. Empty when
/// the profile carries no `com.apple.security.application-groups`. The container
/// query cannot enumerate other apps' groups, so this list is the only source of
/// truth for the group this build actually owns.
NSArray<NSString *> *wq_own_app_group_identifiers(void);

// Asks for a sandbox extension covering path (once per path). If the
// worse_query route cannot grant it, falls back to Facet's
// Hotd0g shim only under Facet's four helper roots (including descendants).
// Both grant types use the same borrow-aware table.
// Returns YES when access is held for the path.
BOOL wq_grant(NSString *path);
// Same acquisition path, with a stable failure stage for user-requested diagnostics.
// 0 success; -1 App Group; -2 API; -3 query; -4 preparation/busy;
// -5 result; -6 token; -7 consume; -8 recovery; -9 exception;
// -10 token did not open target; -11 target metadata. No token is returned.
BOOL wq_grant_with_diagnostics(NSString *path, NSInteger *_Nullable failureCode,
                                int *_Nullable systemError);
/// Release the token for a path once it is no longer needed. Keeps the
/// process well below the kernel extension limit during long scans.
void wq_drop_grant(NSString *path);
/// Borrow a grant for the length of one piece of work, and give it back with
/// wq_grant_release. Borrows are counted: wq_drop_grant does not release a
/// borrowed grant and the grant limit never evicts one, so two pieces of work
/// on the same container cannot take access away from each other. The grant is
/// released when the last borrow ends. Release only after a YES. (Callers
/// name the result `borrowed`: YES means this caller owes one release, not
/// that the grant came from a cache.)
BOOL wq_grant_acquire(NSString *path);
void wq_grant_release(NSString *path);

// Directory listing; asks for access when the plain call is refused.
NSArray<NSString *> *_Nullable wq_list(NSString *dir, NSString *_Nullable *_Nullable errorText);

// Reads a whole file (up to maxBytes; 0 = no limit).
NSData *_Nullable wq_read(NSString *path, NSUInteger maxBytes, NSString *_Nullable *_Nullable errorText);

// When Unix permissions (not the sandbox) keep this app out of `path`: an
// explanation for the user; nil if the owner and mode allow it.
NSString *_Nullable wq_permission_hint(NSString *path, BOOL forWriting);

// lstat with access retry. Returns NO if the item does not exist.
BOOL wq_stat(NSString *path, struct stat *st);

// Thread-safe cancellation for expensive filesystem scans.
@interface WQScanCancellation : NSObject
@property (atomic, readonly, getter=isCancelled) BOOL cancelled;
- (void)cancel;
@end

// Discovers direct children of dir by brute-forcing inode numbers with
// fsgetpath (not sandbox-gated), the way KAMUI/bad_query_list do. Needs no
// token on dir. maxInode bounds the scan (0 = up to the newest id on the
// volume); progress is called off the main thread, from several threads.
// Returns absolute child paths, sorted, or nil on failure/cancellation, including
// when the dynamic bound cannot be discovered. No implicit fixed-range fallback.
// With maxInode 0, the App Data, Extensions and Internal Daemons parents are
// scanned together in one pass, reused for 10 minutes (or until
// wq_enumerate_invalidate) and saved: later scans only check the ids created
// since the saved one (a full scan runs weekly). The scan keeps running when
// its caller cancels; concurrent callers wait for that one scan.
// Forget the shared container scan (App Data, Extensions, Internal Daemons),
// so the next wq_enumerate of those scans the ids created since. Call on a
// user's refresh.
void wq_enumerate_invalidate(void);
// Drop every access-layer cache: the saved container scan, the
// in-memory shared scan, the container identifier map and the
// LaunchServices-API labels. Live permission grants are not
// caches and stay.
void wq_access_clear_caches(void);
// NO on iOS 26: there worse_query can't reach System Data, the system groups
// or the App Groups parent folder (only the individual containers).
BOOL wq_system_areas_reachable(void);
// YES on an iOS build where worse_query, the only way WQManager opens other apps'
// data, has been patched away (27.3 beta 2 and later; WQWorseQueryPatchedBuild).
// The scan still runs there; this only explains why it finds nothing.
BOOL wq_worse_query_patched(void);
// The build it judged (kern.osversion), or nil when it could not be read.
NSString *_Nullable wq_os_build(void);
NSArray<NSString *> *_Nullable wq_enumerate(NSString *dir, int64_t maxInode,
                                            WQScanCancellation *_Nullable cancellation,
                                            void (^_Nullable progress)(int64_t done, int64_t total, NSUInteger found));

typedef NS_ENUM(NSInteger, WQMeasureResult) {
    WQMeasureResultMissing,
    WQMeasureResultKnown,
    WQMeasureResultLimited,
    WQMeasureResultCancelled,
    WQMeasureResultBudgetExceeded,
};

typedef struct {
    unsigned long maxEntries;   // 0 = unlimited
    double maxSeconds;          // 0 = unlimited
} WQMeasureBudget;

// Total byte size of regular files below dir. A missing directory is Missing
// (size 0); an unreadable subtree makes the result Limited instead of silently
// undercounting. Grants access when the root cannot be listed.
WQMeasureResult wq_measure_tree(NSString *dir, WQScanCancellation *_Nullable cancellation,
                                unsigned long long *_Nullable bytes);

// Same walk, but stops early when the entry or time budget is exhausted and
// returns WQMeasureResultBudgetExceeded with the partial size in *bytes.
WQMeasureResult wq_measure_tree_budgeted(NSString *dir, WQScanCancellation *_Nullable cancellation,
                                         unsigned long long *_Nullable bytes, WQMeasureBudget budget);

// Keys of the dictionaries wq_measure_children returns.
extern NSString *const WQChildNameKey;       // NSString, the item's own name
extern NSString *const WQChildPathKey;       // NSString, absolute path
extern NSString *const WQChildIsDirectoryKey;// NSNumber (BOOL)
extern NSString *const WQChildBytesKey;      // NSNumber (unsigned long long)
extern NSString *const WQChildLimitedKey;    // NSNumber (BOOL): some part was unreadable

// Sizes the direct children of dir (a file: its own size; a folder: its whole
// subtree), largest first. Symbolic links and special files are skipped.
// Returns nil when dir cannot be listed; *result then says why (Missing,
// Limited, Cancelled). The budget is shared by every child, so a deep first
// child can use it up; *result is BudgetExceeded with the partial list then.
NSArray<NSDictionary<NSString *, id> *> *_Nullable wq_measure_children(
    NSString *dir, WQScanCancellation *_Nullable cancellation,
    WQMeasureBudget budget, WQMeasureResult *_Nullable result);
/// Cached variant used by Space Lens. `cachedFolderSizes` maps absolute folder
/// paths to records containing WQChildBytesKey and WQChildLimitedKey.
/// `measuredFolderSizes` receives the folder totals computed during this walk,
/// including nested folders, so later opens can reuse them without rescanning.
NSArray<NSDictionary<NSString *, id> *> *_Nullable wq_measure_children_cached(
    NSString *dir, WQScanCancellation *_Nullable cancellation, WQMeasureBudget budget,
    NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *_Nullable cachedFolderSizes,
    NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *_Nullable *_Nullable measuredFolderSizes,
    WQMeasureResult *_Nullable result);

// Deletes every item *inside* dir (dir itself stays). No backup — for caches.
// Adds to *freed the allocated bytes (st_blocks based, as the size displays
// count) of the non-directory entries actually removed; directories
// themselves and entries that could not be removed add nothing, so *freed
// is what this call removed, not the tree's logical size. A missing dir
// counts as done; NO if dir cannot
// be read or listed, ancestry contains links (except canonical /var), the target
// changes, or some items could not be removed. Child links are not followed.
BOOL wq_purge_contents(NSString *dir, unsigned long long *freed);
// Same, leaving the named direct children of dir (and everything under
// them) untouched: restoring a quick backup must not delete the current
// Library/Caches that the backup deliberately left out.
BOOL wq_purge_contents_excluding(NSString *dir, NSSet<NSString *> *_Nullable excludedNames,
                                 unsigned long long *freed);
// Cancellable variant for long cache cleans; returns NO when cancelled.
BOOL wq_purge_contents_cancellable(NSString *dir, unsigned long long *freed,
                                   WQScanCancellation *_Nullable cancellation);

// Copies every item inside srcDir into dstDir (replacing same-named items).
// Each child is staged/flushed before installation; old children survive failed
// copies. This is not an all-children transaction: callers still own tree rollback.
// Either side may be another app's container. Returns NO if anything failed.
BOOL wq_copy_contents_paced(NSString *srcDir, NSString *dstDir,
                            void (^ _Nullable consumeEntry)(void),
                            NSString *_Nullable *_Nullable errorText);
// Same, leaving out the children of srcDir named in `excludedNames`
// (for a backup that does not keep Library/Caches, for example).
BOOL wq_copy_contents_paced_excluding(NSString *srcDir, NSString *dstDir,
                                      NSSet<NSString *> *_Nullable excludedNames,
                                      void (^ _Nullable consumeEntry)(void),
                                      NSString *_Nullable *_Nullable errorText);

// Copies one item (file, folder with its contents, or link) from `src` to
// `dst`, replacing what is at `dst`. For a backup that re-reads an entry that
// changed while the whole tree was being copied. `dst` must be in this app's
// own storage; its parent must exist.
BOOL wq_copy_entry(NSString *src, NSString *dst, NSString *_Nullable *_Nullable errorText);

// MCM container identifier (bundle or group id) of a container folder.
NSString *_Nullable wq_container_label(NSString *dir);

// Shared-group containers the container manager will enumerate for this build,
// canonical path -> group id. Read-only, needs no file permission and no
// per-path grant. Returns nil when the private query is unavailable. The
// result is the same cache the label fallback uses, filtered to
// /Shared/AppGroup/, so a container seen through LaunchServices too compares
// equal by path.
NSDictionary<NSString *, NSString *> *_Nullable wq_app_group_container_map(void);

/// Finds the LaunchServices database by scanning the newest volume object ids.
/// Works where the daemon container's Caches folder cannot be listed.
/// *completed is NO when the search timed out or could not start, so a nil
/// result then says nothing about whether the database exists.
NSString *_Nullable wq_locate_ls_store(BOOL *completed);

// Best-effort check through FrontBoardServices. Returns 0 when the private API
// is unavailable, so callers must treat 0 as "unknown", not "not running".
int wq_process_id_for_bundle(NSString *bundleID);

// The same check with "could not tell" kept apart from "not running", for
// callers that must not act on a guess. Unknown when the private API or its
// service is unavailable, or when bundleID is empty.
typedef NS_ENUM(NSInteger, WQAppRunState) {
    WQAppRunStateUnknown = 0,
    WQAppRunStateNotRunning,
    WQAppRunStateRunning,
};
WQAppRunState wq_app_run_state(NSString *bundleID);
// Extra source for wq_container_label, tried after the identifier attribute and
// the container-manager table: path (/private/var/...) -> identifier or nil.
// iOS 26: where a full scan takes far too long, the App Data and Extensions
// lists come from this provider (the LaunchServices database). storeHint is a
// database path the scan found, or nil for the remembered one.
// Full scans (every file id; minutes on a well-used device) only start after
// `confirm` returns YES; it's called on a background thread with what is being
// listed, the number of ids and a rough duration. `progress` reports a running
// full scan and its end (finished = YES). Without these hooks no full scan runs.
void wq_set_full_scan_ui(BOOL (*_Nullable confirm)(NSString *what, int64_t ids, double seconds),
                         void (*_Nullable progress)(int64_t done, int64_t total, BOOL finished));
// Whether the last listing failed because a full scan wasn't confirmed.
BOOL wq_full_scan_was_declined(void);
void wq_set_container_list_provider(NSArray<NSString *> *_Nullable (*_Nullable provider)(NSString *_Nullable storeHint));
void wq_set_container_label_resolver(NSString *_Nullable (*_Nullable resolver)(NSString *path));

// Backups of overwritten or deleted files, mirrored by original path.
NSString *wq_backup_root(void);
// The app backup library (WQMBackupStorage.libraryPath).
NSString *wq_app_backup_root(void);
// YES inside either backup store. Generic create/write/delete/rename must be
// refused there so a backup cannot be recursively backed up or silently
// turned into a different restore source.
BOOL wq_is_backup_storage_path(NSString *path);

NS_ASSUME_NONNULL_END
