#import <UIKit/UIKit.h>
#import "WQMAppModel.h"
#import "WQMDeviceStorage.h"

NS_ASSUME_NONNULL_BEGIN

/// A tappable card in the Tools row.
@interface WQMAppsTile : UIControl
/// The figure or headline, e.g. "+104.86 MB" or "前往路径".
@property (nonatomic, strong, readonly) UILabel *titleLabel;
/// What it is, e.g. "输入路径打开". Hidden on the changes tile, which shows
/// only the size figure.
@property (nonatomic, strong, readonly) UILabel *detailLabel;
- (instancetype)initWithSymbol:(NSString *)symbol;
- (void)updateFonts;
@end

/// Everything above the list: the App data card and the Tools row.
@interface WQMAppsSummaryView : UIView

/// The System Group chip.
@property (nonatomic, strong, readonly) WQMAppsTile *systemGroupTile;
/// The Favorite Paths chip.
@property (nonatomic, strong, readonly) WQMAppsTile *favoritesTile;
/// The App shared containers chip.
@property (nonatomic, strong, readonly) WQMAppsTile *appSharedTile;
/// Storage changes figure behind the big number: icon and signed size.
@property (nonatomic, strong, readonly) UIControl *changeButton;
/// The Go to Path chip: asks for a path and opens it.
@property (nonatomic, strong, readonly) WQMAppsTile *goToPathTile;
/// The Search Files chip.
@property (nonatomic, strong, readonly) WQMAppsTile *searchFilesTile;
/// The Batch Backup chip.
@property (nonatomic, strong, readonly) WQMAppsTile *batchBackupTile;
/// The big App-data figure: tapping it opens Large Files.
@property (nonatomic, strong, readonly) UIControl *usedButton;
- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(nullable NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale;
/// All measured app data and how many apps it covers, for the top card.
- (void)setAppData:(unsigned long long)total appCount:(NSUInteger)count;
/// The Storage changes figure behind the big number. `delta` is the
/// change of all measured app data since the last comparable scan, nil when
/// there is nothing to compare with yet.
- (void)setChange:(nullable NSNumber *)delta;
/// Stacks the Tools chips at accessibility text sizes.
- (void)updateForContentSize;
/// While a scan runs a glint crosses the storage bar.
@property (nonatomic, assign) BOOL continuousScanMotion;
/// The first appearance: the cards rise in one after another, the figures
/// count up and the bars grow. Does nothing the second time.
- (void)playEntrance;
/// While searching the storage card and the tool chips step aside so the
/// results are not pushed under the keyboard.
@property (nonatomic, assign, readonly, getter=isCardCollapsed) BOOL cardCollapsed;
- (void)setCardCollapsed:(BOOL)collapsed;

@end

NS_ASSUME_NONNULL_END
