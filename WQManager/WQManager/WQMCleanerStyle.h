#import <UIKit/UIKit.h>
#import "WQMCacheService.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMCleanCheckState) {
    WQMCleanCheckOff,
    WQMCleanCheckOn,
    WQMCleanCheckPartial,
};

/// Apps at or above this size are picked by "50 MB 以上".
FOUNDATION_EXPORT const unsigned long long kWQMCleanLargeBytes;
/// The green of selection: the tab bar's selected colour.
FOUNDATION_EXPORT UIColor *WQMCleanAccentColor(void);
/// The purple of the clean button: it also marks a clean in progress.
FOUNDATION_EXPORT UIColor *WQMCleanSweepColor(void);
/// Colours of the ring: the three apps with the most to clean, then the rest.
FOUNDATION_EXPORT NSArray<UIColor *> *WQMCleanSegmentColors(void);
FOUNDATION_EXPORT BOOL WQMCleanLargeText(UITraitCollection *traits);
FOUNDATION_EXPORT NSString *WQMCleanTargetName(WQMCleanTarget *target);
/// The places of an item worth showing: those that exist or hold data.
FOUNDATION_EXPORT NSArray<WQMCleanTarget *> *WQMCleanVisibleTargets(WQMCleanItem *item);
FOUNDATION_EXPORT WQMCleanCheckState WQMCleanItemCheckState(WQMCleanItem *item);

/// A round check: empty ring, green with a tick, or green with a dash for part of an app.
@interface WQMCleanCheckView : UIView
- (instancetype)initWithDiameter:(CGFloat)diameter;
@property (nonatomic) WQMCleanCheckState state;
/// Cleaned: a green tick, whatever the state.
@property (nonatomic) BOOL done;
/// The circle bounces and the mark turns in: the state has just changed.
- (void)pop;
@end

/// A ring of coloured segments, one per app (or "other"). A segment the user
/// has not picked fades; the centre shows how much is picked.
@interface WQMCleanRingView : UIView
- (instancetype)initWithDiameter:(CGFloat)diameter lineWidth:(CGFloat)lineWidth showsCenter:(BOOL)showsCenter;
- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors picked:(NSArray<NSNumber *> *)picked;
- (void)setCenterText:(nullable NSString *)text caption:(nullable NSString *)caption;
/// Draws the segments in, clockwise, one after another. Call after setFractions.
- (void)drawIn;
/// A segment gives up `fraction` of the ring: what it stood for has been cleaned.
- (void)shrinkSegmentAtIndex:(NSUInteger)index byFraction:(CGFloat)fraction duration:(NSTimeInterval)duration;
/// The clean is over: one full purple ring, a tick in the middle, and a few sparks.
- (void)showCompletionAnimated:(BOOL)animated;
- (void)hideCompletion;
@end

NS_ASSUME_NONNULL_END
