#import <Foundation/Foundation.h>
#include <sys/mount.h>

NS_ASSUME_NONNULL_BEGIN

/// How the device volume splits for the Apps screen: the measured app data,
/// everything else that is in use, and what is free. Header-only so the unit
/// tests can build it without the app.
typedef struct {
    BOOL valid;
    unsigned long long total;
    unsigned long long used;
    /// Measured app data, never more than `used`.
    unsigned long long apps;
    /// System, app bundles and anything not measured: `used - apps`.
    unsigned long long other;
    /// 0–100, rounded.
    NSInteger percentUsed;
} WQMStorageSplit;

/// Splits the volume. `available` larger than `total` is treated as an empty
/// disk, and measured app data larger than what is used (APFS clones and
/// sparse files make that possible) is capped at what is used.
static inline WQMStorageSplit WQMStorageSplitMake(unsigned long long total,
                                                  unsigned long long available,
                                                  unsigned long long apps)
{
    WQMStorageSplit split = {0};
    if (total == 0) return split;
    split.valid = YES;
    split.total = total;
    split.used = available >= total ? 0 : total - available;
    split.apps = MIN(apps, split.used);
    split.other = split.used - split.apps;
    split.percentUsed = (NSInteger)llround((double)split.used * 100.0 / (double)total);
    return split;
}

/// Total and available bytes of the volume holding `path`. Available is the
/// space the system will free up for an important task, as Settings counts
/// it. Blocks on the file system: call it off the main thread.
static inline BOOL WQMDeviceStorageRead(NSString *path,
                                        unsigned long long *total,
                                        unsigned long long *available)
{
    if (!path.length) return NO;
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    NSDictionary<NSURLResourceKey, id> *values =
        [url resourceValuesForKeys:@[NSURLVolumeTotalCapacityKey,
                                     NSURLVolumeAvailableCapacityForImportantUsageKey]
                             error:nil];
    NSNumber *capacity = values[NSURLVolumeTotalCapacityKey];
    NSNumber *free = values[NSURLVolumeAvailableCapacityForImportantUsageKey];
    struct statfs info = {0};
    BOOL haveStat = statfs(path.fileSystemRepresentation, &info) == 0;
    unsigned long long totalBytes = [capacity isKindOfClass:NSNumber.class]
        ? capacity.unsignedLongLongValue
        : haveStat ? (unsigned long long)info.f_blocks * (unsigned long long)info.f_bsize : 0;
    unsigned long long freeBytes = [free isKindOfClass:NSNumber.class] && free.unsignedLongLongValue > 0
        ? free.unsignedLongLongValue
        : haveStat ? (unsigned long long)info.f_bavail * (unsigned long long)info.f_bsize : 0;
    if (totalBytes == 0) return NO;
    if (total) *total = totalBytes;
    if (available) *available = MIN(freeBytes, totalBytes);
    return YES;
}

NS_ASSUME_NONNULL_END
