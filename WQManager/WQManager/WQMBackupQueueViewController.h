#import <UIKit/UIKit.h>
@class WQMAppModel;
NS_ASSUME_NONNULL_BEGIN
@interface WQMBackupQueueViewController : UITableViewController
- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps;
- (void)updateApps:(NSArray<WQMAppModel *> *)apps;
#if DEBUG
/// UI checks of the run page: "run" | "done" | "fail" | "pause", with "-16" for sixteen apps.
- (void)showRunForUIChecks:(NSString *)page;
#endif
@end
NS_ASSUME_NONNULL_END
