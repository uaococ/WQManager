#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMAppAction) {
    WQMAppActionQuickBackup = 0,
    WQMAppActionRestore,
    WQMAppActionInspectSpace,
    WQMAppActionCopyBundleID,
    WQMAppActionClearCache,
    WQMAppActionCustomBackup,
    WQMAppActionClearData,
};

@interface WQMAppActionsViewController : UIViewController

@property (nonatomic, copy, nullable) void (^actionHandler)(WQMAppAction action);
/// Runs as the panel starts to close itself, with the transition to animate beside.
@property (nonatomic, copy, nullable) void (^willDismissHandler)(id<UIViewControllerTransitionCoordinator> _Nullable coordinator);
/// Bytes gained since the last comparable scan; 0 hides the growth capsule.
@property (nonatomic) long long growth;
/// Shows "系统" rather than "第三方" in the header.
@property (nonatomic) BOOL systemApp;
/// 「当前情况」概览被点按后要跳去哪一屏。面板自己先关闭，再回调。
@property (nonatomic, copy, nullable) void (^overviewHandler)(NSInteger route);
/// 菜单完全关闭时通知宿主，包含点按跳转和手势关闭。
@property (nonatomic, copy, nullable) dispatch_block_t dismissalHandler;

- (instancetype)initWithApp:(WQMAppModel *)app NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                        bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

