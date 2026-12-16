#import <UIKit/UIKit.h>
#import "WQMFlowKit.h"

@class WQMAppModel;
@class WQMBackupRecord;
@class WQMBackupScopeDescriptor;

NS_ASSUME_NONNULL_BEGIN

/// The backup of one app as a sheet: closing the app when needed, a start page,
/// progress by phase, and the result.
///
/// The close-the-app guide shows the first time a backup is made and whenever the app
/// is seen running; a running app cannot be backed up.
@interface WQMBackupFlowViewController : WQMFlowSheetViewController

- (instancetype)initWithApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// After the sheet is gone: the new backup, nil when none was made (cancelled or failed).
@property (nonatomic, copy, nullable) void (^finishHandler)(WQMBackupRecord *_Nullable backup);
/// "View backup" on the result page; called after the sheet is gone.
@property (nonatomic, copy, nullable) void (^viewBackupHandler)(WQMBackupRecord *backup);

#if DEBUG
/// UI checks: start on one page ("first", "running", "choice", "progress", "done")
/// without touching any app; progress and done are simulated.
@property (nonatomic, copy, nullable) NSString *debugStartPage;
#endif

@end

NS_ASSUME_NONNULL_END
