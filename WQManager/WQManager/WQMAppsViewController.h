#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAppsViewController : UITableViewController
- (UIViewController *)restorePreviewForImportedBackup:(WQMBackupRecord *)backup;
/// Leaves the search state (query cleared, card back) when search is active.
/// Returns YES when it did, so a re-tap on the 应用 tab can stop there.
- (BOOL)exitSearchIfActive;
@end

NS_ASSUME_NONNULL_END

