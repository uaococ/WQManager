#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Timing of the scans, for measuring where they spend their time (scan
/// optimisation, stage 0). Built into Debug, and into any build made with
/// WQM_PERF=1 in GCC_PREPROCESSOR_DEFINITIONS; in a normal Release build every
/// macro below compiles to nothing, arguments included.
///
/// Each line goes to stderr as "[WQ] perf …" (devicectl --console shows it) and
/// to Documents/perf-latest.log, which the first line of a launch starts afresh.
///
///     WQM_PERF_BEGIN(t);
///     … work …
///     WQM_PERF_END(t, @"apps.scan", @"%lu containers", count);
///
/// Per-item timings are collected under a group and written once, as the
/// total plus the five slowest items:
///
///     WQM_PERF_BEGIN(item);  … one app …
///     WQM_PERF_ITEM(item, @"apps.measure", bundleIdentifier, @"%llu bytes", bytes);
///     WQM_PERF_FLUSH(t, @"apps.measure", @"%lu apps", count);
#if DEBUG || WQM_PERF
#define WQM_PERF_ENABLED 1
#else
#define WQM_PERF_ENABLED 0
#endif

#if WQM_PERF_ENABLED
FOUNDATION_EXPORT uint64_t WQMPerfNow(void);
FOUNDATION_EXPORT void WQMPerfRecord(NSString *name, uint64_t start, NSString *detail);
FOUNDATION_EXPORT void WQMPerfItem(NSString *group, uint64_t start, NSString *item, NSString *detail);
FOUNDATION_EXPORT void WQMPerfFlush(NSString *group, uint64_t start, NSString *detail);
/// One line with no timing, written the same way as the others.
FOUNDATION_EXPORT void WQMPerfNote(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

#define WQM_PERF_BEGIN(var) uint64_t var = WQMPerfNow()
#define WQM_PERF_RESTART(var) (var = WQMPerfNow())
#define WQM_PERF_END(var, name, ...) WQMPerfRecord((name), (var), [NSString stringWithFormat:__VA_ARGS__])
#define WQM_PERF_ITEM(var, group, item, ...) WQMPerfItem((group), (var), (item), [NSString stringWithFormat:__VA_ARGS__])
#define WQM_PERF_FLUSH(var, group, ...) WQMPerfFlush((group), (var), [NSString stringWithFormat:__VA_ARGS__])
#else
#define WQM_PERF_BEGIN(var)
#define WQM_PERF_RESTART(var)
#define WQM_PERF_END(var, name, ...)
#define WQM_PERF_ITEM(var, group, item, ...)
#define WQM_PERF_FLUSH(var, group, ...)
#endif

NS_ASSUME_NONNULL_END
