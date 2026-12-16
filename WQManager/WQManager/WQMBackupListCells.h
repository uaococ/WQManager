#import <UIKit/UIKit.h>
#import "WQMAppIconView.h"

@class WQMBackupRecord;
@class WQMBackupGroup;

NS_ASSUME_NONNULL_BEGIN

/// "今天 18:20", "昨天 09:02", "12月3日 21:40" or, in another year, the full date.
NSString *WQMBackupTimestampText(NSDate *_Nullable date);
/// Only the clock time, for rows under a "今天" or "昨天" heading.
NSString *WQMBackupClockText(NSDate *_Nullable date);
/// The kind of backup in words: the safety backup taken before a restore, or the scope.
NSString *WQMBackupKindText(WQMBackupRecord *backup);
BOOL WQMBackupIsSafety(WQMBackupRecord *backup);
NSString *WQMBackupSizeText(WQMBackupRecord *backup);

/// Which edges of a grey card a row draws. A card spans several rows: the
/// first draws the top corners, the last the bottom corners and the gap below.
typedef NS_OPTIONS(NSUInteger, WQMBackupCardEdges) {
    WQMBackupCardEdgeNone = 0,
    WQMBackupCardEdgeTop = 1 << 0,
    WQMBackupCardEdgeBottom = 1 << 1,
};

/// A table row that draws its share of a grey card.
@interface WQMBackupCardRowCell : UITableViewCell
@property (nonatomic, strong, readonly) UIView *cardView;
/// Content goes here; it is inset inside the card.
@property (nonatomic, strong, readonly) UIView *body;
@property (nonatomic) WQMBackupCardEdges edges;
/// The view that dips while the row is pressed; the card by default.
@property (nonatomic, weak, nullable) UIView *pressView;
/// Just added to the list: the row drops in from above and a purple outline fades from it.
- (void)playArrival;
@end

/// The head of an app's card: icon, name, count and latest time, total size.
@interface WQMBackupGroupHeaderCell : WQMBackupCardRowCell
- (void)configureWithGroup:(WQMBackupGroup *)group;
/// The total has just changed: it swells and flashes purple for a moment.
- (void)pulseSize;
@end

/// A backup folder whose manifest cannot be read: an orange "!", its name and why.
/// Such folders take no part in restore, export or comparison.
@interface WQMBackupAnomalyCell : WQMBackupCardRowCell
- (void)configureWithName:(NSString *)name reason:(NSString *)reason;
@end

/// A small grey heading over the rows (the anomaly section).
@interface WQMBackupHeadingCell : UITableViewCell
- (void)configureWithText:(NSString *)text;
@end

/// The empty state: no backups yet, or nothing matches.
@interface WQMBackupEmptyCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol;
@end

/// An app icon on a round disc.
@interface WQMBackupIconDisc : UIView
- (instancetype)initWithDiameter:(CGFloat)diameter iconSide:(CGFloat)side;
@property (nonatomic, strong, readonly) WQMAppIconView *iconView;
/// Shows the app's icon (the letter tile until it is found) and keeps it up to date.
- (void)setBundleIdentifier:(nullable NSString *)bundleIdentifier displayName:(nullable NSString *)displayName;
/// Like setBundleIdentifier:displayName:, but a loading icon shows a shimmering
/// skeleton instead of a letter tile, and it pops in when it arrives on screen.
- (void)showIconForBundleIdentifier:(nullable NSString *)bundleIdentifier
                        displayName:(nullable NSString *)displayName
                           animated:(BOOL)animated;
@end

NS_ASSUME_NONNULL_END
