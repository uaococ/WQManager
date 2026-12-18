//
//  WQMAuditFileDeleter.m
//  WQManager
//

#import "WQMAuditFileDeleter.h"
#import "WQMAppModel.h"
#import "WQMFileAudit.h"
#import "WQMAlertPresenter.h"
#import "WQMAppClosedPrompt.h"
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
    NSUInteger _deleteTotal;
    NSUInteger _deleteRemoved;
    NSMutableArray<NSNumber *> *_deleteOutcomes;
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
/// browser. Files can span apps and folders, so they move group by group
/// (one app, one folder per group), each group its own bin session.
- (void)deleteFiles:(NSArray<WQMAuditFile *> *)files
         completion:(void (^)(NSSet<NSString *> *))completion
{
    if (!files.count) { if (completion) completion([NSSet set]); return; }
    _completion = [completion copy];
    _removedPaths = [NSMutableSet new];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byKey = [NSMutableDictionary new];
    NSMutableArray<NSMutableDictionary *> *groups = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *appNames = [NSMutableDictionary new];
    for (WQMAuditFile *file in files) {
        NSString *parent = file.absolutePath.stringByDeletingLastPathComponent;
        if (!parent.length) continue;
        if ([WQMFileOperationMenu writeRefusedForPath:parent]) {
            [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                            body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
            return;
        }
        NSString *key = [NSString stringWithFormat:@"%@\n%@",
                         file.containerPath ?: @"", parent];
        NSMutableDictionary *group = byKey[key];
        if (!group) {
            group = [@{@"app": _appsByBundle[file.bundleIdentifier] ?: [NSNull null],
                       @"file": file,
                       @"level": parent,
                       @"files": [NSMutableArray new]} mutableCopy];
            byKey[key] = group;
            [groups addObject:group];
        }
        [group[@"files"] addObject:file];
        // Only a real app can be asked to close; a shared container with no
        // known owner has no app to name.
        if (_appsByBundle[file.bundleIdentifier]) {
            appNames[file.bundleIdentifier] = file.appName ?: file.bundleIdentifier;
        }
    }
    if (!groups.count) return;
    _deleteTotal = files.count;
    _deleteRemoved = 0;
    _deleteOutcomes = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    // One app-closed confirmation for the whole deletion.
    [WQMAppClosedPrompt confirmClosedForContainerApps:appNames
                                              proceed:^(BOOL confirmedClosed) {
        [weakSelf moveDeleteGroups:groups index:0 appsConfirmedClosed:confirmedClosed];
    } cancel:nil];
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

- (void)moveDeleteGroups:(NSArray<NSMutableDictionary *> *)groups
                   index:(NSUInteger)index
     appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    if (index >= groups.count) {
        [self finishDelete];
        return;
    }
    NSMutableDictionary *group = groups[index];
    NSArray<WQMAuditFile *> *files = group[@"files"];
    NSString *level = group[@"level"];
    WQMAppModel *app = [group[@"app"] isKindOfClass:WQMAppModel.class] ? group[@"app"] : nil;
    __weak typeof(self) weakSelf = self;
    void (^next)(void) = ^{
        [weakSelf moveDeleteGroups:groups index:index + 1
               appsConfirmedClosed:appsConfirmedClosed];
    };
    WQMAuditFile *sample = group[@"file"];
    WQMSafeTrashContainer *container = sample.groupIdentifier.length
        ? [WQMSafeTrashContainer captureAtPath:sample.containerPath
                                    identifier:sample.groupIdentifier
                    runningBundleIdentifiers:app ? @[app.bundleIdentifier] : @[]]
        : [self trashContainerForApp:app];
    if (!container) {
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeContainerChanged)];
        }
        next();
        return;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (WQMAuditFile *file in files) [names addObject:file.relativePath.lastPathComponent];
    NSArray<WQMSafeTrashItem *> *items =
        [WQMSafeTrashMover captureItemsNamed:names inLevel:level container:container];
    for (NSUInteger i = 0; i < items.count; i++) items[i].bytes = files[i].bytes;

    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil cancelHandler:nil]) {
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        next();
        return;
    }
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray new];
    for (WQMSafeTrashItem *item in items) {
        if (item.captured) [planned addObject:[item manifestEntryForContainer:container]];
    }
    NSString *trash = planned.count
        ? [WQMTrashStore prepareSessionForLevel:level source:level items:planned] : nil;
    if (planned.count && !trash) {
        [WQMLongOperationBanner.shared hide];
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")];
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        next();
        return;
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                 bundleIdentifier:app.bundleIdentifier ?: sample.bundleIdentifier ?: @""];
    [WQMOperationStore updateRecord:record];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<NSNumber *> *outcomes = [NSMutableArray new];
        if (trash) {
            [outcomes addObjectsFromArray:[WQMSafeTrashMover moveItems:items
                                                         fromContainer:container
                                                           intoSession:trash
                                                   appsConfirmedClosed:appsConfirmedClosed]];
        } else {
            for (NSUInteger i = 0; i < items.count; i++) {
                [outcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
            }
        }
        unsigned long long freed = 0;
        NSUInteger removed = 0;
        NSMutableSet<NSString *> *movedPaths = [NSMutableSet new];
        for (NSUInteger i = 0; i < items.count && i < outcomes.count; i++) {
            if (outcomes[i].integerValue != WQMSafeTrashOutcomeMoved) continue;
            freed += items[i].bytes;
            removed += 1;
            [movedPaths addObject:files[i].absolutePath];
        }
        if (trash && !removed) [WQMTrashStore discardEmptySessionAtPath:trash];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            record.status = removed == items.count ? WQMOperationStatusSuccess
                                                    : WQMOperationStatusFailure;
            [WQMOperationStore updateRecord:record];

            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self->_deleteOutcomes addObjectsFromArray:outcomes];
            self->_deleteRemoved += removed;
            [self->_removedPaths unionSet:movedPaths];
            next();
        });
    });
}

- (void)finishDelete
{
    NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:_deleteOutcomes];
    if (_deleteRemoved && _deleteRemoved < _deleteTotal) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [self presentMessage:WQML(@"LENS_TRASH_RESULT_PARTIAL_TITLE", @"部分文件已移入回收站")
                        body:summary ?: [NSString stringWithFormat:
                              WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                              (unsigned long)(_deleteTotal - _deleteRemoved)]];
    } else if (_deleteRemoved) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESULT_TITLE", @"已移入回收站")];
    } else if (_deleteTotal) {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:summary ?: [NSString stringWithFormat:
                              WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                              (unsigned long)_deleteTotal]];
    }
    NSSet<NSString *> *removed = [_removedPaths copy];
    void (^completion)(NSSet<NSString *> *) = _completion;
    _deleteTotal = 0;
    _deleteRemoved = 0;
    _deleteOutcomes = nil;
    _removedPaths = nil;
    _completion = nil;
    if (completion) completion(removed);
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    UIViewController *presenter = _presenter;
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

@end
