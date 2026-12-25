//
//  WQMAppOverviewView.h
//  WQManager
//
//  应用操作面板顶部的「当前情况」：先让用户看到这个 App 现在怎么样，
//  再决定做什么，而不是一上来就是十个按钮。
//

#import <UIKit/UIKit.h>

@class WQMAppModel;
@class WQMAppPanelSummary;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMAppPanelRoute) {
    WQMAppPanelRouteSpace = 0,   // 文件浏览
    WQMAppPanelRouteGrowth,      // 最近变大的目录
    WQMAppPanelRouteBackups,     // 这个 App 的备份
    WQMAppPanelRouteCache,       // 已定位到这个 App 的清理页
    WQMAppPanelRouteTrash,       // 这个 App 的回收站内容
};

/// 面板标题下的「当前情况」：一行四格（大字号时 2×2），
/// 依次是 7 天变化、备份、缓存、回收站（回收站为空时换成数据）。
@interface WQMAppCompactOverviewView : UIView

@property (nonatomic, copy, nullable) void (^routeHandler)(WQMAppPanelRoute route);
/// 每行几格：4（默认）或 2。
@property (nonatomic) NSUInteger columns;

- (void)updateWithSummary:(WQMAppPanelSummary *)summary;

@end

NS_ASSUME_NONNULL_END
