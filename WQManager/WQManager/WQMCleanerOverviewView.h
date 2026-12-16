#import <UIKit/UIKit.h>
#import "WQMCleanerStyle.h"

NS_ASSUME_NONNULL_BEGIN

@interface WQMCleanerOverviewView : UIView
@property (nonatomic, strong, readonly) UIView *card;
/// One switch: on (with a check) when every app is picked; a tap then drops them all.
@property (nonatomic, strong, readonly) UIButton *allButton;
@property (nonatomic, strong, readonly) UIButton *largeButton;
- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive;
/// On, a figure that changes counts to its new value. Off until the first scan is in.
@property (nonatomic) BOOL animatesChanges;
/// The card and the list header rise in, the ring draws itself and the figures count up.
- (void)playEntrance;

/// While a clean runs the card is its progress: the centre of the ring counts
/// what has been freed, and the text beside it says which app, of how many.
/// updateWithItems does nothing until endCleaning.
- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name;
- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name;
/// An app is done: its share of the ring drains away and the freed total counts up to `freed`.
- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
/// The same for several apps in one move: each segment loses their share and the freed total counts up once.
- (void)drainItems:(NSArray<WQMCleanItem *> *)items freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed;
- (void)endCleaning;
@end

NS_ASSUME_NONNULL_END
