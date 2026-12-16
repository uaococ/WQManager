//
//  WQMNextSteps.h
//  WQManager
//
//  操作成功之后的下一步。所有完成提示都从这里出，保证「主操作只有一个」，
//  用户不用再回列表里重新找入口。
//

#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMNextSteps : NSObject

/// 主操作 + 可选次要操作 + 完成。`primaryHandler`/`secondaryHandler` 在提示
/// 关闭后执行，页面已经回到原处，直接 push 即可。
+ (UIAlertController *)alertWithTitle:(NSString *)title
                              message:(nullable NSString *)message
                         primaryTitle:(nullable NSString *)primaryTitle
                       primaryHandler:(nullable dispatch_block_t)primaryHandler
                       secondaryTitle:(nullable NSString *)secondaryTitle
                     secondaryHandler:(nullable dispatch_block_t)secondaryHandler;

/// 导出备份包并弹系统分享；失败时就地提示。成功后临时文件自动清理。
+ (void)exportBackup:(WQMBackupRecord *)backup
                 from:(UIViewController *)presenter
           sourceView:(nullable UIView *)sourceView;

@end

NS_ASSUME_NONNULL_END
