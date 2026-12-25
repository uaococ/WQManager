#import "WQMPerf.h"

#if WQM_PERF_ENABLED

#import <time.h>
#import "WQAccess.h"

uint64_t WQMPerfNow(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static double WQMPerfMilliseconds(uint64_t start)
{
    return (double)(WQMPerfNow() - start) / 1e6;
}

static dispatch_queue_t WQMPerfQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("WQMPerf", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

/// Writes one line to stderr and to Documents/perf-latest.log.
static void WQMPerfWrite(NSString *line)
{
    wq_log(@"perf %@", line);
    NSString *stamped = [NSString stringWithFormat:@"%.3f %@\n", NSDate.date.timeIntervalSince1970, line];
    dispatch_async(WQMPerfQueue(), ^{
        static NSFileHandle *handle;
        if (!handle) {
            // Caches, not Documents: the Files app must not show it.
            NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            NSString *path = [caches stringByAppendingPathComponent:@"perf-latest.log"];
            // A launch starts the file afresh: it holds this run only.
            [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
            handle = [NSFileHandle fileHandleForWritingAtPath:path];
        }
        [handle writeData:[stamped dataUsingEncoding:NSUTF8StringEncoding] error:nil];
    });
}

void WQMPerfNote(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    WQMPerfWrite(line);
}

void WQMPerfRecord(NSString *name, uint64_t start, NSString *detail)
{
    WQMPerfWrite([NSString stringWithFormat:@"%@ %.1f ms %@", name, WQMPerfMilliseconds(start), detail]);
}

/// group → array of @[milliseconds, item, detail]
static NSMutableDictionary<NSString *, NSMutableArray<NSArray *> *> *WQMPerfGroups(void)
{
    static NSMutableDictionary *groups;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ groups = [NSMutableDictionary new]; });
    return groups;
}

void WQMPerfItem(NSString *group, uint64_t start, NSString *item, NSString *detail)
{
    NSArray *entry = @[@(WQMPerfMilliseconds(start)), item ?: @"?", detail];
    NSMutableDictionary *groups = WQMPerfGroups();
    @synchronized (groups) {
        NSMutableArray *items = groups[group];
        if (!items) groups[group] = items = [NSMutableArray new];
        [items addObject:entry];
    }
}

void WQMPerfFlush(NSString *group, uint64_t start, NSString *detail)
{
    NSMutableDictionary *groups = WQMPerfGroups();
    NSArray<NSArray *> *items;
    @synchronized (groups) {
        items = [groups[group] copy] ?: @[];
        [groups removeObjectForKey:group];
    }
    double sum = 0;
    for (NSArray *entry in items) sum += [entry[0] doubleValue];
    NSArray<NSArray *> *slowest = [items sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@ %.1f ms %@ · %lu items, %.1f ms summed",
                             group, WQMPerfMilliseconds(start), detail, (unsigned long)items.count, sum];
    for (NSUInteger index = 0; index < MIN(5, slowest.count); index++) {
        NSArray *entry = slowest[index];
        [line appendFormat:@"\n    #%lu %.1f ms %@ %@", (unsigned long)index + 1,
                           [entry[0] doubleValue], entry[1], entry[2]];
    }
    WQMPerfWrite(line);
}

#endif
