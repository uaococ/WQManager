#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMCleanerViewController : UITableViewController

/// 清理页默认列出所有 App。带上 App 进来时只展开这一个，
/// 并从应用详情「缓存」入口直接落到它的位置。
- (instancetype)initWithApp:(WQMAppModel *)app;

@end

NS_ASSUME_NONNULL_END
