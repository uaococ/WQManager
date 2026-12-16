#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The on-device experiments of docs/SCAN_INDEX_PLAN.md §8. They run once,
/// in the background, 10 seconds after launch, when Documents/run-probe exists
/// (put it there with devicectl), and delete that file first so they never run
/// twice. Results go to Documents/perf-latest.log as "probe.…" lines.
/// Only in builds with WQMPerf (Debug or WQM_PERF=1); elsewhere this does nothing.
FOUNDATION_EXPORT void WQMPerfProbeRunIfRequested(void);

NS_ASSUME_NONNULL_END
