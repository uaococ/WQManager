#import <UIKit/UIKit.h>
@class WQMAppModel;
NS_ASSUME_NONNULL_BEGIN
/// Manual, metadata-only directory snapshots for one app: records relative
/// paths and sizes, compares the newest two, and links into the file browser.
@interface WQMDirectoryChangesViewController : UITableViewController
- (instancetype)initWithApp:(WQMAppModel *)app;
@end
NS_ASSUME_NONNULL_END
