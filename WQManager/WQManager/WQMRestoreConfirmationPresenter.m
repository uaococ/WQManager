#import "WQMRestoreConfirmationPresenter.h"

#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMBackupStore.h"
#import "WQMRestoreFlowViewController.h"

@implementation WQMRestoreConfirmationPresenter
{
    void (^_completion)(BOOL restored);
    WQMAppModel *_pendingApp;
}

#pragma mark - 流程

/// The restore sheet (WQMRestoreFlowViewController) takes it from here: what changes,
/// hold to start, the app closed or vouched for, progress and the result.
- (void)beginForBackup:(WQMBackupRecord *)backup
                   app:(WQMAppModel *)app
            completion:(void (^)(BOOL))completion
{
    if (!backup || !app) return;
    if (app.isSelf) {
        [WQMAlertPresenter presentSelfBlockedWithTitle:WQML(@"SELF_RESTORE_BLOCKED_TITLE", @"不能恢复到 WQManager 自己")
            message:WQML(@"SELF_RESTORE_BLOCKED_MESSAGE", @"恢复会覆盖现在的设置、Token 和备份索引，正在运行的数据被换掉会出问题。")];
        if (completion) completion(NO);
        return;
    }
    _completion = [completion copy];
    _pendingApp = app;
    WQMRestoreFlowViewController *flow = [[WQMRestoreFlowViewController alloc] initWithBackup:backup app:app];
    __weak typeof(self) weakSelf = self;
    flow.finishHandler = ^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        void (^done)(BOOL) = self->_completion;
        self->_completion = nil;
        self->_pendingApp = nil;
        if (done) done(restored);
    };
    [WQMAlertPresenter presentViewController:flow animated:YES completion:nil];
}

@end
