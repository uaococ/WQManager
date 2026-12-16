#import <Foundation/Foundation.h>
@class WQMAppModel;
NS_ASSUME_NONNULL_BEGIN
@interface WQMScanHistory : NSObject
+ (void)recordApps:(NSArray<WQMAppModel *> *)apps atDate:(NSDate *)date;
+ (NSArray<NSDictionary *> *)samplesForApp:(WQMAppModel *)app;
/// Sum of measured app sizes per snapshot. ComparableToPrevious is true only
/// for consecutive scans with the same measured app IDs and container identities.
/// Empty scans are omitted from the results but still break continuity.
+ (NSArray<NSDictionary *> *)totalSamples;
/// nil means fewer than two comparable scans, unknown size, or a new container.
+ (nullable NSNumber *)changeForApp:(WQMAppModel *)app;
/// Change between the newest sample and the first sample at or after the
/// window start. nil when the series has only one sample inside the window.
+ (nullable NSNumber *)changeForApp:(WQMAppModel *)app overDays:(NSInteger)days;
+ (void)setStoragePathForTesting:(nullable NSString *)path;
/// Drops every recorded snapshot. UI fixtures call this so a run starts from a
/// known history instead of whatever an earlier run left in the container.
+ (void)resetHistory;
@end
NS_ASSUME_NONNULL_END
