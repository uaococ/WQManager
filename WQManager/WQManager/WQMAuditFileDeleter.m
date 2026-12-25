//  WQMAuditFileDeleter.m
//  WQManager
//

#import "WQMAuditFileDeleter.h"
#import "WQMAppModel.h"
#import "WQMFileAudit.h"
#import "WQMAlertPresenter.h"
#import "WQMFileOperationMenu.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMOperationStore.h"
#import "WQMSafeTrashMover.h"
#import "WQMTheme.h"
#import "WQMTrashStore.h"

@implementation WQMAuditFileDeleter {
    NSDictionary<NSString *, WQMAppModel *> *_appsByBundle;
    __weak UIViewController *_presenter;
    BOOL _deleteRemoved;
    NSArray<NSNumber *> *_deleteOutcomes;
    NSMutableSet<NSString *> *_removedPaths;
    void (^_completion)(NSSet<NSString *> *);
}

- (instancetype)initWithAppsByBundle:(NSDictionary<NSString *, WQMAppModel *> *)appsByBundle
                           presenter:(UIViewController *)presenter
{
    self = [super init];
    if (self) {
        _appsByBundle = [appsByBundle copy];
        _presenter = presenter;
    }
    return self;
}

/// Straight into the recycle bin, no confirmation dialog, like the file
/// browser, in its own bin session.
- (void)deleteFile:(WQMAuditFile *)file
        completion:(void (^)(NSSet<NSString *> *))completion
{
    if (!file) { if (completion) completion([NSSet set]); return; }
    NSString *level = file.absolutePath.stringByDeletingLastPathComponent;
    if (!level.length) return;
    if ([WQMFileOperationMenu writeRefusedForPath:level]) {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
        return;
    }
    _completion = [completion copy];
    _removedPaths = [NSMutableSet new];
    _deleteRemoved = NO;
    _deleteOutcomes = @[];
    // No app-closed prompt: unknown run state counts as closed in the mover;
    // an app seen running still stops the move there.
    [self moveFileToTrash:file level:level];
}

/// The container exactly as the scan recorded it. Nil when its identity was
/// never established, in which case nothing may leave it.
- (nullable WQMSafeTrashContainer *)trashContainerForApp:(WQMAppModel *)app
{
    if (!app || !app.accessAvailable || !app.identityKnown ||
        !app.bundleIdentifier.length || !app.containerPath.length) return nil;
    NSString *identifier = app.bundleIdentifier;
    return [[WQMSafeTrashContainer alloc] initWithPath:app.containerPath
                                                device:app.containerDevice
                                                 inode:app.containerInode
                                            identifier:identifier
                              runningBundleIdentifiers:@[app.bundleIdentifier]];
}

- (void)moveFileToTrash:(WQMAuditFile *)file level:(NSString *)level
{
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    WQMSafeTrashContainer *container = file.groupIdentifier.length
        ? [WQMSafeTrashContainer captureAtPath:file.containerPath
                                    identifier:file.groupIdentifier
                    runningBundleIdentifiers:app ? @[app.bundleIdentifier] : @[]]
        : [self trashContainerForApp:app];
    if (!container) {
        _deleteOutcomes = @[@(WQMSafeTrashOutcomeContainerChanged)];
        [self finishDelete];
        return;
    }
    NSArray<WQMSafeTrashItem *> *items =
        [WQMSafeTrashMover captureItemsNamed:@[file.relativePath.lastPathComponent]
                                     inLevel:level container:container];
    WQMSafeTrashItem *item = items.firstObject;
    item.bytes = file.bytes;

    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil cancelHandler:nil]) {
        _deleteOutcomes = @[@(WQMSafeTrashOutcomeItemChanged)];
        [self finishDelete];
        return;
    }
    NSArray<NSDictionary *> *planned = item.captured
        ? @[[item manifestEntryForContainer:container]] : @[];
    NSString *trash = planned.count
        ? [WQMTrashStore prepareSessionForLevel:level source:level items:planned] : nil;
    if (planned.count && !trash) {
        [WQMLongOperationBanner.shared hide];
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")];
        _deleteOutcomes = @[@(WQMSafeTrashOutcomeItemChanged)];
        [self finishDelete];
        return;
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                 bundleIdentifier:app.bundleIdentifier ?: file.bundleIdentifier ?: @""];
    [WQMOperationStore updateRecord:record];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<NSNumber *> *outcomes = trash
            ? [WQMSafeTrashMover moveItems:items fromContainer:container intoSession:trash]
            : @[@(WQMSafeTrashOutcomeItemChanged)];
        BOOL removed = outcomes.firstObject.integerValue == WQMSafeTrashOutcomeMoved;
        if (trash && !removed) [WQMTrashStore discardEmptySessionAtPath:trash];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            record.status = removed ? WQMOperationStatusSuccess
                                    : WQMOperationStatusFailure;
            [WQMOperationStore updateRecord:record];

            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_deleteOutcomes = outcomes;
            self->_deleteRemoved = removed;
            if (removed) [self->_removedPaths addObject:file.absolutePath];
            [self finishDelete];
        });
    });
}

- (void)finishDelete
{
    NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:_deleteOutcomes];
    if (_deleteRemoved) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESULT_TITLE", @"已移入回收站")];
    } else {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:summary ?: [NSString stringWithFormat:
                              WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                              (unsigned long)1]];
    }
    NSSet<NSString *> *removed = [_removedPaths copy];
    void (^completion)(NSSet<NSString *> *) = _completion;
    _deleteRemoved = NO;
    _deleteOutcomes = nil;
    _removedPaths = nil;
    _completion = nil;
    if (completion) completion(removed);
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    [WQMAlertPresenter presentMessageWithTitle:title body:body presenter:_presenter];
}

@end
