#import "WQMWiFiShareViewController.h"
#import "WQMLanguageManager.h"
#import "WQMMigrationTransfer.h"
#import "WQMTheme.h"
#import "WQMWiFiShareSession.h"
#import <CoreImage/CoreImage.h>

@implementation WQMWiFiShareViewController {
    NSURL *_file;
    NSURL *_link;
    NSString *_migrationDigest;
    NSString *_migrationCode;
    NSString *_name;
    NSString *_size;
    NSString *_status;
    UIImage *_qr;
    WQMWiFiShareSession *_session;
    BOOL _copied;
    BOOL _keepsScreenAwake;
    // The screen is being recorded, mirrored or shared: the migration code
    // (which holds the download address) is not shown.
    BOOL _captured;
    UIView *_toast;
}

- (instancetype)initWithStagedFile:(NSURL *)file
{
    return [self initWithFile:file migrationDigest:nil];
}

- (instancetype)initWithStagedFile:(NSURL *)file migrationDigest:(NSString *)digest
{
    return [self initWithFile:file migrationDigest:digest];
}

- (instancetype)initWithFile:(NSURL *)file migrationDigest:(nullable NSString *)digest
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _file = file;
        _migrationDigest = [digest copy];
        _name = digest ? file.lastPathComponent.stringByDeletingPathExtension : file.lastPathComponent;
        if (digest) self.preferredContentSize = CGSizeMake(540, 700);
        NSNumber *size = nil;
        if ([file getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) _size = WQMFormatBytes(size.unsignedLongLongValue);
        self.hidesBottomBarWhenPushed = YES;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _migrationDigest ? WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") : WQML(@"WIFI_SHARE", @"Wi‑Fi 分享");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (_migrationDigest) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQML(@"DONE", @"完成")
            style:UIBarButtonItemStylePlain target:self action:@selector(closeMigration)];
    }
    self.tableView.accessibilityIdentifier = @"wifi.share";
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didEnterBackground:)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
    if (_migrationDigest) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didTakeScreenshot:)
                                                   name:UIApplicationUserDidTakeScreenshotNotification object:nil];
        __weak typeof(self) weakSelf = self;
        [self registerForTraitChanges:@[UITraitSceneCaptureState.class]
                          withHandler:^(__kindof id<UITraitEnvironment> environment, UITraitCollection *previous) {
            [weakSelf captureChanged];
        }];
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self captureChanged];
}

- (void)captureChanged
{
    BOOL captured = _migrationDigest && self.traitCollection.sceneCaptureState == UISceneCaptureStateActive;
#if DEBUG
    if (_migrationDigest && getenv("WQM_UI_FORCE_CAPTURED")) captured = YES;
#endif
    if (captured == _captured) return;
    _captured = captured;
    [self.tableView reloadData];
}

/// A screenshot cannot be prevented: the person is told what it holds.
- (void)didTakeScreenshot:(NSNotification *)notification
{
    if (!_link || !_migrationCode || !self.viewIfLoaded.window) return;
    [self showToast:WQML(@"MIGRATION_SCREENSHOT_TITLE", @"截图里有迁移码")
             detail:WQML(@"MIGRATION_SCREENSHOT_DETAIL", @"只用来给你的新手机识别，不要发给别人。")];
}

- (void)showToast:(NSString *)title detail:(NSString *)detail
{
    [_toast removeFromSuperview];
    UIView *toast = [UIView new];
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    toast.backgroundColor = UIColor.whiteColor;
    toast.layer.cornerRadius = 22;
    toast.layer.cornerCurve = kCACornerCurveContinuous;
    toast.layer.borderWidth = 0.5;
    toast.layer.borderColor = [UIColor.blackColor colorWithAlphaComponent:0.12].CGColor;
    toast.layer.shadowColor = UIColor.blackColor.CGColor;
    toast.layer.shadowOpacity = 0.14;
    toast.layer.shadowRadius = 10;
    toast.layer.shadowOffset = CGSizeMake(0, 3);
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.triangle.fill"]];
    mark.tintColor = UIColor.systemOrangeColor;
    [mark setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    titleLabel.textColor = UIColor.blackColor;
    titleLabel.numberOfLines = 0;
    UILabel *detailLabel = [UILabel new];
    detailLabel.text = detail;
    detailLabel.numberOfLines = 0;
    detailLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    detailLabel.textColor = UIColor.blackColor;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, detailLabel]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[mark, texts]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [toast addSubview:row];
    toast.accessibilityIdentifier = @"migration.screenshot";
    UIView *host = self.navigationController.view ?: self.view;
    [host addSubview:toast];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-14],
        [row.topAnchor constraintEqualToAnchor:toast.topAnchor constant:12],
        [row.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-12],
        [toast.leadingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.leadingAnchor constant:16],
        [toast.trailingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [toast.bottomAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.bottomAnchor constant:-84],
    ]];
    _toast = toast;
    toast.alpha = 0;
    toast.transform = CGAffineTransformMakeTranslation(0, 20);
    [UIView animateWithDuration:0.3 animations:^{ toast.alpha = 1; toast.transform = CGAffineTransformIdentity; }];
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeWarning];
    __weak UIView *weakToast = toast;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 animations:^{ weakToast.alpha = 0; } completion:^(BOOL finished) { [weakToast removeFromSuperview]; }];
    });
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (!_file || _session) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
        return;
    }
    _session = [[WQMWiFiShareSession alloc] initWithFile:_file];
    __weak typeof(self) weakSelf = self;
    [_session startWithUpdate:^(NSURL *link, NSString *message) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_session) return;
        if (link) {
            if (self->_migrationDigest) {
                self->_migrationCode = [WQMMigrationCode codeWithDownloadURL:link digest:self->_migrationDigest];
                if (!self->_migrationCode) {
                    [self endSession:WQML(@"MIGRATION_NETWORK_SCOPE", @"此网络地址不适合迁移，请切换到私有 Wi‑Fi 后重试。")];
                    return;
                }
            }
            if (!UIApplication.sharedApplication.idleTimerDisabled) {
                UIApplication.sharedApplication.idleTimerDisabled = YES;
                self->_keepsScreenAwake = YES;
            }
            self->_link = link;
            self->_qr = [self QRImageForText:self->_migrationCode ?: link.absoluteString];
            [self.tableView reloadData];
        } else {
            [self endSession:message];
        }
    }];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
}

- (void)closeMigration
{
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didEnterBackground:(NSNotification *)notification
{
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_session stop];
    if (_file) [NSFileManager.defaultManager removeItemAtURL:_file.URLByDeletingLastPathComponent error:NULL];
    if (_keepsScreenAwake) UIApplication.sharedApplication.idleTimerDisabled = NO;
}

- (void)endSession:(NSString *)message
{
    if (!_file && !_session) return;
    [_session stop];
    _session = nil;
    if (_keepsScreenAwake) {
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        _keepsScreenAwake = NO;
    }
    if (_file) [NSFileManager.defaultManager removeItemAtURL:_file.URLByDeletingLastPathComponent error:NULL];
    _file = nil;
    _link = nil;
    _migrationCode = nil;
    _qr = nil;
    _status = message;
    [self.tableView reloadData];
}

- (UIImage *)QRImageForText:(NSString *)text
{
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *code = filter.outputImage;
    if (!code) return nil;
    CIImage *scaled = [code imageByApplyingTransform:CGAffineTransformMakeScale(8, 8)];
    CGImageRef image = [[CIContext contextWithOptions:nil] createCGImage:scaled fromRect:scaled.extent];
    if (!image) return nil;
    UIImage *result = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    return result;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 1;
    if (_link) return _qr ? 3 : 2;
    return _session || _file ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == 1 && _migrationDigest && _link) {
        return WQML(@"MIGRATION_SCAN_INSTRUCTION", @"在新设备上打开「备份 → 导入备份 → 接收备份」，扫描此码。");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section != 1 || !_file) return nil;
    if (_migrationDigest) return WQML(@"MIGRATION_SEND_HINT", @"备份以明文传输，请在信任的网络使用，并只让接收的手机扫码。请保持本页打开，迁移码 15 分钟后失效。");
    return WQML(@"WIFI_INSTRUCTIONS", @"接收设备连接同一 Wi‑Fi 后，可扫码或在浏览器打开链接。链接 15 分钟后失效，离开本页也会停止分享。HTTP 明文传输，请在信任的网络使用。");
}

- (UITableViewCell *)QRCodeCell
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (_captured) {
        // Recorded or mirrored: the code holds the download address, so it is not shown.
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"record.circle"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular]]];
        mark.tintColor = UIColor.secondaryLabelColor;
        UILabel *why = [UILabel new];
        why.text = WQML(@"MIGRATION_QR_HIDDEN", @"正在录屏或投屏，二维码已隐藏。\n停止后会自动显示。");
        why.numberOfLines = 0;
        why.textAlignment = NSTextAlignmentCenter;
        why.font = [UIFont systemFontOfSize:13.5];
        why.textColor = UIColor.secondaryLabelColor;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[mark, why]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 10;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *paper = [UIView new];
        paper.translatesAutoresizingMaskIntoConstraints = NO;
        paper.backgroundColor = UIColor.tertiarySystemFillColor;
        paper.layer.cornerRadius = WQMTheme.smallRadius;
        [paper addSubview:stack];
        [cell.contentView addSubview:paper];
        [NSLayoutConstraint activateConstraints:@[
            [paper.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
            [paper.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:18],
            [paper.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-18],
            [paper.widthAnchor constraintEqualToConstant:184],
            [paper.heightAnchor constraintEqualToAnchor:paper.widthAnchor],
            [stack.leadingAnchor constraintEqualToAnchor:paper.leadingAnchor constant:14],
            [stack.trailingAnchor constraintEqualToAnchor:paper.trailingAnchor constant:-14],
            [stack.centerYAnchor constraintEqualToAnchor:paper.centerYAnchor],
        ]];
        cell.accessibilityIdentifier = @"migration.qr.hidden";
        return cell;
    }
    UIImageView *code = [[UIImageView alloc] initWithImage:_qr];
    code.translatesAutoresizingMaskIntoConstraints = NO;
    code.contentMode = UIViewContentModeScaleAspectFit;
    code.layer.magnificationFilter = kCAFilterNearest;
    code.layer.minificationFilter = kCAFilterNearest;
    UIView *paper = [UIView new];
    paper.translatesAutoresizingMaskIntoConstraints = NO;
    paper.backgroundColor = UIColor.whiteColor;
    paper.layer.cornerRadius = WQMTheme.smallRadius;
    [paper addSubview:code];
    [cell.contentView addSubview:paper];
    [NSLayoutConstraint activateConstraints:@[
        [paper.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
        [paper.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:18],
        [paper.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-18],
        [paper.widthAnchor constraintEqualToConstant:184],
        [paper.heightAnchor constraintEqualToAnchor:paper.widthAnchor],
        [code.leadingAnchor constraintEqualToAnchor:paper.leadingAnchor constant:18],
        [code.trailingAnchor constraintEqualToAnchor:paper.trailingAnchor constant:-18],
        [code.topAnchor constraintEqualToAnchor:paper.topAnchor constant:18],
        [code.bottomAnchor constraintEqualToAnchor:paper.bottomAnchor constant:-18],
    ]];
    code.isAccessibilityElement = YES;
    code.accessibilityLabel = _migrationDigest ? WQML(@"MIGRATION_QR", @"迁移二维码") : WQML(@"WIFI_QR", @"下载链接二维码");
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section == 1 && indexPath.row == 0 && _link && _qr) return [self QRCodeCell];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.imageProperties.tintColor = WQMTheme.highlightColor;
    content.imageProperties.reservedLayoutSize = CGSizeMake(25, 25);
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    content.secondaryTextProperties.lineBreakMode = NSLineBreakByCharWrapping;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.section == 0) {
        content.text = _name;
        content.secondaryText = _size;
        content.image = [UIImage systemImageNamed:_migrationDigest ? @"archivebox" : @"doc"];
        if (_migrationDigest) content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    } else if (_link && indexPath.row == (_qr ? 1 : 0)) {
        if (_migrationDigest) {
            content.text = _copied ? WQML(@"MIGRATION_COPIED", @"迁移码已复制") : WQML(@"MIGRATION_COPY", @"复制迁移码");
        } else {
            content.text = _copied ? WQML(@"WIFI_COPIED", @"链接已复制") : WQML(@"WIFI_COPY", @"复制下载链接");
            content.secondaryText = _link.absoluteString;
        }
        content.image = [UIImage systemImageNamed:_copied ? @"checkmark" : @"link"];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"wifi.share.copy";
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
    } else if (indexPath.row == 0 && !_link) {
        content.text = _status ?: WQML(@"WIFI_STARTING", @"正在启动 Wi‑Fi 分享…");
        content.image = [UIImage systemImageNamed:@"wifi"];
        cell.accessibilityIdentifier = @"wifi.share.status";
    } else {
        content.text = WQML(@"WIFI_STOP", @"停止分享");
        content.image = [UIImage systemImageNamed:@"stop.circle"];
        content.textProperties.color = _migrationDigest ? WQMTheme.textPrimaryColor : WQMTheme.dangerColor;
        content.imageProperties.tintColor = _migrationDigest ? WQMTheme.textSecondaryColor : WQMTheme.dangerColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"wifi.share.stop";
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    if (_link && indexPath.row == (_qr ? 1 : 0)) {
        [UIPasteboard.generalPasteboard setItems:@[@{@"public.utf8-plain-text": _migrationCode ?: _link.absoluteString}]
            options:@{UIPasteboardOptionLocalOnly: @YES,
                      UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:15 * 60]}];
        _copied = YES;
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    } else if (_file && indexPath.row > 0) {
        [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
    }
}

@end
