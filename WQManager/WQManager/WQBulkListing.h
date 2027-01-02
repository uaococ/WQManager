#import <Foundation/Foundation.h>
#import <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

/// One entry of a directory listed with getattrlistbulk. `name` points into
/// the listing buffer and is valid only during the visit; it is not
/// NUL-terminated within `nameLength`.
typedef struct {
    uint32_t error;              ///< nonzero: the entry could not be described
    uint32_t type;               ///< WQBulkTypeRegular, WQBulkTypeDirectory or another object type
    dev_t device;
    uint64_t inode;
    off_t size;                  ///< logical size, regular files only
    unsigned long long allocatedSize; ///< space on disk, regular files only
    BOOL allocatedSizeKnown;     ///< NO when neither getattrlistbulk nor stat reported blocks
    struct timespec modified;
    struct timespec changed;
    const char *name;
    size_t nameLength;
} WQBulkEntry;

/// Object types of ATTR_CMN_OBJTYPE (enum vtype in <sys/vnode.h>, which the
/// iOS SDK does not ship). The values are part of the getattrlist ABI.
enum { WQBulkTypeRegular = 1, WQBulkTypeDirectory = 2 };

/// Space a file actually occupies on disk (st_blocks is in 512-byte units),
/// so a sparse file counts what it uses, not its logical length. A file
/// with no blocks allocated really uses none.
static inline unsigned long long WQMAllocatedBytesForStat(const struct stat *st)
{
    return st->st_blocks > 0 ? (unsigned long long)st->st_blocks * 512ULL : 0;
}

/// Lists the directory open at `fd` with getattrlistbulk: the metadata of many
/// entries per system call instead of one stat per entry. On a device, where
/// every call into another app's container is checked by the sandbox, this is
/// what makes a walk fast (docs/SCAN_INDEX_PLAN.md §9.1).
///
/// `visit` returns NO to stop. Returns 0 when the whole directory was listed or
/// `visit` stopped it, -1 when listing failed (errno set). Reads from the
/// current offset of `fd`, so pass a freshly opened descriptor.
int WQBulkList(int fd, BOOL (^visit)(const WQBulkEntry *entry));

/// A directory that refuses getattrlistbulk before giving any entry (EACCES,
/// EPERM, ENOTSUP) is listed again with readdir and one fstatat per entry, as
/// before 0.7.1: on a device one app had a folder that readdir could read and
/// the bulk call could not (docs/SCAN_INDEX_PLAN.md §9.8). These count how
/// often that happened in this process and how often the fallback listed it.
typedef struct { unsigned long used, succeeded; } WQBulkFallbackCounts;
WQBulkFallbackCounts WQBulkListFallbackCounts(void);

/// Tests only: list every directory the fallback way.

typedef NS_ENUM(NSInteger, WQBulkMeasureOutcome) {
    WQBulkMeasureComplete,     ///< every entry was read
    WQBulkMeasureLimited,      ///< some entry or subtree could not be read; the total is a lower bound
    WQBulkMeasureStopped,      ///< `shouldStop` answered YES
    WQBulkMeasureOverBudget,   ///< the entry or time budget ran out; the total is partial
};

/// Total space on disk of the regular files below the directory open at `fd`.
/// Links are neither followed nor counted; subdirectories are opened with
/// O_NOFOLLOW. `maxEntries` and `maxSeconds` of 0 mean unlimited; every listed
/// entry, directories included, counts towards `maxEntries`. `entries`, when
/// given, receives the number of entries visited.
typedef void (^WQBulkDirectoryMeasureHandler)(NSString *relativePath,
                                               unsigned long long bytes,
                                               BOOL complete);
/// Same bounded walk, reporting each directory's own subtree total when that
/// subtree finishes. The root passed as `fd` is reported with an empty path.
WQBulkMeasureOutcome WQBulkMeasureWithDirectoryResults(
    int fd, unsigned long maxEntries, double maxSeconds,
    BOOL (^_Nullable shouldStop)(void), WQBulkDirectoryMeasureHandler _Nullable directoryResult,
    unsigned long long *bytes, unsigned long *_Nullable entries);
WQBulkMeasureOutcome WQBulkMeasure(int fd, unsigned long maxEntries, double maxSeconds,
                                   BOOL (^_Nullable shouldStop)(void),
                                   unsigned long long *bytes, unsigned long *_Nullable entries);

NS_ASSUME_NONNULL_END
