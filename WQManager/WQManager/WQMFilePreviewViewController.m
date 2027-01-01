//
//  WQMFilePreviewViewController.m
//  WQManager
//

#import "WQMFilePreviewViewController.h"
#import "WQMStructuredViewController.h"
#import "WQMStructuredFile.h"
#import "WQMFilePreviewModel.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQMFileExport.h"
#import "WQMExtraTools.h"
#import "WQAccess.h"
#import <QuickLook/QuickLook.h>

static const NSUInteger kWQMPreviewTextBytes = 64 * 1024;
static const NSUInteger kWQMPreviewHexBytes = 4096;

/// System preview (QuickLook) over a temporary copy: the grant that
/// makes another container readable does not carry into the system
/// preview process, so the file is copied into our own temporary
/// directory first and the copy is deleted when the preview leaves.
@interface WQMQuickLookViewController : QLPreviewController <QLPreviewControllerDataSource>
@property (nonatomic, copy) NSURL *previewURL;
@property (nonatomic, copy) NSString *temporaryDirectory;
@end

@implementation WQMQuickLookViewController
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)controller { return 1; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)controller previewItemAtIndex:(NSInteger)index { return self.previewURL; }
- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if ((self.isMovingFromParentViewController || self.isBeingDismissed) && self.temporaryDirectory) {
        [NSFileManager.defaultManager removeItemAtPath:self.temporaryDirectory error:NULL];
        self.temporaryDirectory = nil;
    }
}
@end

@interface WQMFilePreviewViewController ()

@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *displayName;

@end

@implementation WQMFilePreviewViewController {
    NSUInteger _previewGeneration;
    BOOL _grantBorrowed;
    BOOL _sourceGrantBorrowed;
}

- (instancetype)initWithFilePath:(NSString *)path name:(NSString *)name
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _filePath = [path copy];
        _displayName = name.length ? [name copy] : path.lastPathComponent;
        self.title = _displayName;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.canvasColor;

    UIBarButtonItem *share = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                                             style:UIBarButtonItemStylePlain
                                                            target:self
                                                            action:@selector(exportFile:)];
    share.accessibilityLabel = WQML(@"LENS_EXPORT", @"导出");
    self.navigationItem.rightBarButtonItem = share;

    // Borrow access for the whole preview through the normal grant flow:
    // worse_query first, then the restricted Facet fallback when supported.
    // Held until the page is popped, media playback included.
    _grantBorrowed = wq_grant_acquire(self.filePath.stringByDeletingLastPathComponent);
    _sourceGrantBorrowed = _grantBorrowed && wq_grant_acquire(self.filePath);
    if (!_sourceGrantBorrowed) {
        [self showMessage:WQML(@"PREVIEW_UNREADABLE", @"无法读取这个文件") symbol:@"exclamationmark.triangle"];
        return;
    }

    if (![[NSFileManager defaultManager] isReadableFileAtPath:self.filePath]) {
        [self showMessage:WQML(@"PREVIEW_UNREADABLE", @"无法读取这个文件") symbol:@"exclamationmark.triangle"];
        return;
    }

    // Plists open straight in the editor (tap = edit, save writes back);
    // databases keep the read-only structured inspector.
    if ([WQMStructuredFile kindForPath:self.filePath] == WQMStructuredKindPropertyList) {
        WQMPlistEditorViewController *editor =
            [[WQMPlistEditorViewController alloc] initWithPath:self.filePath];
        [self addChildViewController:editor];
        editor.view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:editor.view];
        [NSLayoutConstraint activateConstraints:@[
            [editor.view.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
            [editor.view.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
            [editor.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [editor.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        ]];
        [editor didMoveToParentViewController:self];
        self.navigationItem.rightBarButtonItem = nil;
        return;
    }
    if ([WQMStructuredFile kindForPath:self.filePath] != WQMStructuredKindUnknown) {
        WQMStructuredViewController *inspector = [[WQMStructuredViewController alloc] initWithPath:self.filePath];
        [self addChildViewController:inspector];
        inspector.view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:inspector.view];
        [NSLayoutConstraint activateConstraints:@[
            [inspector.view.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
            [inspector.view.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
            [inspector.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [inspector.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        ]];
        [inspector didMoveToParentViewController:self];
        self.navigationItem.rightBarButtonItem = nil;
        return;
    }
    WQMFilePreviewKind kind = [WQMFilePreviewModel kindForPath:self.filePath];
    switch (kind) {
        case WQMFilePreviewKindImage:
        case WQMFilePreviewKindVideo:
        case WQMFilePreviewKindAudio:
        case WQMFilePreviewKindPDF:
            [self loadQuickLook];
            break;
        case WQMFilePreviewKindText: {
            // No edit entry at all for a read-only file. The check borrows
            // the same grant a save would, off the main thread; the entry
            // appears only once the file is known writable.
            NSString *path = self.filePath;
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                BOOL readOnly = [WQMExtraTools isReadOnlyPath:path];
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) self = weakSelf;
                    if (!self || readOnly) return;
                    UIBarButtonItem *edit = [[UIBarButtonItem alloc]
                        initWithTitle:WQML(@"EDITOR_EDIT", @"编辑")
                                style:UIBarButtonItemStylePlain target:self
                               action:@selector(editTextTapped)];
                    self.navigationItem.rightBarButtonItems = @[share, edit];
                });
            });
            [self loadText];
            break;
        }
        case WQMFilePreviewKindUnknown:
        default:
            [self loadHex];
            break;
    }
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) {
        _previewGeneration++;
        if (_grantBorrowed) {
            _grantBorrowed = NO;
            wq_grant_release(self.filePath.stringByDeletingLastPathComponent);
        }
        if (_sourceGrantBorrowed) {
            _sourceGrantBorrowed = NO;
            wq_grant_release(self.filePath);
        }
    }
}

- (void)dealloc
{
    if (_grantBorrowed)
        wq_grant_release(self.filePath.stringByDeletingLastPathComponent);
    if (_sourceGrantBorrowed)
        wq_grant_release(self.filePath);
}
- (void)loadHeadWithLimit:(NSUInteger)limit completion:(void (^)(NSData *))completion
{
    NSUInteger generation = ++_previewGeneration;
    NSString *path = self.filePath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *head = [WQMFilePreviewModel headOfFile:path maxBytes:limit];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self && generation == self->_previewGeneration) completion(head);
        });
    });
}

#pragma mark - Export

- (void)editTextTapped
{
    WQMTextEditorViewController *editor =
        [[WQMTextEditorViewController alloc] initWithPath:self.filePath];
    [self.navigationController pushViewController:editor animated:YES];
}

- (void)exportFile:(__unused UIBarButtonItem *)sender
{
    // Export to Files, not the share sheet: the file lives in another
    // app's container, which the share sheet cannot read.
    [WQMFileExport exportPath:self.filePath from:self completion:nil];
}

#pragma mark - Text

- (void)loadText
{
    NSUInteger generation = ++_previewGeneration;
    NSString *path = self.filePath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *head = [WQMFilePreviewModel headOfFile:path maxBytes:kWQMPreviewTextBytes + 1];
        BOOL truncated = head.length > kWQMPreviewTextBytes;
        NSData *bounded = truncated ? [head subdataWithRange:NSMakeRange(0, kWQMPreviewTextBytes)] : head;
        NSString *pretty = !truncated && [WQMFilePreviewModel isJSONPath:path] ? [WQMFilePreviewModel prettyJSONForData:bounded maxBytes:kWQMPreviewTextBytes] : nil;
        NSString *text = pretty ?: [WQMFilePreviewModel textForData:bounded maxBytes:kWQMPreviewTextBytes truncated:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self && generation == self->_previewGeneration) [self displayText:head text:text truncated:truncated];
        });
    });
}
- (void)displayText:(NSData *)head text:(NSString *)text truncated:(BOOL)truncated
{
    if (!head.length) {
        [self showMessage:WQML(@"PREVIEW_EMPTY", @"文件是空的") symbol:@"doc"];
        return;
    }

    UITextView *textView = [self makeTextView];
    textView.text = text ?: @"";
    [self.view addSubview:textView];
    [self pinTextView:textView includeBottom:!truncated];

    if (truncated) {
        UILabel *footer = [self makeFooter];
        footer.text = [NSString stringWithFormat:WQML(@"PREVIEW_TRUNCATED", @"只显示前 %@，完整内容请导出查看"),
                       WQMFormatBytes(kWQMPreviewTextBytes)];
        [self.view addSubview:footer];
        [NSLayoutConstraint activateConstraints:@[
            [footer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
            [footer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
            [footer.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],
            [textView.bottomAnchor constraintEqualToAnchor:footer.topAnchor constant:-6],
        ]];
    }
}

#pragma mark - Hex

- (void)loadHex
{
    [self loadHeadWithLimit:kWQMPreviewHexBytes completion:^(NSData *head) { [self displayHex:head]; }];
}
- (void)displayHex:(NSData *)head
{
    if (!head.length) {
        [self showMessage:WQML(@"PREVIEW_EMPTY", @"文件是空的") symbol:@"doc"];
        return;
    }

    UITextView *textView = [self makeTextView];
    textView.text = [WQMFilePreviewModel hexDumpForData:head maxBytes:kWQMPreviewHexBytes];
    [self.view addSubview:textView];
    [self pinTextView:textView includeBottom:NO];

    UILabel *footer = [self makeFooter];
    footer.text = WQML(@"PREVIEW_HEX_NOTE", @"二进制文件，只显示开头 4 KB");
    [self.view addSubview:footer];
    [NSLayoutConstraint activateConstraints:@[
        [footer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
        [footer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
        [footer.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],
        [textView.bottomAnchor constraintEqualToAnchor:footer.topAnchor constant:-6],
    ]];
}

#pragma mark - QuickLook

- (void)loadQuickLook
{
    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [spinner startAnimating];
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = WQML(@"PREVIEW_PREPARING", @"正在准备预览…");
    label.textColor = WQMTheme.textSecondaryColor;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    [self.view addSubview:spinner];
    [self.view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:spinner.bottomAnchor constant:12],
        [label.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];

    NSUInteger generation = ++_previewGeneration;
    NSString *path = self.filePath;
    NSString *name = [self.displayName stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if (!name.length) name = path.lastPathComponent;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *directory = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[@"WQMPreview-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSString *copyPath = [directory stringByAppendingPathComponent:name];
        NSError *error = nil;
        BOOL ok = [NSFileManager.defaultManager createDirectoryAtPath:directory
            withIntermediateDirectories:YES attributes:nil error:&error] &&
            [NSFileManager.defaultManager copyItemAtPath:path toPath:copyPath error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_previewGeneration) {
                [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
                return;
            }
            [spinner stopAnimating];
            [spinner removeFromSuperview];
            [label removeFromSuperview];
            if (!ok) {
                [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
                [self showMessage:WQML(@"PREVIEW_UNREADABLE", @"无法读取这个文件") symbol:@"exclamationmark.triangle"];
                return;
            }
            WQMQuickLookViewController *preview = [WQMQuickLookViewController new];
            preview.previewURL = [NSURL fileURLWithPath:copyPath];
            preview.temporaryDirectory = directory;
            preview.dataSource = preview;
            preview.title = self.displayName;
            UINavigationController *nav = self.navigationController;
            if (nav && nav.viewControllers.lastObject == self) {
                NSMutableArray *stack = [nav.viewControllers mutableCopy];
                stack[stack.count - 1] = preview;
                [nav setViewControllers:stack animated:NO];
            } else {
                [self presentViewController:preview animated:YES completion:nil];
            }
        });
    });
}

#pragma mark - Helpers

- (UITextView *)makeTextView
{
    UITextView *textView = [UITextView new];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.adjustsFontForContentSizeCategory = YES;
    textView.editable = NO;
    textView.selectable = YES;
    textView.backgroundColor = WQMTheme.canvasColor;
    textView.textColor = WQMTheme.textPrimaryColor;
    textView.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular]];
    textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    textView.alwaysBounceVertical = YES;
    textView.accessibilityIdentifier = @"preview.text";
    return textView;
}

- (void)pinTextView:(UITextView *)textView includeBottom:(BOOL)includeBottom
{
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];
    if (includeBottom) [textView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor].active = YES;
}

- (UILabel *)makeFooter
{
    UILabel *footer = [UILabel new];
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    footer.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
    footer.textColor = WQMTheme.textSecondaryColor;
    footer.textAlignment = NSTextAlignmentCenter;
    footer.numberOfLines = 2;
    return footer;
}

- (void)showMessage:(NSString *)message symbol:(NSString *)symbol
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = message;
    label.textColor = WQMTheme.textSecondaryColor;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;

    [self.view addSubview:icon];
    [self.view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-24],
        [icon.widthAnchor constraintEqualToConstant:36],
        [icon.heightAnchor constraintEqualToConstant:36],
        [label.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:12],
        [label.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:32],
        [label.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-32],
    ]];
}

@end
