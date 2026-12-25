#import "WQMScanConcurrency.h"

NSUInteger WQMScanWidth(void)
{
    NSProcessInfo *process = NSProcessInfo.processInfo;
    if (process.thermalState >= NSProcessInfoThermalStateSerious) return 1;
    if (process.lowPowerModeEnabled) return 2;
    return 4;
}

void WQMRunConcurrently(NSUInteger count, NSUInteger width, qos_class_t qos,
                        BOOL (^shouldStop)(void), void (^work)(NSUInteger index))
{
    if (width <= 1) {
        for (NSUInteger index = 0; index < count; index++) {
            if (shouldStop && shouldStop()) break;
            @autoreleasepool { work(index); }
        }
        return;
    }
    dispatch_semaphore_t slots = dispatch_semaphore_create((long)width);
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(qos, 0);
    for (NSUInteger index = 0; index < count; index++) {
        dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
        if (shouldStop && shouldStop()) { dispatch_semaphore_signal(slots); break; }
        dispatch_group_async(group, queue, ^{
            @autoreleasepool { work(index); }
            dispatch_semaphore_signal(slots);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
}
