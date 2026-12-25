#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Where a backup came from, for the words on its card.
typedef NS_ENUM(NSInteger, WQMBackupTimelineKind) {
    WQMBackupTimelineKindPlain,
    WQMBackupTimelineKindSafety,
    WQMBackupTimelineKindDoubtful,
};

FOUNDATION_EXPORT WQMBackupTimelineKind WQMBackupTimelineKindFor(WQMBackupRecord *backup);
/// "8 分钟前".
FOUNDATION_EXPORT NSString *WQMBackupRelativeText(NSDate *_Nullable date);
/// "今天", "昨天", "12月2日 周三".
FOUNDATION_EXPORT NSString *WQMBackupTimelineDayText(NSDate *day);
/// "今天 19:11".
FOUNDATION_EXPORT NSString *WQMBackupTimelineDayAndTime(NSDate *_Nullable date);

/// The backups of one app, newest first: a day label where the day changes and
/// one card per backup. Shared by the restore workbench and one app's backup page.
@interface WQMBackupTimelineView : UIView
- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// Newest first. Setting it rebuilds the timeline.
@property (nonatomic, copy) NSArray<WQMBackupRecord *> *backups;
/// Cards are "<prefix>.<index>" for UI tests; "restore.version" unless set.
@property (nonatomic, copy) NSString *cardIdentifierPrefix;
/// A card was tapped. Ignored while `menuProvider` is set: a tap does nothing
/// there (a tap on a card slid open only closes it).
@property (nonatomic, copy, nullable) void (^selectHandler)(WQMBackupRecord *backup, NSUInteger index);
/// Set, cards swipe left to round buttons. Left unset (the restore
/// workbench), cards only tap.
@property (nonatomic, copy, nullable) void (^deleteHandler)(WQMBackupRecord *backup, NSUInteger index);
/// Set, the swipe also shows a round star button left of delete, toggling
/// important-backup protection.
@property (nonatomic, copy, nullable) void (^protectHandler)(WQMBackupRecord *backup, NSUInteger index);
/// Set, long-pressing a card opens this system menu with the card preview.
@property (nonatomic, copy, nullable) UIMenu *_Nullable (^menuProvider)(WQMBackupRecord *backup, NSUInteger index);
/// Content-check states by backup path: @[verifiedAt or NSNull, failedAt or
/// NSNull]. Set (even empty), the card's right side is a capsule showing
/// 校验通过 / 校验失败 / 未校验 instead of how long ago and a chevron.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSArray *> *verificationStates;
/// Paths being checked right now: their capsule reads 校验中… and is disabled.
@property (nonatomic, copy, nullable) NSSet<NSString *> *verifyingPaths;
/// Set, tapping the capsule checks that backup again. Left unset (the restore
/// workbench), the capsule only shows the state and taps fall to the card.
@property (nonatomic, copy, nullable) void (^verifyHandler)(WQMBackupRecord *backup, NSUInteger index);
@end

NS_ASSUME_NONNULL_END
