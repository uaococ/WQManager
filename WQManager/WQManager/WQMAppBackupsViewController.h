#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Every backup of one app on a timeline, with "back up the current data" and file
/// recovery (mu/WQManager-单个App备份页-demo-v2.html). A backup opens its detail page.
@interface WQMAppBackupsViewController : UIViewController
- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier
                             displayName:(nullable NSString *)displayName NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
