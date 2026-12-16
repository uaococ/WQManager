#import <UIKit/UIKit.h>
#import "WQMBackupQueue.h"
#import "WQMAppIconView.h"

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// Pieces of the batch backup's run page (mu/WQManager-批量备份进度与结果-demo-v3.html).

/// An app icon as a rounded square (the shared WQMAppIconView, which asks for it and follows it).
@interface WQMBatchAppIconView : WQMAppIconView
- (void)showApp:(nullable WQMAppModel *)app;
@end

/// The finished, failed or paused batch: up to four icons overlapping, "+N" for the rest, and
/// a status badge (a tick, an exclamation mark or a pause sign) at the top right.
@interface WQMBatchStackView : UIView
- (void)showApps:(NSArray<WQMAppModel *> *)apps total:(NSUInteger)total
          symbol:(NSString *)symbol tint:(UIColor *)tint;
@end

/// Three numbers side by side on a card (done / left / time).
@interface WQMBatchStatCard : UIView
- (void)setValues:(NSArray<NSString *> *)values captions:(NSArray<NSString *> *)captions;
@end

/// A cell whose content sits on a card inset from the edges; the card's corners are rounded at
/// the top of a group (its header) and at the bottom (its last row), with a gap after the last.
@interface WQMBatchCardCell : UITableViewCell
@property (nonatomic, strong, readonly) UIView *card;
- (void)setTop:(BOOL)top bottom:(BOOL)bottom;
@end

/// The top of a group's card: its name.
@interface WQMBatchGroupHeaderCell : WQMBatchCardCell
- (void)configureWithTitle:(NSString *)title alert:(BOOL)alert;
@end

/// One app of the batch inside a group's card.
@interface WQMBatchResultCell : WQMBatchCardCell
/// Retrying this app alone (shown for failures).
@property (nonatomic, copy, nullable) void (^retryHandler)(void);
- (void)configureWithJob:(WQMBackupJob *)job first:(BOOL)first last:(BOOL)last;
@end

/// "1 分 9 秒", "23 秒".
FOUNDATION_EXPORT NSString *WQMBatchDurationText(NSTimeInterval seconds);

NS_ASSUME_NONNULL_END
