#import <UIKit/UIKit.h>

@class WQMCleanItem;

NS_ASSUME_NONNULL_BEGIN

/// The one confirmation before a clean: the apps, the amount, what is lost,
/// and a button to tap. No second confirmation (ucoooa 2026-12-15).
@interface WQMCleanConfirmViewController : UIViewController
- (instancetype)initWithItems:(NSArray<WQMCleanItem *> *)items NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// Called once confirmed; the sheet is already dismissing.
@property (nonatomic, copy, nullable) void (^confirmHandler)(void);
/// Called when the sheet goes away without confirming.
@property (nonatomic, copy, nullable) dispatch_block_t cancelHandler;
@end

NS_ASSUME_NONNULL_END
