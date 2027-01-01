#import "WQMFileExport.h"
#import "WQAccess.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"

@interface WQMFileExport () <UIDocumentPickerDelegate>
@property (nonatomic, copy) NSString *stagedRoot;
@property (nonatomic) NSUInteger stagedCount;
@property (nonatomic, copy, nullable) void (^completion)(BOOL exported, NSUInteger count);
@end

@implementation WQMFileExport

// One export at a time: the banner already refuses a second long
// operation, and this keeps the picker delegate alive until it answers.
static WQMFileExport *WQMActiveFileExport;

+ (void)exportPath:(NSString *)path
              from:(UIViewController *)presenter
        completion:(void (^)(BOOL exported, NSUInteger count))completion
{
    if (!path.length || !presenter) {
        if (completion) completion(NO, 0);
        return;
    }
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"LENS_EXPORT", @"导出")
                                                  status:nil
                                           cancelHandler:nil]) {
        if (completion) completion(NO, 0);
        return;
    }
    WQMFileExport *exporter = [WQMFileExport new];
    exporter.completion = completion;
    WQMActiveFileExport = exporter;
    __weak UIViewController *weakPresenter = presenter;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                          [@"WQMFileExport-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSFileManager *fm = NSFileManager.defaultManager;
        NSMutableArray<NSURL *> *urls = [NSMutableArray new];
        NSString *name = path.lastPathComponent;
        if (name.length &&
            [fm createDirectoryAtPath:root withIntermediateDirectories:YES
                           attributes:nil error:NULL]) {
            NSString *target = [root stringByAppendingPathComponent:name];
            NSString *error = nil;
            // Borrow the source folder's grant before reading: without it
            // the file may not even be visible, and wq_copy_entry's own
            // grant retry starts by looking the file up, so it cannot
            // recover on its own (the same trap paste had).
            NSString *parent = path.stringByDeletingLastPathComponent;
            BOOL parentBorrowed = wq_grant_acquire(parent);
            BOOL sourceBorrowed = wq_grant_acquire(path);
            BOOL copied = parentBorrowed && sourceBorrowed &&
                wq_copy_entry(path, target, &error);
            if (sourceBorrowed) wq_grant_release(path);
            if (parentBorrowed) wq_grant_release(parent);
            if (copied) {
                [urls addObject:[NSURL fileURLWithPath:target]];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            UIViewController *host = weakPresenter;
            if (!urls.count || !host.view.window) {
                [fm removeItemAtPath:root error:nil];
                if (!urls.count && host.view.window) {
                    UIAlertController *alert = [UIAlertController
                        alertControllerWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                         message:WQML(@"EXPORT_FAILED_MESSAGE",
                                                      @"没有文件成功导出，请刷新文件列表后重试。")
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                              style:UIAlertActionStyleCancel
                                                            handler:nil]];
                    [host presentViewController:alert animated:YES completion:nil];
                }
                [exporter finishExported:NO count:0];
                return;
            }
            exporter.stagedRoot = root;
            exporter.stagedCount = urls.count;
            UIDocumentPickerViewController *picker =
                [[UIDocumentPickerViewController alloc] initForExportingURLs:urls asCopy:YES];
            picker.delegate = exporter;
            [host presentViewController:picker animated:YES completion:nil];
        });
    });
}

- (void)finishExported:(BOOL)exported count:(NSUInteger)count
{
    if (_stagedRoot.length) {
        [NSFileManager.defaultManager removeItemAtPath:_stagedRoot error:nil];
        _stagedRoot = nil;
    }
    void (^completion)(BOOL, NSUInteger) = _completion;
    _completion = nil;
    if (WQMActiveFileExport == self) WQMActiveFileExport = nil;
    if (completion) completion(exported, count);
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    [self finishExported:urls.count > 0 count:_stagedCount];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    [self finishExported:NO count:_stagedCount];
}

@end
