#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// One backup: when, what and where from, "restore to this point" (straight to the check
/// before restoring), and what else can be done with it, grouped by purpose
/// (mu/WQManager-单个App备份页-demo-v2.html). Replaces the action sheet and the text details.
@interface WQMBackupDetailViewController : UIViewController
/// `versions` are the backups of the same app, newest first (for compare and the "latest"
/// mark); the page reads them again from the store as it loads.
- (instancetype)initWithBackup:(WQMBackupRecord *)backup
                      versions:(NSArray<WQMBackupRecord *> *)versions NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
