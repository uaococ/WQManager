#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// What a backup's node on the timeline says: where it came from says more than
/// being the newest, so the newest is marked only when it is an ordinary backup.
typedef NS_ENUM(NSInteger, WQMBackupTimelineKind) {
    WQMBackupTimelineKindPlain,
    WQMBackupTimelineKindLatest,
    WQMBackupTimelineKindSafety,
    WQMBackupTimelineKindDoubtful,
};

FOUNDATION_EXPORT WQMBackupTimelineKind WQMBackupTimelineKindFor(WQMBackupRecord *backup, BOOL newest);
/// A solid disc with a white symbol: blue clock (latest), green shield (saved before a
/// restore), orange exclamation mark (from elsewhere or not verified), grey box.
/// With `ringColor` the disc sits in a ring of that colour, 6 points wider, which keeps
/// the axis from touching it.
FOUNDATION_EXPORT UIView *WQMBackupTimelineNode(WQMBackupTimelineKind kind, CGFloat diameter, UIColor *_Nullable ringColor);
/// "8 分钟前".
FOUNDATION_EXPORT NSString *WQMBackupRelativeText(NSDate *_Nullable date);
/// "今天", "昨天", "12月2日 周三".
FOUNDATION_EXPORT NSString *WQMBackupTimelineDayText(NSDate *day);
/// "今天 19:11".
FOUNDATION_EXPORT NSString *WQMBackupTimelineDayAndTime(NSDate *_Nullable date);

/// The backups of one app on a timeline (mu/WQManager-恢复时间线-demo-v3.html, C2/S1): one
/// axis down the left, a day label on it where the day changes, a node per backup with its
/// card beside it. Shared by the restore workbench and one app's backup page.
@interface WQMBackupTimelineView : UIView
- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// Newest first. Setting it rebuilds the timeline.
@property (nonatomic, copy) NSArray<WQMBackupRecord *> *backups;
/// Cards are "<prefix>.<index>" for UI tests; "restore.version" unless set.
@property (nonatomic, copy) NSString *cardIdentifierPrefix;
/// A card was tapped.
@property (nonatomic, copy, nullable) void (^selectHandler)(WQMBackupRecord *backup, NSUInteger index);
/// Set, cards swipe left to a delete button and long-press to a delete menu.
/// Left unset (the restore workbench), cards only tap.
@property (nonatomic, copy, nullable) void (^deleteHandler)(WQMBackupRecord *backup, NSUInteger index);
@end

NS_ASSUME_NONNULL_END
