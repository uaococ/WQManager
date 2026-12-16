#import "WQMFlowKit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Exporting a backup: it is checked, copied out as a .wqbackup package, and
/// handed to the system share sheet; the temporary package goes when sharing
/// ends.
@interface WQMExportSheet : WQMFlowSheetViewController

+ (void)exportBackup:(WQMBackupRecord *)backup from:(UIViewController *)host sourceView:(nullable UIView *)sourceView;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "running", for a made-up backup.
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
