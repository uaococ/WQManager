//
//  WQMContainerOverviewService.h
//  WQManager
//
//  Gathers the read-only facts the shared-container overview needs: which app
//  and extension containers exist (LaunchServices database), which shared group
//  containers the container manager will enumerate, this build's own group, and
//  a budgeted size for each shared container. It never writes to a container and
//  never claims an app -> group membership it cannot read.
//

#import <Foundation/Foundation.h>
#import "WQMContainerOverview.h"
#import "WQAccess.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(NSUInteger, WQMContainerSource) {
    WQMContainerSourceNone = 0,
    /// This build's own signed entitlement (the only verified app->group edge).
    WQMContainerSourceOwnEntitlement = 1 << 0,
    /// container_query, class 7: group containers, no file permission needed.
    WQMContainerSourceContainerQuery = 1 << 1,
    /// The lsd database: app and extension containers and their bundle ids.
    WQMContainerSourceLaunchServices = 1 << 2,
};

@interface WQMContainerOverviewResult : NSObject

@property (nonatomic, strong, readonly) WQMContainerOverview *overview;
@property (nonatomic, readonly) WQMContainerSource sources;
@property (nonatomic, readonly) BOOL cancelled;
/// NO when this build carries no App Group entitlement. Shared group containers
/// then cannot be listed at all (container_query class 7 returns nothing), which
/// is a signing fact, not an empty device: the UI has to say so.
@property (nonatomic, readonly) BOOL appGroupEntitled;
/// The App Group identifiers this build actually signed with, as iOS reports
/// them. Empty means iOS dropped the key (the profile did not carry it), which
/// looks like an empty device but is a signing fact the UI has to name.
@property (nonatomic, copy, readonly) NSArray<NSString *> *entitlementGroups;
/// Containers whose size walk hit its budget; their bytes are a lower bound.
@property (nonatomic, readonly) NSUInteger limitedSizeCount;
/// YES when the device has more App Group containers than the overview lists in
/// one pass. The list stays honest about being a capped inventory.
@property (nonatomic, readonly) BOOL truncatedGroups;
/// Set when nothing could be read at all (no database, no query).
@property (nonatomic, copy, readonly, nullable) NSString *failureText;

@end

@interface WQMContainerOverviewService : NSObject

/// Builds the overview on a background queue. `progress` receives short stage
/// descriptions on that queue. Completion also runs off the main queue.
- (void)buildWithCancellation:(nullable WQScanCancellation *)cancellation
                     progress:(nullable void (^)(NSString *stage))progress
                   completion:(void (^)(WQMContainerOverviewResult *result))completion;

@end

NS_ASSUME_NONNULL_END
