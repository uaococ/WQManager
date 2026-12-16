#import "WQMFlowKit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Importing a .wqbackup package: its content is checked before it is kept in
/// the backup list.
@interface WQMImportSheet : WQMFlowSheetViewController

/// `completion` after the sheet closed: the imported backup, or nil (cancelled or failed; a
/// failure was shown).
+ (void)importPackageAtURL:(NSURL *)url from:(UIViewController *)host
                completion:(void (^)(WQMBackupRecord *_Nullable backup))completion;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "running".
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
