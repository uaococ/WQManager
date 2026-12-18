#import <UIKit/UIKit.h>
#import "WQMCleanerStyle.h"

NS_ASSUME_NONNULL_BEGIN

/// One app: tap the row to pick or drop it; the arrow opens its places
/// (缓存 / 临时) to pick them one by one.
typedef NS_ENUM(NSInteger, WQMCleanRowPhase) {
    WQMCleanRowPhaseIdle,
    /// Being cleaned now: a purple outline and a light sweeping across.
    WQMCleanRowPhaseWorking,
    /// Cleaned: a green tick, and "已清理" in place of the size.
    WQMCleanRowPhaseDone,
};

@interface WQMCleanerRowCell : UITableViewCell
@property (nonatomic, copy, nullable) dispatch_block_t changeHandler;
@property (nonatomic, copy, nullable) dispatch_block_t expandHandler;
- (void)configureWithItem:(WQMCleanItem *)item expanded:(BOOL)expanded interactive:(BOOL)interactive;
@property (nonatomic, readonly) WQMCleanCheckState checkState;
- (void)setPhase:(WQMCleanRowPhase)phase animated:(BOOL)animated;
/// The size counts down to what is left once the picked places are gone.
- (void)countSizeDownOver:(NSTimeInterval)duration;
/// The check has just changed: it pops, and the size capsule gives a little.
- (void)playCheckChange;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;
/// Long-press preview clipped to the card on a clear background, so the
/// system does not paint a second, larger card behind it.
- (UITargetedPreview *)targetedCardPreview;
@end

@interface WQMCleanerOptionControl : UIControl
@property (nonatomic, strong) WQMCleanTarget *target;
@property (nonatomic, strong, readonly) WQMCleanCheckView *check;
@end

/// The top of a row: check, icon, name and places, size. One button.
@interface WQMCleanerRowControl : UIControl
@end

@interface WQMCleanerLimitedCell : UITableViewCell
- (void)configureWithItems:(NSArray<WQMCleanItem *> *)items;
@end

NS_ASSUME_NONNULL_END
