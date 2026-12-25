#import <UIKit/UIKit.h>
#import "WQMDeviceStorage.h"

NS_ASSUME_NONNULL_BEGIN

/// A tappable card in the Tools row.
@interface WQMAppsTile : UIControl
/// The figure or headline, e.g. "+104.86 MB" or "应用共享容器".
@property (nonatomic, strong, readonly) UILabel *titleLabel;
/// What it is, e.g. "AppGroup". Hidden on the changes tile, which shows
/// only the size figure.
@property (nonatomic, strong, readonly) UILabel *detailLabel;
- (instancetype)initWithSymbol:(NSString *)symbol;
/// 主符号右下角叠一个小角标符号（如文件夹加星标）。
- (instancetype)initWithSymbol:(NSString *)symbol badgeSymbol:(nullable NSString *)badgeSymbol;
- (void)updateFonts;
@end

/// Everything above the list: the App data card and the Tools row.
@interface WQMAppsSummaryView : UIView

/// The Search Files chip.
@property (nonatomic, strong, readonly) WQMAppsTile *searchFilesTile;
/// The App shared containers chip.
@property (nonatomic, strong, readonly) WQMAppsTile *appSharedTile;
/// The Common Paths chip.
@property (nonatomic, strong, readonly) WQMAppsTile *commonPathsTile;
- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(nullable NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale;
/// Scan progress text only: swaps the status line without touching the
/// storage split, fractions, figures or layout, so per-container progress
/// reports stay cheap on the main thread.
- (void)updateStatusText:(nullable NSString *)status;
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
