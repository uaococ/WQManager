#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// What the tools page can open.
typedef NS_ENUM(NSInteger, WQMTool) {
    WQMToolRecentGrowth = 0,
    WQMToolStorageChanges,
    WQMToolLargeFiles,
    WQMToolSearchFiles,
    WQMToolBatchBackup,
    WQMToolSharedData,
};

/// "全部" from the Apps screen: a compact Storage changes card on top, then
/// every other tool with a line on what it is for. The page only lists them;
/// `handler` opens the one tapped.
@interface WQMToolsViewController : UIViewController

/// `change` is the change of all app data since the last comparable scan, nil
/// when there is nothing to compare; `samples` are the recent totals, oldest
/// first. `growthName` and `growthAmount` name the app that grew most; nil or 0
/// leaves that line out. `backupCount` shows beside Batch backup when above 0.
- (instancetype)initWithChange:(nullable NSNumber *)change
                       samples:(NSArray<NSNumber *> *)samples
                    growthName:(nullable NSString *)growthName
                  growthAmount:(long long)growthAmount
                   backupCount:(NSUInteger)backupCount
                       handler:(void (^)(WQMTool tool))handler NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
