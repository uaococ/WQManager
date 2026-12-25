//
//  WQMContainersViewController.h
//  WQManager
//
//  Read-only overview of shared (App Group) and extension containers. Every row
//  states how its owner was established; containers whose owner cannot be read
//  are grouped as unknown instead of being guessed from their name.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMContainersViewController : UITableViewController

- (instancetype)init;

/// Drop the cached container overview (memory snapshot and the
/// containers-overview JSON in Caches), for 清除全部缓存.
+ (void)clearOverviewCache;

- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
