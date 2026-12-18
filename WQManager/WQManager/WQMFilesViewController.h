#import <UIKit/UIKit.h>
@class WQMBackupRecord;
NS_ASSUME_NONNULL_BEGIN
@interface WQMFilesViewController : UITableViewController
- (instancetype)initComparingOlder:(WQMBackupRecord *)older newer:(WQMBackupRecord *)newer;
@end
NS_ASSUME_NONNULL_END
