#import "WQMImportSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMTheme.h"
#import "WQAppsSupport.h"

@interface WQMImportSheet () <UIAdaptivePresentationControllerDelegate>
@end

@implementation WQMImportSheet {
    NSURL *_url;
    NSString *_subtitle;
    void (^_completion)(WQMBackupRecord *);
    WQMBackupRecord *_imported;
    BOOL _working;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (void)importPackageAtURL:(NSURL *)url from:(UIViewController *)host completion:(void (^)(WQMBackupRecord *))completion
{
    WQMImportSheet *sheet = [[WQMImportSheet alloc] initWithNibName:nil bundle:nil];
    sheet->_url = url;
    sheet->_completion = [completion copy];
    sheet.presentationController.delegate = sheet;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    unsigned long long bytes = WQMAppsSupportTreeSize(url.path);
    if (scoped) [url stopAccessingSecurityScopedResource];
    sheet->_subtitle = bytes ? [NSString stringWithFormat:@"%@ · %@", url.lastPathComponent, WQMFormatBytes(bytes)] : url.lastPathComponent;
    [host presentViewController:sheet animated:YES completion:nil];
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    _subtitle = [NSString stringWithFormat:@"示例App_20261209-215100.wqbackup · %@", WQMFormatBytes(812ULL * 1000 * 1000)];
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
    [self closeWithAlertTitle:nil message:nil];
}

/// Closes, then tells the caller and shows the alert: an alert presented while
/// this sheet is still going away would be presented from the sheet itself.
- (void)closeWithAlertTitle:(NSString *)title message:(NSString *)message
{
    if (_working) return;
    void (^completion)(WQMBackupRecord *) = _completion;
    _completion = nil;
    WQMBackupRecord *imported = _imported;
    [self dismissViewControllerAnimated:YES completion:^{
        if (completion) completion(imported);
        if (title) [WQMAlertPresenter presentAlertWithTitle:title message:message];
    }];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    void (^completion)(WQMBackupRecord *) = _completion;
    _completion = nil;
    if (completion) completion(_imported);
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"IMPORT_PROGRESS_TITLE", @"正在导入") subtitle:_subtitle closable:NO];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    UILabel *line = WQMFlowLabel(WQML(@"IMPORT_CHECKING_START", @"校验全部内容…"),
                                 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, line]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    UILabel *note = WQMFlowLabel(WQML(@"IMPORT_SAFE", @"全部校验通过才存入备份列表；中途失败不留下任何东西。"),
                                 12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *page = [self column:@[header, row, note]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"import.running";
    [self showPage:page];
}

- (void)run
{
    if (_working) return;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [self closeWithAlertTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                          message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _working = YES;
    self.modalInPresentation = YES;
    __weak typeof(self) weakSelf = self;
    [[WQMBackupArchiveService new] importBackupAtURL:_url completion:^(WQMBackupRecord *backup, NSError *error) {
        [WQMLongOperationBanner.shared releaseQuietOperation];
        typeof(self) self = weakSelf;
        if (!self) return;
        self->_working = NO;
        self.modalInPresentation = NO;
        if (!backup) {
            [self closeWithAlertTitle:WQML(@"IMPORT_FAILED_TITLE", @"导入失败") message:error.localizedDescription];
            return;
        }
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        self->_imported = backup;
        [self closeTapped];
    }];
}

@end
