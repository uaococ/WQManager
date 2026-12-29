//
//  WQMAuditFileDeleter.m
//  WQManager
//

#import "WQMAuditFileDeleter.h"
#import "WQAccess.h"
#import "WQMDataRefresh.h"
#import "WQMFileAudit.h"
#import "WQMAlertPresenter.h"
#import "WQMFileCopy.h"
#import "WQMFileOperationMenu.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMOperationStore.h"
#import "WQMTheme.h"
#include <errno.h>
#include <string.h>

@implementation WQMAuditFileDeleter {
    __weak UIViewController *_presenter;
}

- (instancetype)initWithPresenter:(UIViewController *)presenter
{
    self = [super init];
    if (self) {
        _presenter = presenter;
    }
    return self;
}

- (void)deleteFile:(WQMAuditFile *)file
        completion:(void (^)(NSSet<NSString *> *))completion
{
    if (!file) { if (completion) completion([NSSet set]); return; }
    NSString *level = file.absolutePath.stringByDeletingLastPathComponent;
    if (!level.length) { if (completion) completion([NSSet set]); return; }
    if ([WQMFileOperationMenu writeRefusedForPath:level]) {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
        if (completion) completion([NSSet set]);
        return;
    }
    NSString *name = file.absolutePath.lastPathComponent;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:
            WQML(@"LENS_DELETE_CONFIRM_TITLE", @"删除“%@”？"), name]
                         message:WQML(@"LENS_DELETE_CONFIRM_BODY", @"彻底删除，不能还原。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        if (completion) completion([NSSet set]);
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_DELETE", @"删除")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf deleteFileForGood:file level:level completion:completion];
    }]];
    [_presenter presentViewController:alert animated:YES completion:nil];
}

- (void)deleteFileForGood:(WQMAuditFile *)file
                    level:(NSString *)level
               completion:(void (^)(NSSet<NSString *> *))completion
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"LENS_DELETING", @"正在删除…")
                                                  status:nil cancelHandler:nil]) {
        if (completion) completion([NSSet set]);
        return;
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                 bundleIdentifier:file.bundleIdentifier ?: @""];
    record.targetsAppDataContainer = WQMPathIsInAppDataContainer(file.absolutePath);
    [WQMOperationStore updateRecord:record];
    NSString *path = file.absolutePath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL borrowed = wq_grant_acquire(level);
        int failure = 0;
        BOOL removed = WQMDeleteItemAtPath(path, &failure);
        if (borrowed) wq_grant_release(level);
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            record.status = removed ? WQMOperationStatusSuccess
                                    : WQMOperationStatusFailure;
            [WQMOperationStore updateRecord:record];
            __strong typeof(weakSelf) self = weakSelf;
            if (removed) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"LENS_DELETED", @"已删除")];
            } else if (self) {
                [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                                body:[NSString stringWithFormat:
                                      WQML(@"LENS_DELETE_FAILED_REASON", @"删除失败：%@"),
                                      [NSString stringWithUTF8String:strerror(failure ?: EIO)] ?: @""]];
            }
            if (completion) completion(removed ? [NSSet setWithObject:path] : [NSSet set]);
        });
    });
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    [WQMAlertPresenter presentMessageWithTitle:title body:body presenter:_presenter];
}

@end
