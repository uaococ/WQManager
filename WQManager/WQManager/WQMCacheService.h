#import <Foundation/Foundation.h>

@class WQScanCancellation;
@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMCleanTarget : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic) BOOL existed;
@property (nonatomic) BOOL identityKnown;
@property (nonatomic) dev_t device;
@property (nonatomic) ino_t inode;
@property (nonatomic) mode_t mode;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic) BOOL bytesKnown;
@property (nonatomic) BOOL limited;
@property (nonatomic) BOOL selected;
@end

@interface WQMCleanItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *containerPath;
@property (nonatomic) dev_t containerDevice;
@property (nonatomic) ino_t containerInode;
@property (nonatomic, copy) NSArray<WQMCleanTarget *> *targets;
@property (nonatomic) BOOL selected;
@property (nonatomic) BOOL eligible;
@property (nonatomic, copy) NSString *limitedReason;
@property (nonatomic, readonly) unsigned long long bytes;
@property (nonatomic, readonly) unsigned long long selectedBytes;
@end

@interface WQMCacheService : NSObject

/// Scan one app's Library/Caches + tmp; nil item with a reason when it cannot be cleaned.
- (void)scanApp:(WQMAppModel *)app
   cancellation:(WQScanCancellation *)cancellation
     completion:(void (^)(WQMCleanItem *_Nullable item, NSString *_Nullable reason))completion;

- (void)scanWithCancellation:(WQScanCancellation *)cancellation
                    progress:(nullable void (^)(NSString *status))progress
                  completion:(void (^)(NSArray<WQMCleanItem *> *items,
                                       NSString *status))completion;

/// `step` runs on the main queue twice for each app, in order: as its clean
/// begins (finished NO), and as it ends (finished YES) with what it freed and
/// whether every picked place was cleared.
- (void)cleanItems:(NSArray<WQMCleanItem *> *)items
        cancellation:(WQScanCancellation *)cancellation
            progress:(nullable void (^)(NSString *status))progress
                step:(nullable void (^)(NSUInteger index, WQMCleanItem *item, BOOL finished,
                                        BOOL succeeded, unsigned long long freed))step
          completion:(void (^)(unsigned long long freed,
                               NSUInteger cleanedCount,
                               NSUInteger failedCount,
                               BOOL cancelled))completion;

@end

NS_ASSUME_NONNULL_END

