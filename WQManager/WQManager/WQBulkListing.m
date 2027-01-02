#import "WQBulkListing.h"
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <stdlib.h>
#import <string.h>
#import <sys/attr.h>
#import <time.h>
#import <unistd.h>

/// Reads one record of a getattrlistbulk buffer. Only the attributes the file
/// system reports as returned are packed, in attribute-bit order (ATTR_CMN_ERROR
/// right after the returned-attributes set), each on a 4-byte boundary, so they
/// are read in turn with memcpy.
static BOOL WQBulkReadRecord(const char *record, WQBulkEntry *entry)
{
    memset(entry, 0, sizeof(*entry));
    const char *cursor = record + sizeof(uint32_t);
    attribute_set_t returned;
    memcpy(&returned, cursor, sizeof(returned));
    cursor += sizeof(returned);
    if (returned.commonattr & ATTR_CMN_ERROR) {
        memcpy(&entry->error, cursor, sizeof(uint32_t));
        cursor += sizeof(uint32_t);
    }
    if (!(returned.commonattr & ATTR_CMN_NAME)) return NO;
    attrreference_t reference;
    memcpy(&reference, cursor, sizeof(reference));
    entry->name = cursor + reference.attr_dataoffset;
    entry->nameLength = reference.attr_length ? strnlen(entry->name, reference.attr_length) : 0;
    cursor += sizeof(reference);
    if (entry->error) return YES;
    if (!(returned.commonattr & ATTR_CMN_DEVID) || !(returned.commonattr & ATTR_CMN_OBJTYPE) ||
        !(returned.commonattr & ATTR_CMN_MODTIME) || !(returned.commonattr & ATTR_CMN_CHGTIME) ||
        !(returned.commonattr & ATTR_CMN_FILEID)) {
        entry->error = EINVAL;
        return YES;
    }
    memcpy(&entry->device, cursor, sizeof(dev_t));
    cursor += sizeof(dev_t);
    fsobj_type_t type;
    memcpy(&type, cursor, sizeof(type));
    entry->type = type;
    cursor += sizeof(fsobj_type_t);
    memcpy(&entry->modified, cursor, sizeof(struct timespec));
    cursor += sizeof(struct timespec);
    memcpy(&entry->changed, cursor, sizeof(struct timespec));
    cursor += sizeof(struct timespec);
    memcpy(&entry->inode, cursor, sizeof(uint64_t));
    cursor += sizeof(uint64_t);
    if (entry->type == WQBulkTypeRegular) {
        if (!(returned.fileattr & ATTR_FILE_DATALENGTH)) { entry->error = EINVAL; return YES; }
        memcpy(&entry->size, cursor, sizeof(off_t));
        cursor += sizeof(off_t);
        // ATTR_FILE_ALLOCSIZE packs after ATTR_FILE_DATALENGTH (bit order).
        if (returned.fileattr & ATTR_FILE_ALLOCSIZE) {
            off_t allocated = 0;
            memcpy(&allocated, cursor, sizeof(off_t));
            entry->allocatedSize = allocated > 0 ? (unsigned long long)allocated : 0;
            entry->allocatedSizeKnown = allocated >= 0;
        }
    }
    return YES;
}

static _Atomic unsigned long gFallbackUsed, gFallbackSucceeded;

WQBulkFallbackCounts WQBulkListFallbackCounts(void)
{
    return (WQBulkFallbackCounts){ gFallbackUsed, gFallbackSucceeded };
}

/// readdir with one fstatat per entry, giving the same entries as the bulk call.
static int WQBulkListOneByOne(int fd, BOOL (^visit)(const WQBulkEntry *entry))
{
    int listing = dup(fd);
    if (listing < 0) return -1;
    DIR *directory = fdopendir(listing);
    if (!directory) { int saved = errno; close(listing); errno = saved; return -1; }
    // fdopendir reads from the descriptor's offset; a failed bulk call may have moved it.
    rewinddir(directory);
    int status = 0;
    for (;;) {
        errno = 0;
        struct dirent *item = readdir(directory);
        if (!item) { if (errno) status = -1; break; }
        if (!strcmp(item->d_name, ".") || !strcmp(item->d_name, "..")) continue;
        WQBulkEntry entry;
        memset(&entry, 0, sizeof(entry));
        entry.name = item->d_name;
        entry.nameLength = strlen(item->d_name);
        struct stat st;
        if (fstatat(fd, item->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            entry.error = (uint32_t)errno;
        } else {
            entry.type = S_ISREG(st.st_mode) ? WQBulkTypeRegular : S_ISDIR(st.st_mode) ? WQBulkTypeDirectory : 0;
            entry.device = st.st_dev;
            entry.inode = st.st_ino;
            entry.size = S_ISREG(st.st_mode) ? st.st_size : 0;
            entry.allocatedSize = S_ISREG(st.st_mode) ? WQMAllocatedBytesForStat(&st) : 0;
            entry.allocatedSizeKnown = S_ISREG(st.st_mode) && st.st_blocks >= 0;
            entry.modified = st.st_mtimespec;
            entry.changed = st.st_ctimespec;
        }
        if (!visit(&entry)) break;
    }
    int saved = errno;
    closedir(directory);
    errno = saved;
    return status;
}

static void WQBulkReadAllocatedSizeFromStat(int fd, WQBulkEntry *entry)
{
    if (entry->type != WQBulkTypeRegular || entry->allocatedSizeKnown) return;
    char *name = strndup(entry->name, entry->nameLength);
    if (!name) return;
    struct stat st = {0};
    BOOL matches = fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(st.st_mode) && st.st_dev == entry->device &&
        (uint64_t)st.st_ino == entry->inode && st.st_size == entry->size &&
        st.st_mtimespec.tv_sec == entry->modified.tv_sec &&
        st.st_mtimespec.tv_nsec == entry->modified.tv_nsec &&
        st.st_ctimespec.tv_sec == entry->changed.tv_sec &&
        st.st_ctimespec.tv_nsec == entry->changed.tv_nsec && st.st_blocks >= 0;
    free(name);
    if (!matches) return;
    entry->allocatedSize = WQMAllocatedBytesForStat(&st);
    entry->allocatedSizeKnown = YES;
}
int WQBulkList(int fd, BOOL (^visit)(const WQBulkEntry *entry))
{
    struct attrlist request = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_DEVID |
                      ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_FILEID,
        .fileattr = ATTR_FILE_DATALENGTH | ATTR_FILE_ALLOCSIZE,
    };
    // 64 KB: 256 KB measured no faster on a device (docs/SCAN_INDEX_PLAN.md §9.1).
    static const size_t kBufferSize = 64 * 1024;
    char *buffer = malloc(kBufferSize);
    if (!buffer) { errno = ENOMEM; return -1; }
    int status = 0;
    BOOL delivered = NO;
    for (;;) {
        int count = getattrlistbulk(fd, &request, buffer, kBufferSize, 0);
        if (count < 0) {
            if (errno == EINTR) continue;
            if (!delivered && (errno == EACCES || errno == EPERM || errno == ENOTSUP)) {
                free(buffer);
                gFallbackUsed++;
                int result = WQBulkListOneByOne(fd, visit);
                if (result == 0) gFallbackSucceeded++;
                return result;
            }
            status = -1;
            break;
        }
        if (count == 0) break;
        const char *record = buffer;
        BOOL stop = NO;
        for (int index = 0; index < count && !stop; index++) {
            uint32_t length = 0;
            memcpy(&length, record, sizeof(length));
            WQBulkEntry entry;
            if (!length || !WQBulkReadRecord(record, &entry)) {
                // A record we cannot read leaves the rest of the buffer unreadable.
                errno = EIO;
                status = -1;
                stop = YES;
                break;
            }
            record += length;
            if (!entry.nameLength || (entry.nameLength == 1 && entry.name[0] == '.') ||
                (entry.nameLength == 2 && entry.name[0] == '.' && entry.name[1] == '.')) continue;
            WQBulkReadAllocatedSizeFromStat(fd, &entry);
            delivered = YES;
            if (!visit(&entry)) stop = YES;
        }
        if (stop) break;
    }
    int saved = errno;
    free(buffer);
    errno = saved;
    return status;
}

typedef struct {
    unsigned long maxEntries;
    double maxSeconds;
    uint64_t started;
    unsigned long entries;
    WQBulkMeasureOutcome stop;   ///< Complete means "keep going"
} WQBulkMeasureState;
typedef struct {
    unsigned long long bytes;
    BOOL complete;
} WQBulkDirectorySummary;
static uint64_t WQBulkNow(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static WQBulkDirectorySummary WQBulkMeasureWalk(
    int fd, WQBulkMeasureState *state, BOOL (^shouldStop)(void), unsigned depth,
    NSString *relativePath, WQBulkDirectoryMeasureHandler directoryResult)
{
    __block WQBulkDirectorySummary summary = { .complete = YES };
    if (depth > 256) {
        summary.complete = NO;
        if (directoryResult && relativePath) directoryResult(relativePath, 0, NO);
        return summary;
    }
    NSMutableArray<NSArray *> *directories = [NSMutableArray new];
    int status = WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
        if (shouldStop && shouldStop()) { state->stop = WQBulkMeasureStopped; return NO; }
        state->entries++;
        if (state->maxEntries && state->entries >= state->maxEntries) {
            state->stop = WQBulkMeasureOverBudget;
            return NO;
        }
        if (state->maxSeconds > 0 && (state->entries & 0x3F) == 0 &&
            (double)(WQBulkNow() - state->started) / 1e9 >= state->maxSeconds) {
            state->stop = WQBulkMeasureOverBudget;
            return NO;
        }
        if (entry->error) { summary.complete = NO; return YES; }
        if (entry->type == WQBulkTypeRegular) {
            summary.bytes += entry->allocatedSize;
            if (!entry->allocatedSizeKnown) summary.complete = NO;
        } else if (entry->type == WQBulkTypeDirectory) {
            NSMutableData *nameData = [NSMutableData dataWithBytes:entry->name length:entry->nameLength];
            [nameData appendBytes:"" length:1];
            if (directoryResult) {
                NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->name
                                                                                           length:entry->nameLength];
                NSString *childPath = name
                    ? (relativePath.length ? [relativePath stringByAppendingPathComponent:name] : name)
                    : nil;
                [directories addObject:@[nameData, childPath ?: [NSNull null]]];
            } else {
                [directories addObject:@[nameData]];
            }
        }
        return YES;
    });
    if (status != 0) summary.complete = NO;
    for (NSArray *directory in directories) {
        if (state->stop != WQBulkMeasureComplete) { summary.complete = NO; break; }
        NSData *name = directory[0];
        int child = openat(fd, name.bytes, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) { summary.complete = NO; continue; }
        NSString *childPath = directoryResult
            ? (directory[1] == [NSNull null] ? nil : directory[1]) : nil;
        WQBulkDirectorySummary nested;
        @autoreleasepool {
            nested = WQBulkMeasureWalk(child, state, shouldStop, depth + 1,
                                       childPath, directoryResult);
        }
        close(child);
        summary.bytes += nested.bytes;
        if (!nested.complete) summary.complete = NO;
    }
    if (directoryResult && relativePath) directoryResult(relativePath, summary.bytes, summary.complete);
    return summary;
}
WQBulkMeasureOutcome WQBulkMeasureWithDirectoryResults(
    int fd, unsigned long maxEntries, double maxSeconds, BOOL (^shouldStop)(void),
    WQBulkDirectoryMeasureHandler directoryResult, unsigned long long *bytes,
    unsigned long *entries)
{
    WQBulkMeasureState state = { .maxEntries = maxEntries, .maxSeconds = maxSeconds,
                                 .started = WQBulkNow(), .stop = WQBulkMeasureComplete };
    int listing = dup(fd);
    if (listing < 0) { if (bytes) *bytes = 0; return WQBulkMeasureLimited; }
    // The listing reads from the descriptor's offset: walk a duplicate opened at
    // the start, so the caller's descriptor is left as it was.
    int fresh = openat(listing, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    close(listing);
    if (fresh < 0) { if (bytes) *bytes = 0; return WQBulkMeasureLimited; }
    WQBulkDirectorySummary summary;
    @autoreleasepool {
        summary = WQBulkMeasureWalk(fresh, &state, shouldStop, 0, @"", directoryResult);
    }
    close(fresh);
    if (bytes) *bytes = summary.bytes;
    if (entries) *entries = state.entries;
    if (state.stop != WQBulkMeasureComplete) return state.stop;
    return summary.complete ? WQBulkMeasureComplete : WQBulkMeasureLimited;
}
WQBulkMeasureOutcome WQBulkMeasure(int fd, unsigned long maxEntries, double maxSeconds,
                                   BOOL (^shouldStop)(void), unsigned long long *bytes,
                                   unsigned long *entries)
{
    return WQBulkMeasureWithDirectoryResults(fd, maxEntries, maxSeconds, shouldStop, nil,
                                             bytes, entries);
}
