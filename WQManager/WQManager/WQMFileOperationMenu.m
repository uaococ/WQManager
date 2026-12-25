//
//  WQMFileOperationMenu.m
//  WQManager
//

#import "WQMFileOperationMenu.h"
#import "WQMAlertPresenter.h"
#import "WQMFileOperations.h"
#import "WQMLanguageManager.h"
#import "WQMSafetyPolicy.h"
#import "WQAccess.h"
#import "WQMExtraTools.h"
#import "WQMTheme.h"

@implementation WQMFileOperationMenu

+ (BOOL)writeRefusedForPath:(NSString *)path
{
    return !path.length || wq_is_backup_storage_path(path) ||
        [WQMSafetyPolicy isProtectedSystemPath:path];
}

+ (NSArray<UIAction *> *)actionsForPaths:(NSArray<NSString *> *)paths
                                allowCut:(BOOL)allowCut
                             allowRename:(BOOL)allowRename
                                noAccess:(BOOL)noAccess
                               presenter:(UIViewController *)presenter
                                 refresh:(void (^)(void))refresh
{
    if (!paths.count) return @[];
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_COPY", @"复制")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        [WQMFilePasteboard.shared stagePaths:paths move:NO];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"BROWSER_COPIED", @"已复制")];
    }]];
    if (allowCut) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_CUT", @"剪切")
                                               image:[UIImage systemImageNamed:@"scissors"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [WQMFilePasteboard.shared stagePaths:paths move:YES];
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [WQMAlertPresenter showToast:WQML(@"BROWSER_CUT_DONE", @"已剪切")];
        }]];
    }
    if (allowRename && paths.count == 1) {
        NSString *path = paths.firstObject;
        __weak UIViewController *weakPresenter = presenter;
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                                               image:[UIImage systemImageNamed:@"pencil"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [self promptRenamePath:path presenter:weakPresenter refresh:refresh];
        }]];
    }
    // ZIP compress/extract ride the same menu in every file list.
    __weak UIViewController *weakPresenter = presenter;
    if (paths.count == 1) {
        NSString *path = paths.firstObject;
        if ([WQMExtraTools isZipPath:path]) {
            [actions addObject:[UIAction
                actionWithTitle:WQML(@"ZIP_EXTRACT", @"解压到当前文件夹")
                          image:[UIImage systemImageNamed:@"archivebox"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                [WQMExtraTools extractZipAtPath:path presenter:weakPresenter
                                        refresh:refresh];
            }]];
        }
    }
    [actions addObject:[UIAction
        actionWithTitle:WQML(@"ZIP_COMPRESS", @"压缩为 ZIP")
                  image:[UIImage systemImageNamed:@"archivebox.fill"]
             identifier:nil
                handler:^(__unused UIAction *action) {
        [WQMExtraTools compressPaths:paths presenter:weakPresenter refresh:refresh];
    }]];
    // Copying the path reads nothing, so it stays available when the item
    // itself cannot be read - the same rule the file browser's own menu
    // follows, instead of this menu offering no way to copy it at all.
    UIAction *copyPathAction = [UIAction
        actionWithTitle:WQML(@"LENS_COPY_PATH", @"复制路径")
                  image:[UIImage systemImageNamed:@"doc.on.doc"]
             identifier:nil
                handler:^(__unused UIAction *action) {
        UIPasteboard.generalPasteboard.string =
            [paths componentsJoinedByString:@"\n"];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
    }];
    [actions addObject:copyPathAction];
    if (noAccess) {
        for (UIAction *action in actions) {
            if (action != copyPathAction)
                action.attributes |= UIMenuElementAttributesDisabled;
        }
    }
    return actions;
}

+ (void)promptRenamePath:(NSString *)path
               presenter:(UIViewController *)presenter
                 refresh:(void (^)(void))refresh
{
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = path.lastPathComponent;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakPresenter = presenter;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_RENAME_CONFIRM", @"确定")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self renamePath:path
                  toName:alert.textFields.firstObject.text
               presenter:weakPresenter
                 refresh:refresh];
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

+ (void)renamePath:(NSString *)path
            toName:(NSString *)name
         presenter:(UIViewController *)presenter
           refresh:(void (^)(void))refresh
{
    if (![WQMFileOperations validName:name] || [self writeRefusedForPath:path]) {
        [self presentFailure:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                        body:WQML(@"BROWSER_NAME_INVALID", @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")
                   presenter:presenter];
        return;
    }
    NSString *directory = path.stringByDeletingLastPathComponent;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(directory);
        NSString *failure = nil;
        BOOL ok = [WQMFileOperations renamePath:path toName:name error:&failure];
        if (borrowed) wq_grant_release(directory);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (refresh) refresh();
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_RENAMED", @"已重命名")];
            } else {
                [self presentFailure:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                                body:failure ?: WQML(@"BROWSER_NAME_INVALID",
                                    @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")
                           presenter:presenter];
            }
        });
    });
}

+ (void)presentFailure:(NSString *)title
                  body:(NSString *)body
             presenter:(UIViewController *)presenter
{
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

@end
