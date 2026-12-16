#import "WQMExportSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"

/// The system share sheet for a prepared package; the package goes when sharing ends.
static void WQMShareExport(NSURL *url, UIViewController *host, UIView *sourceView)
{
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    UIView *anchor = sourceView ?: host.view;
    share.popoverPresentationController.sourceView = anchor;
    share.popoverPresentationController.sourceRect = anchor.bounds;
    share.completionWithItemsHandler = ^(UIActivityType __unused type, BOOL __unused completed,
                                         NSArray *__unused items, NSError *__unused activityError) {
        [NSFileManager.defaultManager removeItemAtURL:url.URLByDeletingLastPathComponent error:nil];
    };
    [WQMAlertPresenter presentViewController:share animated:YES completion:nil];
}

@implementation WQMExportSheet {
    WQMBackupRecord *_backup;
    __weak UIViewController *_host;
    __weak UIView *_sourceView;
    BOOL _running;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (void)exportBackup:(WQMBackupRecord *)backup from:(UIViewController *)host sourceView:(UIView *)sourceView
{
    if (!backup || !host) return;
    WQMExportSheet *sheet = [[WQMExportSheet alloc] initWithNibName:nil bundle:nil];
    sheet->_backup = backup;
    sheet->_host = host;
    sheet->_sourceView = sourceView;
    [host presentViewController:sheet animated:YES completion:nil];
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    return self;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self showRunning];
#if DEBUG
    if (_debugPage) return;
#endif
    [self run];
}

- (void)closeTapped
{
    if (_running) return;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)subtitle
{
#if DEBUG
    if (_debugPage) return [NSString stringWithFormat:@"%@ · %@", @"示例 App", WQMFormatBytes(812ULL * 1000 * 1000)];
#endif
    NSString *name = _backup.displayName.length ? _backup.displayName : _backup.bundleIdentifier;
    return _backup.totalBytes ? [NSString stringWithFormat:@"%@ · %@", name, WQMFormatBytes(_backup.totalBytes)] : name;
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"EXPORT_SHEET_RUNNING", @"正在导出") subtitle:self.subtitle closable:NO];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    UILabel *line = WQMFlowLabel(WQML(@"EXPORT_RUNNING", @"校验内容并生成导出文件…"),
                                 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, line]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    UIStackView *page = [self column:@[header, row]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"export.running";
    [self showPage:page];
}

- (void)run
{
    if (_running) return;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        __weak typeof(self) weakSelf = self;
        [self dismissViewControllerAnimated:YES completion:^{
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                             message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
            (void)weakSelf;
        }];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    __weak typeof(self) weakSelf = self;
    [[WQMBackupArchiveService new] prepareExportForBackup:_backup completion:^(NSURL *url, NSError *error) {
        [WQMLongOperationBanner.shared releaseQuietOperation];
        [weakSelf finishWithURL:url error:error.localizedDescription];
    }];
}

- (void)finishWithURL:(NSURL *)url error:(NSString *)message
{
    _running = NO;
    self.modalInPresentation = NO;
    UIViewController *host = _host;
    UIView *sourceView = _sourceView;
    [self dismissViewControllerAnimated:YES completion:^{
        if (!url) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                             message:message ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败")];
            return;
        }
        if (!host.viewIfLoaded.window) {
            [NSFileManager.defaultManager removeItemAtURL:url.URLByDeletingLastPathComponent error:nil];
            return;
        }
        WQMShareExport(url, host, sourceView);
    }];
}

@end
