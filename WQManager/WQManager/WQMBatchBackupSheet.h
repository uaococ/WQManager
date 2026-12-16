#import "WQMFlowKit.h"

NS_ASSUME_NONNULL_BEGIN

/// Before a batch backup: which apps, the size, and the start button.
@interface WQMBatchBackupSheet : WQMFlowSheetViewController

- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                        names:(NSArray<NSString *> *)names
                        bytes:(unsigned long long)bytes
                  actionTitle:(NSString *)actionTitle;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// The sheet closes, then this runs.
@property (nonatomic, copy, nullable) void (^startHandler)(void);

@end

NS_ASSUME_NONNULL_END
