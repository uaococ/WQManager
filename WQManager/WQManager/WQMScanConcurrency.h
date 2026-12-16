#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How many apps a scan works on at once: 4 normally, 2 in Low Power Mode, 1
/// when the device is hot (thermal state serious or worse). On a device four
/// at a time took about half as long as one at a time, with no grant failures
/// (docs/SCAN_INDEX_PLAN.md §9.2).
FOUNDATION_EXPORT NSUInteger WQMScanWidth(void);

/// Runs `work` for every index in [0, count), at most `width` at a time, and
/// returns when all that started have finished. Indices start in order;
/// `shouldStop`, asked before each one starts, stops the rest. A width of 1
/// runs them one after another on the calling thread, exactly as a loop would.
FOUNDATION_EXPORT void WQMRunConcurrently(NSUInteger count, NSUInteger width, qos_class_t qos,
                                          BOOL (^_Nullable shouldStop)(void),
                                          void (^work)(NSUInteger index));

NS_ASSUME_NONNULL_END
