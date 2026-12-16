#import "WQMMigrationReceiveViewController.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMMigrationCardReader.h"
#import "WQMMigrationTransfer.h"
#import "WQMTheme.h"
#import <AVFoundation/AVFoundation.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/// A screenshot or photo of the sender screen is a few megabytes at most; anything far
/// beyond that is not a transfer code and would only waste memory on a phone.
static const unsigned long long WQMMigrationPhotoLimit = 40ULL * 1024 * 1024;

@interface WQMMigrationScanner : UIViewController <AVCaptureMetadataOutputObjectsDelegate>
@property (nonatomic, copy) void (^resolved)(NSString *_Nullable code, BOOL unavailable);
@end

@implementation WQMMigrationScanner {
    AVCaptureSession *_capture;
    AVCaptureVideoPreviewLayer *_preview;
    dispatch_queue_t _worker;
    BOOL _finished;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"MIGRATION_SCAN", @"扫描迁移码");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"CANCEL", @"取消") style:UIBarButtonItemStylePlain target:self action:@selector(closeScanner)];
    self.view.backgroundColor = UIColor.blackColor;
    _worker = dispatch_queue_create("mumu.wqmanager.migration.camera", DISPATCH_QUEUE_SERIAL);
    __weak typeof(self) weakSelf = self;
    dispatch_async(_worker, ^{
        AVCaptureDevice *camera = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        AVCaptureDeviceInput *input = camera ? [AVCaptureDeviceInput deviceInputWithDevice:camera error:nil] : nil;
        AVCaptureSession *capture = [AVCaptureSession new];
        AVCaptureMetadataOutput *output = [AVCaptureMetadataOutput new];
        if (!input || ![capture canAddInput:input] || ![capture canAddOutput:output]) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finish:nil unavailable:YES]; });
            return;
        }
        [capture addInput:input];
        [capture addOutput:output];
        if (![output.availableMetadataObjectTypes containsObject:AVMetadataObjectTypeQRCode]) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finish:nil unavailable:YES]; });
            return;
        }
        [output setMetadataObjectsDelegate:weakSelf queue:dispatch_get_main_queue()];
        output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf showCamera:capture]; });
    });
}

- (void)showCamera:(AVCaptureSession *)capture
{
    if (_finished || self.isBeingDismissed || self.navigationController.isBeingDismissed) return;
    _capture = capture;
    _preview = [AVCaptureVideoPreviewLayer layerWithSession:capture];
    _preview.videoGravity = AVLayerVideoGravityResizeAspectFill;
    _preview.frame = self.view.bounds;
    [self.view.layer addSublayer:_preview];
    dispatch_async(_worker, ^{ [capture startRunning]; });
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    _preview.frame = self.view.bounds;
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    AVCaptureSession *capture = _capture;
    if (capture) dispatch_async(_worker, ^{ [capture stopRunning]; });
    _capture = nil;
}

- (void)closeScanner
{
    [self finish:nil unavailable:NO];
}

- (void)finish:(NSString *)code unavailable:(BOOL)unavailable
{
    if (_finished) return;
    _finished = YES;
    void (^handler)(NSString *, BOOL) = self.resolved;
    [self dismissViewControllerAnimated:YES completion:^{ if (handler) handler(code, unavailable); }];
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject *> *)objects
       fromConnection:(AVCaptureConnection *)connection
{
    for (AVMetadataMachineReadableCodeObject *item in objects) {
        if (![item isKindOfClass:AVMetadataMachineReadableCodeObject.class] || ![item.stringValue hasPrefix:@"wqmanager://receive?"]) continue;
        [self finish:item.stringValue unavailable:NO];
        return;
    }
}

@end

@interface WQMMigrationReceiveViewController () <PHPickerViewControllerDelegate>
@end

@implementation WQMMigrationReceiveViewController {
    void (^_imported)(WQMMigrationReceiveViewController *, WQMBackupRecord *);
    WQMMigrationTransfer *_transfer;
    NSString *_status;
    NSString *_detail;
    CGFloat _fraction;
    BOOL _importing;
    NSString *_initialCode;
    BOOL _offeredInitialCode;
    BOOL _reading;
    NSInteger _readingGeneration;
}

- (instancetype)initWithImportedBackup:(void (^)(WQMMigrationReceiveViewController *, WQMBackupRecord *))imported
{
    return [self initWithImportedBackup:imported initialCode:nil];
}

- (instancetype)initWithImportedBackup:(void (^)(WQMMigrationReceiveViewController *, WQMBackupRecord *))imported
                          initialCode:(NSString *)code
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _imported = [imported copy];
        _initialCode = [code copy];
        self.hidesBottomBarWhenPushed = YES;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"MIGRATION_RECEIVE", @"接收备份");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQML(@"DONE", @"完成")
        style:UIBarButtonItemStylePlain target:self action:@selector(closeReceiver)];
    self.tableView.accessibilityIdentifier = @"migration.receive";
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didEnterBackground:)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_transfer cancel];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (_offeredInitialCode || !_initialCode.length) return;
    _offeredInitialCode = YES;
    if (_transfer || self.presentedViewController) return;
    [self confirmCode:_initialCode];
}

- (void)closeReceiver
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didEnterBackground:(NSNotification *)notification
{
    [_transfer cancel];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController || self.navigationController.isBeingDismissed ||
        self.navigationController.topViewController != self) {
        [_transfer cancel];
        [self abandonPhotoRead];
    }
}

/// Leaving the page abandons a read that is still decoding: its result would land on a
/// screen the user has already walked away from, and returning to a spinning row would
/// look like the page is stuck until the watchdog fires.
- (void)abandonPhotoRead
{
    if (!_reading) return;
    _reading = NO;
    _readingGeneration++;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (_transfer) return _importing ? 1 : 2;
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return _transfer ? nil : WQML(@"MIGRATION_RECEIVE_HINT", @"两台设备连接同一个 Wi‑Fi。请在旧设备的备份菜单选择「Wi‑Fi 迁移」。");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.imageProperties.tintColor = WQMTheme.highlightColor;
    content.imageProperties.reservedLayoutSize = CGSizeMake(25, 25);
    NSString *icon = nil;
    if (_transfer && !indexPath.row) {
        content.text = _status;
        content.secondaryText = _detail;
        cell.accessibilityIdentifier = @"migration.status";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (_fraction >= 0) {
            UIProgressView *gauge = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
            gauge.frame = CGRectMake(0, 0, 74, 6);
            gauge.progressTintColor = WQMTheme.highlightColor;
            gauge.progress = (float)_fraction;
            gauge.accessibilityLabel = WQML(@"MIGRATION_RECEIVING", @"正在接收备份…");
            cell.accessoryView = gauge;
        } else {
            UIActivityIndicatorView *indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [indicator startAnimating];
            cell.accessoryView = indicator;
        }
    } else if (_transfer) {
        content.text = WQML(@"CANCEL", @"取消");
        icon = @"xmark.circle";
        cell.accessibilityIdentifier = @"migration.cancel";
    } else if (indexPath.row == 0) {
        content.text = WQML(@"MIGRATION_SCAN", @"扫描迁移码");
        content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        content.textProperties.color = WQMTheme.highlightColor;
        icon = @"qrcode.viewfinder";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.accessibilityIdentifier = @"migration.scan";
    } else if (indexPath.row == 1) {
        content.text = WQML(@"MIGRATION_PHOTO", @"从照片识别迁移码");
        content.secondaryText = WQML(@"MIGRATION_PHOTO_HINT", @"选择截图或照片，自动找出其中的迁移码。");
        icon = @"photo.on.rectangle.angled";
        content.imageProperties.tintColor = WQMTheme.textSecondaryColor;
        cell.accessoryType = _reading ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
        cell.accessibilityIdentifier = @"migration.photo";
        if (_reading) {
            UIActivityIndicatorView *indicator = [[UIActivityIndicatorView alloc]
                initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [indicator startAnimating];
            cell.accessoryView = indicator;
        }
    } else {
        content.text = WQML(@"MIGRATION_ENTER_CODE", @"粘贴迁移码");
        icon = @"document.on.clipboard";
        content.imageProperties.tintColor = WQMTheme.textSecondaryColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.accessibilityIdentifier = @"migration.enter";
    }
    if (icon) {
        content.image = [UIImage systemImageNamed:icon];
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_transfer) {
        if (indexPath.row) [_transfer cancel];
        return;
    }
    // While a photo is being read, another row would open a second alert on top of the
    // pending result, and the code that arrives later would have nowhere to go.
    if (_reading) return;
    if (indexPath.row == 2) [self enterCode];
    else if (indexPath.row == 1) [self choosePhoto];
    else [self scanCode];
}

- (void)scanCode
{
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) { [self openScanner]; return; }
    if (status != AVAuthorizationStatusNotDetermined) { [self showCameraUnavailable]; return; }
    __weak typeof(self) weakSelf = self;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (granted) [weakSelf openScanner];
            else [weakSelf showCameraUnavailable];
        });
    }];
}

- (void)openScanner
{
    if (!self.viewIfLoaded.window || self.presentedViewController) return;
    WQMMigrationScanner *scanner = [WQMMigrationScanner new];
    __weak typeof(self) weakSelf = self;
    scanner.resolved = ^(NSString *code, BOOL unavailable) {
        if (unavailable) [weakSelf showCameraUnavailable];
        else if (code) [weakSelf confirmCode:code];
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:scanner];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)showCameraUnavailable
{
    [self showError:WQML(@"MIGRATION_CAMERA_ERROR", @"相机不可用。可从「从照片识别迁移码」选一张截图，或复制迁移码后粘贴。")];
}

#pragma mark - Photo library

- (void)choosePhoto
{
    if (_reading || _transfer || self.presentedViewController || !self.viewIfLoaded.window) return;
    PHPickerConfiguration *configuration = [PHPickerConfiguration new];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    NSItemProvider *provider = results.firstObject.itemProvider;
    __weak typeof(self) weakSelf = self;
    // Read only after the picker is off screen, so the result alert has somewhere to land.
    [picker dismissViewControllerAnimated:YES completion:^{
        if (provider) [weakSelf beginReadingPhotoFromProvider:provider];
    }];
}

- (void)beginReadingPhotoFromProvider:(NSItemProvider *)provider
{
    if (_reading) return;
    // The page may have been popped while the picker was on screen, or while it was
    // dismissing; there is nothing to report into after that.
    if (!self.viewIfLoaded.window) return;
    _reading = YES;
    NSInteger generation = ++_readingGeneration;
    [self reloadPhotoRow];
    [self armPhotoWatchdogForGeneration:generation];
    __weak typeof(self) weakSelf = self;
    if (![provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        // Finish on the next runloop turn: this is reached from the picker's dismissal
        // completion, and an alert presented inside that block lands on a controller
        // whose transition has not settled yet.
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_readingGeneration) return;
            [self finishReadingPhotoWithCode:nil oversized:NO];
        });
        return;
    }
    [provider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier
        completionHandler:^(NSURL *url, NSError *error) {
            // The URL only lives for the duration of this block. Read the bytes into memory
            // here: a mapped read would fault on a file the provider deletes as soon as this
            // block returns.
            NSData *data = nil;
            NSNumber *size = nil;
            [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
            if (!size) {
                // A provider that hands over an item without a cached size would otherwise
                // slip past the limit and be read into memory in full before the byte count
                // is checked.
                NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
                size = attributes[NSFileSize];
            }
            if (!error && url && size.unsignedLongLongValue <= WQMMigrationPhotoLimit) {
                data = [NSData dataWithContentsOfURL:url options:0 error:nil];
            }
            // Some providers report no size; the byte count is the check that always exists.
            BOOL oversized = size.unsignedLongLongValue > WQMMigrationPhotoLimit || data.length > WQMMigrationPhotoLimit;
            if (oversized) data = nil;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSString *code = data.length ? [WQMMigrationCardReader codeInImageData:data] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) self = weakSelf;
                    if (!self || generation != self->_readingGeneration) return;
                    [self finishReadingPhotoWithCode:code oversized:oversized];
                });
            });
        }];
}

/// A picker result occasionally never calls back (iCloud item that cannot be downloaded).
/// Without this the row spins forever and the page cannot be used again.
- (void)armPhotoWatchdogForGeneration:(NSInteger)generation
{
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_reading || generation != self->_readingGeneration) return;
        [self finishReadingPhotoWithCode:nil oversized:NO];
    });
}

- (void)finishReadingPhotoWithCode:(NSString *)code oversized:(BOOL)oversized
{
    _reading = NO;
    // Whatever was still in flight for this read is now stale: a second completion (the
    // watchdog racing a slow decode) must not stack a second alert on the first.
    _readingGeneration++;
    // The page can close while the decode runs; nothing may present after that.
    if (!self.viewIfLoaded.window) return;
    [self reloadPhotoRow];
    if (code) { [self confirmCode:code]; return; }
    [self showError:oversized
        ? WQML(@"MIGRATION_PHOTO_TOO_LARGE", @"这张照片太大，无法读取。请改选截图，或复制迁移码后粘贴。")
        : WQML(@"MIGRATION_PHOTO_ERROR", @"这张照片里没有找到有效的迁移码。请选一张能看清二维码的截图，或复制迁移码后粘贴。")];
}

/// A transfer, or leaving the page, shrinks the table to two rows or removes it entirely;
/// reloading a row that no longer exists would trap.
- (void)reloadPhotoRow
{
    NSIndexPath *row = [NSIndexPath indexPathForRow:1 inSection:0];
    if (_transfer || self.tableView.window == nil) return;
    if ([self.tableView numberOfRowsInSection:row.section] > row.row) {
        [self.tableView reloadRowsAtIndexPaths:@[row] withRowAnimation:UITableViewRowAnimationNone];
    }
}

- (void)enterCode
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"MIGRATION_ENTER_CODE", @"粘贴迁移码")
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = UIKeyboardTypeURL;
        field.accessibilityIdentifier = @"migration.code";
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"MIGRATION_CONTINUE", @"继续") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { [self confirmCode:weakAlert.textFields.firstObject.text]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmCode:(NSString *)text
{
    WQMMigrationCode *code = [WQMMigrationCode parse:text ?: @""];
    if (!code && [WQMMigrationCode isLegacyCode:text ?: @""]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"MIGRATION_LEGACY_TITLE", @"发送的手机需要更新")
            message:WQML(@"MIGRATION_LEGACY_BODY", @"这个迁移码来自旧版本的 WQManager。请更新发送的手机后重新生成迁移码。")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (!code) { [self showError:WQML(@"MIGRATION_CODE_ERROR", @"迁移码无效。请从旧设备重新扫描或复制。")]; return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"MIGRATION_CONFIRM", @"接收这份备份？")
        message:[NSString stringWithFormat:WQML(@"MIGRATION_CONFIRM_BODY", @"发送设备 %@。接收后会校验备份并打开恢复预检。"), code.URL.host]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"MIGRATION_START", @"开始接收") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { [self startTransfer:code]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startTransfer:(WQMMigrationCode *)code
{
    if (_transfer) return;
    _status = WQML(@"MIGRATION_RECEIVING", @"正在接收备份…");
    _detail = nil;
    _fraction = -1;
    _transfer = [WQMMigrationTransfer new];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    __block NSTimeInterval lastUpdate = 0;
    [_transfer receiveCode:code progress:^(int64_t received, int64_t total) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - lastUpdate < 0.25 && received != total) return;
        lastUpdate = now;
        self->_fraction = total > 0 ? MIN(1.0, (CGFloat)received / (CGFloat)total) : -1;
        self->_detail = total > 0 ? [NSString stringWithFormat:@"%@ / %@", WQMFormatBytes((uint64_t)received), WQMFormatBytes((uint64_t)total)] :
            WQMFormatBytes((uint64_t)received);
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
    } verifying:^{
        [weakSelf setStatus:WQML(@"MIGRATION_UNPACKING", @"正在核对下载的内容…") importing:NO];
    } importing:^{
        [weakSelf setStatus:WQML(@"MIGRATION_SAVING", @"正在校验全部内容并存入备份列表…") importing:YES];
    } completion:^(WQMBackupRecord *backup, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_transfer = nil;
        self->_importing = NO;
        self.navigationController.modalInPresentation = NO;
        self.navigationItem.rightBarButtonItem.enabled = YES;
        [self.tableView reloadData];
        if (!self.viewIfLoaded.window || self.navigationController.topViewController != self) return;
        if (backup && self->_imported) self->_imported(self, backup);
        else if (error && !([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSUserCancelledError)) {
            [self showError:error.localizedDescription];
        }
    }];
}

- (void)setStatus:(NSString *)status importing:(BOOL)importing
{
    _status = status;
    _detail = nil;
    _fraction = -1;
    _importing = importing;
    self.navigationController.modalInPresentation = importing;
    self.navigationItem.rightBarButtonItem.enabled = !importing;
    [self.tableView reloadData];
}

- (void)showError:(NSString *)message
{
    if (!self.viewIfLoaded.window) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:self.title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
