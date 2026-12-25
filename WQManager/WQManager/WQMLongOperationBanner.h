#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A small capsule above the tab bar that reports a long-running operation
/// (backup, restore, import, export, recovery, delete, clean). The overlay
/// window only receives touches on the capsule; everything else goes to the app.
@interface WQMLongOperationBanner : NSObject

+ (instancetype)shared;

/// Shows the banner unless another operation is already running. In that case
/// it presents a short alert and returns NO.
+ (BOOL)startOperationWithTitle:(NSString *)title
                         status:(nullable NSString *)status
                  cancelHandler:(nullable void (^)(void))cancelHandler;

/// Same as -startOperationWithTitle:status:cancelHandler:, but reports failure
/// silently instead of presenting the busy alert. Use it to restore a banner the
/// user already knows about (a scan that kept running while another tab was
/// visible); the caller keeps working without a banner when another operation
/// owns it.
+ (BOOL)tryStartOperationWithTitle:(NSString *)title
                            status:(nullable NSString *)status
                     cancelHandler:(nullable void (^)(void))cancelHandler;

@property (nonatomic, readonly, getter=isBusy) BOOL busy;

/// Marks an operation as running without showing the capsule, for a screen that shows
/// its own progress (the backup sheet). NO when another operation runs. Release with
/// -releaseQuietOperation.
+ (BOOL)tryClaimQuietOperation;
- (void)releaseQuietOperation;

- (void)showWithTitle:(NSString *)title status:(nullable NSString *)status;
- (void)showWithTitle:(NSString *)title
               status:(nullable NSString *)status
        cancelHandler:(nullable void (^)(void))cancelHandler;
- (void)updateStatus:(nullable NSString *)status;
- (void)hide;
- (void)hideWithCompletion:(nullable void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
