#import <UIKit/UIKit.h>
#import "WQMFlowKit.h"

@class WQMAppModel, WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// The restore sheet (mu/WQManager-恢复流程-demo.html): what will change and "hold to
/// start", the steps while it runs, and how it ended. In repair mode: what an interrupted
/// restore left, and putting the app back as it was before.
@interface WQMRestoreFlowViewController : WQMFlowSheetViewController

- (instancetype)initWithBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app;
/// `details` as +[WQMRestoreService activeRecoveryDetails] gives them.
- (instancetype)initForRepairWithDetails:(NSDictionary<NSString *, id> *)details;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// After the sheet is gone, only when a restore (or repair) ran: whether the app now holds
/// the backup (or, repairing, is back). Closing before starting calls nothing.
@property (nonatomic, copy, nullable) void (^finishHandler)(BOOL success);

#if DEBUG
/// UI checks without touching any app: "confirm", "running", "unknown", "progress",
/// "ok", "back", "no", "repair".
@property (nonatomic, copy, nullable) NSString *debugStartPage;
/// A sheet with made-up data for those checks.
- (instancetype)initForDebugWithAppName:(NSString *)name;
#endif

@end

NS_ASSUME_NONNULL_END
