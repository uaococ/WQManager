#import <UIKit/UIKit.h>
#import "WQMCleanerStyle.h"

NS_ASSUME_NONNULL_BEGIN

@interface WQMCleanerOverviewView : UIView
@property (nonatomic, strong, readonly) UIView *card;
/// One switch: on (with a check) when every app is picked; a tap then drops them all.
@property (nonatomic, strong, readonly) UIButton *allButton;
@property (nonatomic, strong, readonly) UIButton *largeButton;
- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive;
/// The card and the list header rise in, and the ring draws itself.
- (void)playEntrance;

/// While a clean runs the card is its progress: the centre of the ring shows
/// what has been freed, and the text beside it says which app, of how many.
/// updateWithItems does nothing until endCleaning.
- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name;
- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name;
/// An app is done: its share of the ring drains away and the freed total becomes `freed`.
- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
/// The same for several apps in one move: each segment loses their share and the freed total is set once.
- (void)drainItems:(NSArray<WQMCleanItem *> *)items freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed;
- (void)endCleaning;
@end

NS_ASSUME_NONNULL_END
