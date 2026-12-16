#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// What a row is known by, across reloads.
FOUNDATION_EXPORT NSString *WQMAppsRowKey(WQMAppModel *app);

/// One app per row, each on its own soft grey card: the icon on a white disc,
/// name and bundle identifier, a status mark (↑ grew, ! limited) and the size
/// in a white capsule, with the growth under it. Also draws the empty states.
@interface WQMAppRowCell : UITableViewCell

/// `growth` is the size gained since the last comparable scan; 0 hides it.
- (void)configureWithApp:(WQMAppModel *)app growth:(long long)growth;
- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status;
/// The search found nothing.
- (void)configureEmptySearch;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;

/// What the row shows, for the list to compare before and after a reload.
/// `appKey` is nil in the empty states.
@property (nonatomic, copy, readonly, nullable) NSString *appKey;
@property (nonatomic, readonly) unsigned long long shownBytes;
@property (nonatomic, readonly) BOOL showsSize;
@property (nonatomic, readonly) BOOL showsGrowth;
/// The row is already in its new place: it starts `offset` points away and slides home.
- (void)slideFromOffset:(CGFloat)offset delay:(NSTimeInterval)delay;
/// A row that was not there before the reload fades in.
- (void)playAppearWithDelay:(NSTimeInterval)delay;
/// The size counts from `bytes` to what the row now shows and its capsule
/// flashes; a growth mark that is new fades in.
- (void)countSizeFromBytes:(unsigned long long)bytes growthWasShown:(BOOL)growthWasShown;

@end

NS_ASSUME_NONNULL_END
