#import "WQMNextSteps.h"
#import "WQMExportSheet.h"

#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"

@implementation WQMNextSteps

+ (UIAlertController *)alertWithTitle:(NSString *)title
                              message:(nullable NSString *)message
                         primaryTitle:(nullable NSString *)primaryTitle
                       primaryHandler:(nullable dispatch_block_t)primaryHandler
                       secondaryTitle:(nullable NSString *)secondaryTitle
                     secondaryHandler:(nullable dispatch_block_t)secondaryHandler
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    if (primaryTitle.length) {
        [alert addAction:[UIAlertAction actionWithTitle:primaryTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            if (primaryHandler) primaryHandler();
        }]];
    }
    if (secondaryTitle.length) {
        [alert addAction:[UIAlertAction actionWithTitle:secondaryTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            if (secondaryHandler) secondaryHandler();
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"DONE", @"完成")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    return alert;
}

+ (void)exportBackup:(WQMBackupRecord *)backup
                 from:(UIViewController *)presenter
           sourceView:(nullable UIView *)sourceView
{
    [WQMExportSheet exportBackup:backup from:presenter sourceView:sourceView];
}

@end
