#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 常用路径：顶部输入路径直接前往（逐层建议），下面是最近输入
/// 和预置常用位置。
@interface WQMCommonPathsViewController : UITableViewController

- (instancetype)init;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
