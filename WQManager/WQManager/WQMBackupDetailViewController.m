#import "WQMBackupDetailViewController.h"
#import "WQAccess.h"
#import "WQMAlertPresenter.h"
#import "WQMAppLocator.h"
#import "WQMAppModel.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
#import "WQMBackupTimelineView.h"
#import "WQMFileOperationMenu.h"
#import "WQMSpaceLensViewController.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMTheme.h"

typedef NS_ENUM(NSInteger, WQMDetailAppState) {
    WQMDetailAppStateLocating,
    WQMDetailAppStateFound,
    WQMDetailAppStateMissing,
};

#pragma mark - Page

@interface WQMBackupDetailViewController () <UIScrollViewDelegate>
@end

@implementation WQMBackupDetailViewController {
    WQMBackupRecord *_backup;
    NSArray<WQMBackupRecord *> *_versions;
    NSDate *_verifiedAt;
    NSDate *_failedAt;
    NSUInteger _reloadGeneration;
    WQMBackupActionsPresenter *_actions;
    WQMDetailAppState _appState;
    WQMAppModel *_app;
    WQScanCancellation *_locating;
    UIScrollView *_scroll;
    UIStackView *_content;
    UIView *_emptyTitleView;
    CGFloat _builtWidth;
}

- (instancetype)initWithBackup:(WQMBackupRecord *)backup versions:(NSArray<WQMBackupRecord *> *)versions
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _backup = backup;
        _versions = versions.count ? [versions copy] : @[backup];
        _appState = WQMDetailAppStateLocating;
    }
    return self;
}

- (void)dealloc
{
    [_locating cancel];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"BACKUP_DETAILS_TITLE", @"备份详情");
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.view.accessibilityIdentifier = @"backup.detail";
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // The time is in the card; the bar shows the title only once the card scrolls away.
    _emptyTitleView = [UIView new];
    item.titleView = _emptyTitleView;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;
    __weak typeof(self) weakSelf = self;
    UIAction *copy = [UIAction actionWithTitle:WQML(@"COPY_PATH", @"复制路径") image:[UIImage systemImageNamed:@"doc.on.doc"]
                                    identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        UIPasteboard.generalPasteboard.string = self->_backup.path;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
    }];
    // Copy the whole backup directory into the shared pasteboard, read from
    // the current record when the menu opens. No cut or rename: the backup
    // store owns this directory.
    UIDeferredMenuElement *copyBackup = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        __strong typeof(weakSelf) self = weakSelf;
        NSString *path = self->_backup.path;
        if (!self || !path.length) { completion(@[]); return; }
        completion([WQMFileOperationMenu actionsForPaths:@[path]
                                                allowCut:NO
                                             allowRename:NO
                                                noAccess:NO
                                               presenter:self
                                                 refresh:nil]);
    }];
    UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis"]
                                                              menu:[UIMenu menuWithChildren:@[copyBackup, copy]]];
    more.accessibilityLabel = WQML(@"BACKUP_DETAIL_MORE", @"更多");
    more.accessibilityIdentifier = @"backup.detail.more";
    item.rightBarButtonItem = more;

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _scroll.delegate = self;
    _scroll.accessibilityIdentifier = @"backup.detail.scroll";
    _content = [UIStackView new];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.spacing = 14;
    _content.layoutMargins = UIEdgeInsetsMake(6, 18, 30, 18);
    _content.layoutMarginsRelativeArrangement = YES;
    for (UIView *view in @[_scroll, _content]) view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [_scroll addSubview:_content];
    NSLayoutConstraint *fill = [_content.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_content.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
        [_content.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_content.centerXAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.centerXAnchor],
        [_content.widthAnchor constraintLessThanOrEqualToConstant:728],
        fill,
    ]];

    _actions = [[WQMBackupActionsPresenter alloc] initWithHost:self];
    _actions.changeHandler = ^{ [weakSelf reload]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(rebuild)];
    [self rebuild];
    [self reload];
    [self locateApp];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if DEBUG
    // UI checks: WQM_UI_BACKUP_DETAIL_SCROLL=bottom shows the lower half of the page.
    if (getenv("WQM_UI_BACKUP_DETAIL_SCROLL")) {
        [self.view layoutIfNeeded];
        CGFloat bottom = _scroll.contentSize.height - _scroll.bounds.size.height + _scroll.adjustedContentInset.bottom;
        [_scroll setContentOffset:CGPointMake(0, MAX(bottom, -_scroll.adjustedContentInset.top)) animated:NO];
    }
#endif
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // The chips are laid out in lines for the width: a new width lays them out again.
    if (fabs(self.view.bounds.size.width - _builtWidth) > 0.5) [self rebuild];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    CGFloat top = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    UIView *titleView = top > 90 ? nil : _emptyTitleView;
    if (self.navigationItem.titleView != titleView) self.navigationItem.titleView = titleView;
}

#pragma mark Data

/// The backup and its versions read again: a note, protection, a check or a delete changed them.
- (void)reload
{
    // The store's change notice may come from a background thread: the generation and the
    // backup are only touched on the main thread.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reload]; });
        return;
    }
    NSUInteger generation = ++_reloadGeneration;
    WQMBackupRecord *backup = _backup;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *path = backup.path.stringByStandardizingPath;
        NSMutableArray<WQMBackupRecord *> *versions = [NSMutableArray new];
        WQMBackupRecord *fresh = nil;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
            BOOL same = [record.path.stringByStandardizingPath isEqualToString:path];
            // An old-format backup may have no bundle identifier recorded: it is
            // still this page's backup, matched by its place.
            if (!same && ![record.bundleIdentifier isEqualToString:backup.bundleIdentifier]) continue;
            if (!backup.bundleIdentifier.length && !same) continue;
            [versions addObject:record];
            if (same) fresh = record;
        }
#if DEBUG
        // UI checks (SceneDelegate): the made-up backup named here shows as old format.
        const char *unsupported = getenv("WQM_UI_BACKUP_PAGE_UNSUPPORTED");
        if (unsupported) {
            for (WQMBackupRecord *record in versions) {
                if ([record.path.lastPathComponent isEqualToString:@(unsupported)]) record.unsupportedFormat = YES;
            }
        }
#endif
        NSArray *state = fresh ? WQMBackupVerificationStates(@[fresh])[fresh.path] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            if (!fresh) {
                // Deleted: nothing is left to show.
                if (self.navigationController.topViewController == self) [self.navigationController popViewControllerAnimated:YES];
                return;
            }
            self->_backup = fresh;
            self->_versions = versions;
            self->_verifiedAt = [state.firstObject isKindOfClass:NSDate.class] ? state.firstObject : nil;
            self->_failedAt = [state.lastObject isKindOfClass:NSDate.class] ? state.lastObject : nil;
            [self rebuild];
        });
    });
}

/// A backup only knows a bundle identifier: find the app on the device before it can be restored into.
- (void)locateApp
{
#if DEBUG
    // UI checks: WQM_UI_BACKUP_DETAIL_APP=found|missing|locating instead of looking on the device.
    const char *debugState = getenv("WQM_UI_BACKUP_DETAIL_APP");
    if (debugState) {
        NSString *state = @(debugState);
        if ([state isEqualToString:@"found"]) {
            _app = [[WQMAppModel alloc] initWithBundleIdentifier:_backup.bundleIdentifier displayName:_backup.displayName
                                                   containerPath:@"" dataSize:0];
            _appState = WQMDetailAppStateFound;
        } else {
            _appState = [state isEqualToString:@"missing"] ? WQMDetailAppStateMissing : WQMDetailAppStateLocating;
        }
        [self rebuild];
        return;
    }
#endif
    [_locating cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _locating = token;
    _appState = WQMDetailAppStateLocating;
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:_backup.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel *_Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_locating != token || token.isCancelled) return;
        self->_locating = nil;
        self->_app = app;
        self->_appState = app ? WQMDetailAppStateFound : WQMDetailAppStateMissing;
        [self rebuild];
    }];
}

- (BOOL)isNewest
{
    return [_versions.firstObject.path.stringByStandardizingPath isEqualToString:_backup.path.stringByStandardizingPath];
}

#pragma mark Building blocks

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

static UIView *WQMDetailCard(NSArray<UIView *> *views, CGFloat radius, UIEdgeInsets margins)
{
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:views];
    card.axis = UILayoutConstraintAxisVertical;
    card.layoutMargins = margins;
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = radius;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    return card;
}

static UIView *WQMDetailIndented(UIView *view)
{
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[view]];
    wrap.layoutMargins = UIEdgeInsetsMake(0, 6, 0, 6);
    wrap.layoutMarginsRelativeArrangement = YES;
    return wrap;
}

static UIView *WQMDetailSection(NSString *title)
{
    UILabel *label = WQMFlowLabel(title, 13, UIFontWeightSemibold, WQMTheme.textSecondaryColor);
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
    wrap.layoutMargins = UIEdgeInsetsMake(4, 6, -6, 6);
    wrap.layoutMarginsRelativeArrangement = YES;
    return wrap;
}

static UIView *WQMDetailChip(NSString *text, NSString *_Nullable symbol, UIColor *tint, BOOL tinted)
{
    UIView *chip = [UIView new];
    chip.backgroundColor = tinted ? [tint colorWithAlphaComponent:0.16] : UIColor.tertiarySystemFillColor;
    chip.layer.cornerRadius = 9;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = WQMFlowLabel(@"", 12, UIFontWeightSemibold, tint);
    label.numberOfLines = 1;
    NSMutableAttributedString *value = [NSMutableAttributedString new];
    if (symbol) {
        NSTextAttachment *image = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightBold]]
                imageWithTintColor:tint renderingMode:UIImageRenderingModeAlwaysOriginal]];
        [value appendAttributedString:[NSAttributedString attributedStringWithAttachment:image]];
        [value appendAttributedString:[[NSAttributedString alloc] initWithString:@" "]];
    }
    [value appendAttributedString:[[NSAttributedString alloc] initWithString:text]];
    [value addAttributes:@{NSFontAttributeName: label.font, NSForegroundColorAttributeName: tint} range:NSMakeRange(0, value.length)];
    label.attributedText = value;
    label.accessibilityLabel = text;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [chip addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:9],
        [label.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-9],
        [label.topAnchor constraintEqualToAnchor:chip.topAnchor constant:4],
        [label.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-4],
    ]];
    return chip;
}

#pragma mark Page

- (void)rebuild
{
    if (!_content) return;
    _builtWidth = self.view.bounds.size.width;
    for (UIView *view in _content.arrangedSubviews) [view removeFromSuperview];
    [_content addArrangedSubview:[self hero]];

    [_content addArrangedSubview:WQMDetailSection(WQML(@"BACKUP_DETAIL_SECTION_CONTENT", @"内容"))];
    __weak typeof(self) weakSelf = self;
    WQMBackupRecord *backup = _backup;
    NSString *verifyLine = _failedAt
        ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_VERIFY_FAILED", @"上次：未通过 · %@"), WQMBackupTimelineDayAndTime(_failedAt)]
        : _verifiedAt ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_VERIFY_PASSED", @"上次：通过 · %@"), WQMBackupTimelineDayAndTime(_verifiedAt)]
                      : WQML(@"BACKUP_DETAIL_VERIFY_NEVER", @"还没校验过");
    UIControl *verify = [self row:WQMBackupActionVerify symbol:@"checkmark" tint:UIColor.systemGreenColor
        title:WQML(@"BACKUP_VERIFY_CONTENT", @"校验备份内容") detail:verifyLine identifier:@"backup.detail.verify" handler:^{
        __strong typeof(weakSelf) self = weakSelf;
        [self->_actions verifyContentForBackup:self->_backup];
    }];
    // The last check failed: say it in red.
    UILabel *verifyDetail = [verify viewWithTag:1];
    if (_failedAt && [verifyDetail isKindOfClass:UILabel.class]) verifyDetail.textColor = UIColor.systemRedColor;
    [_content addArrangedSubview:[self list:@[
        [self row:WQMBackupActionBrowse symbol:@"folder.fill" tint:UIColor.systemBlueColor
            title:WQML(@"BACKUP_BROWSE", @"浏览备份内容")
           detail:nil
       identifier:@"backup.detail.browse" handler:^{
            // 文件浏览模式：路径栏缩写 WQManager/Backups/...，只读受限根目录。
            NSArray<NSString *> *prefix = @[@"WQManager", @"Backups",
                backup.bundleIdentifier ?: @"", backup.path.lastPathComponent ?: @""];
            [weakSelf.navigationController pushViewController:
                [[WQMSpaceLensViewController alloc] initWithReadOnlyPath:backup.path
                                                                   title:WQML(@"BACKUP_BROWSE", @"浏览备份内容")
                                                 displayPrefixSegments:prefix] animated:YES];
        }],
        verify,
        [self row:WQMBackupActionCompare symbol:@"rectangle.split.2x1" tint:UIColor.systemIndigoColor
            title:WQML(@"BACKUP_DETAIL_COMPARE", @"和另一份对比")
           detail:WQML(@"BACKUP_DETAIL_COMPARE_DETAIL", @"看看两份之间改了什么") identifier:@"backup.detail.compare" handler:^{
            __strong typeof(weakSelf) self = weakSelf;
            [self->_actions chooseComparisonForBackup:self->_backup among:self->_versions];
        }],
    ]]];

    [_content addArrangedSubview:WQMDetailSection(WQML(@"BACKUP_DETAIL_SECTION_SHARE", @"分享"))];
    [_content addArrangedSubview:[self list:@[
        [self row:WQMBackupActionExport symbol:@"square.and.arrow.up" tint:UIColor.systemGrayColor
            title:WQML(@"EXPORT_BACKUP", @"导出备份包")
           detail:WQML(@"BACKUP_DETAIL_EXPORT_DETAIL", @"存到「文件」或发给别的设备") identifier:@"backup.detail.export" handler:^{
            __strong typeof(weakSelf) self = weakSelf;
            [self->_actions exportBackup:self->_backup];
        }],
        [self row:WQMBackupActionMigrate symbol:@"wifi" tint:UIColor.systemGrayColor
            title:WQML(@"BACKUP_DETAIL_MIGRATE", @"Wi‑Fi 迁移到另一台设备")
           detail:WQML(@"BACKUP_DETAIL_MIGRATE_DETAIL", @"传到同一网络里的另一台设备") identifier:@"backup.detail.migrate" handler:^{
            __strong typeof(weakSelf) self = weakSelf;
            [self->_actions shareMigrationForBackup:self->_backup];
        }],
    ]]];

    [_content addArrangedSubview:WQMDetailSection(WQML(@"BACKUP_DETAIL_SECTION_MANAGE", @"管理"))];
    [_content addArrangedSubview:[self manageList]];

    [_content addArrangedSubview:WQMDetailSection(WQML(@"BACKUP_DETAIL_SECTION_INFO", @"信息"))];
    [_content addArrangedSubview:[self info]];
    [_content addArrangedSubview:WQMDetailIndented(WQMFlowLabel(WQML(@"BACKUP_DETAIL_COPY_HINT", @"位置可在右上角 ⋯ 里复制。"),
                                                                12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor))];
}

#pragma mark Hero

- (NSString *)kindText:(WQMBackupTimelineKind)kind
{
    switch (kind) {
        case WQMBackupTimelineKindLatest: return WQML(@"BACKUP_DETAIL_KIND_LATEST", @"最新");
        case WQMBackupTimelineKindSafety: return WQML(@"WORKBENCH_TAG_SAFETY", @"恢复前自动保存");
        case WQMBackupTimelineKindDoubtful:
            return _backup.origin == WQMBackupOriginImported ? WQML(@"WORKBENCH_TAG_IMPORTED", @"来自其他设备")
                                                             : WQML(@"WORKBENCH_TAG_UNVERIFIED", @"来源未验证");
        case WQMBackupTimelineKindPlain: return nil;
    }
    return nil;
}

- (NSString *)foldersText
{
    NSArray<NSString *> *parts = _backup.parts.count ? _backup.parts : _backup.requestedParts;
    return [parts componentsJoinedByString:WQML(@"BACKUP_DETAIL_LIST_SEPARATOR", @"、")];
}

- (UIView *)hero
{
    WQMBackupTimelineKind kind = WQMBackupTimelineKindFor(_backup, [self isNewest]);
    NSMutableArray<NSString *> *top = [NSMutableArray arrayWithObject:_backup.displayName.length ? _backup.displayName : _backup.bundleIdentifier];
    NSString *kindText = [self kindText:kind];
    if (kindText) [top addObject:kindText];
    if (_backup.createdAt) [top addObject:WQMBackupRelativeText(_backup.createdAt)];
    UILabel *where = WQMFlowLabel([top componentsJoinedByString:@" · "], 13, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    UIStackView *when = [[UIStackView alloc] initWithArrangedSubviews:@[WQMBackupTimelineNode(kind, 30, nil), where]];
    when.spacing = 10;
    when.alignment = UIStackViewAlignmentCenter;

    UILabel *time = WQMFlowLabel(WQMBackupTimelineDayAndTime(_backup.createdAt), 28, UIFontWeightBold, WQMTheme.textPrimaryColor);
    time.font = WQMMotionTabularFont(time.font);
    time.adjustsFontForContentSizeCategory = NO;   // the page is built again when the text size changes
    time.accessibilityTraits = UIAccessibilityTraitHeader;
    time.accessibilityIdentifier = @"backup.detail.time";
    NSString *sizeLine = [NSString stringWithFormat:@"%@ · %@", _backup.scopeName ?: @"", WQMFormatBytes(_backup.totalBytes)];
    UILabel *size = WQMFlowLabel(sizeLine, 14, UIFontWeightRegular, WQMTheme.textSecondaryColor);

    NSMutableArray<UIView *> *chips = [NSMutableArray new];
    if (_backup.unsupportedFormat) {
        [chips addObject:WQMDetailChip(WQML(@"BACKUP_UNSUPPORTED_FORMAT", @"不支持的旧格式"),
                                       @"exclamationmark.triangle.fill", UIColor.systemRedColor, YES)];
    }
    switch (_backup.origin) {
        case WQMBackupOriginImported:
        case WQMBackupOriginUnverified:
            [chips addObject:WQMDetailChip([self kindText:WQMBackupTimelineKindDoubtful], nil, UIColor.systemOrangeColor, YES)];
            break;
        case WQMBackupOriginSafety:
            [chips addObject:WQMDetailChip(WQML(@"WORKBENCH_TAG_SAFETY", @"恢复前自动保存"), @"checkmark.shield.fill", UIColor.systemGreenColor, YES)];
            break;
        case WQMBackupOriginLegacy:
            [chips addObject:WQMDetailChip(WQML(@"BACKUP_DETAIL_SOURCE_LEGACY", @"从 0.7.0 迁入"), nil, WQMTheme.textSecondaryColor, NO)];
            break;
        case WQMBackupOriginLocal:
            [chips addObject:WQMDetailChip(WQML(@"BACKUP_DETAIL_SOURCE_LOCAL", @"这台手机"), nil, WQMTheme.textSecondaryColor, NO)];
            break;
    }
    NSString *folders = [self foldersText];
    if (folders.length) [chips addObject:WQMDetailChip(folders, nil, WQMTheme.textSecondaryColor, NO)];
    if (_backup.protectedBackup) [chips addObject:WQMDetailChip(WQML(@"BACKUP_DETAIL_PROTECTED_CHIP", @"重要"), @"star.fill", UIColor.systemYellowColor, YES)];
    UIView *flow = [self chipLines:chips];

    UIView *restore = [self restoreButton];
    UIView *note = [self restoreNote];
    UIStackView *card = (UIStackView *)WQMDetailCard(@[when, time, size, flow, restore, note], 24, UIEdgeInsetsMake(18, 16, 16, 16));
    card.backgroundColor = WQMTheme.heroCardColor;
    [card setCustomSpacing:10 afterView:when];
    [card setCustomSpacing:2 afterView:time];
    [card setCustomSpacing:10 afterView:size];
    [card setCustomSpacing:14 afterView:flow];
    [card setCustomSpacing:8 afterView:restore];
    return card;
}

/// Chips side by side, a new line when the next one does not fit. Laid out for the page's
/// width up front, so the card knows its height before it is placed.
/// The width inside the top card: the page less its margins and the card's.
- (CGFloat)heroTextWidth
{
    return MAX(MIN(self.view.bounds.size.width, 728) - 36 - 32, 120);
}

- (UIView *)chipLines:(NSArray<UIView *> *)chips
{
    const CGFloat spacing = 6;
    CGFloat available = [self heroTextWidth];
    UIStackView *lines = [UIStackView new];
    lines.axis = UILayoutConstraintAxisVertical;
    lines.alignment = UIStackViewAlignmentLeading;
    lines.spacing = spacing;
    UIStackView *line = nil;
    CGFloat used = 0;
    for (UIView *chip in chips) {
        CGFloat width = ceil([chip systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width);
        if (!line || (used > 0 && used + spacing + width > available)) {
            line = [UIStackView new];
            line.spacing = spacing;
            [lines addArrangedSubview:line];
            used = 0;
        }
        [line addArrangedSubview:chip];
        // A chip wider than the page is cut short rather than pushing the card wider.
        [chip.widthAnchor constraintLessThanOrEqualToConstant:MAX(available, 40)].active = YES;
        used += (used > 0 ? spacing : 0) + width;
    }
    return lines;
}

- (UIButton *)restoreButton
{
    WQMDetailAppState state = _appState;
    NSString *name = _backup.displayName.length ? _backup.displayName : _backup.bundleIdentifier;
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    BOOL restorable = WQMBackupCanDo(_backup, WQMBackupActionRestore);
    // Looking for the app only matters when the backup itself can be restored.
    BOOL locating = restorable && state == WQMDetailAppStateLocating;
    configuration.title = locating ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_LOCATING", @"正在查找%@…"), name]
                                   : WQML(@"WORKBENCH_RESTORE_TO", @"恢复到这个时间点");
    configuration.showsActivityIndicator = locating;
    BOOL enabled = restorable && state == WQMDetailAppStateFound;
    configuration.baseBackgroundColor = enabled ? WQMTheme.inverseSurfaceColor : UIColor.tertiarySystemFillColor;
    configuration.baseForegroundColor = enabled ? WQMTheme.inverseTextColor : UIColor.tertiaryLabelColor;
    configuration.imagePadding = 8;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(15, 18, 15, 18);
    configuration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = WQMScaledFont(16.5, UIFontWeightSemibold, UIFontTextStyleHeadline, 28);
        return result;
    };
    __weak typeof(self) weakSelf = self;
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf openInspection];
    }]];
    button.configurationUpdateHandler = ^(UIButton *button) {
        UIButtonConfiguration *updated = button.configuration;
        updated.baseBackgroundColor = button.enabled ? WQMTheme.inverseSurfaceColor : UIColor.tertiarySystemFillColor;
        updated.baseForegroundColor = button.enabled ? WQMTheme.inverseTextColor : UIColor.tertiaryLabelColor;
        button.configuration = updated;
    };
    button.enabled = enabled;
    button.accessibilityIdentifier = @"backup.detail.restore";
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:52].active = YES;
    return button;
}

- (UIView *)restoreNote
{
    NSString *name = _backup.displayName.length ? _backup.displayName : _backup.bundleIdentifier;
    // The backup itself cannot be restored (old format): that comes before the app.
    NSString *reason = WQMBackupCannotDoReason(_backup, WQMBackupActionRestore);
    if (reason) return [self restoreWarning:reason tint:UIColor.systemRedColor identifier:@"backup.detail.cannot-restore"];
    if (_appState == WQMDetailAppStateMissing) {
        // Why it cannot restore, and that the rest still works.
        return [self restoreWarning:[NSString stringWithFormat:WQML(@"BACKUP_DETAIL_APP_MISSING", @"这台设备上没有找到%@，装回后才能恢复。浏览、校验等不受影响。"), name]
                               tint:UIColor.systemOrangeColor identifier:@"backup.detail.app-missing"];
    }
    NSString *line = _appState == WQMDetailAppStateLocating ? WQML(@"BACKUP_DETAIL_LOCATING_NOTE", @"找到后就能恢复")
                                                           : WQML(@"BACKUP_DETAIL_RESTORE_NOTE", @"先检查备份完整，再看看哪些文件夹会变化");
    UILabel *label = WQMFlowLabel(line, 12, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    label.textAlignment = NSTextAlignmentCenter;
    label.preferredMaxLayoutWidth = [self heroTextWidth];
    return label;
}

/// A grey box under the button: a mark in `tint` and why the backup cannot be restored now.
- (UIView *)restoreWarning:(NSString *)message tint:(UIColor *)tint identifier:(NSString *)identifier
{
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"info.circle.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    mark.tintColor = tint;
    [mark setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [mark setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *text = WQMFlowLabel(message, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    // Wraps to the card's width (the card is measured before it is placed).
    text.preferredMaxLayoutWidth = [self heroTextWidth] - 22 - 7 - mark.intrinsicContentSize.width;
    UIStackView *box = [[UIStackView alloc] initWithArrangedSubviews:@[mark, text]];
    box.spacing = 7;
    box.alignment = UIStackViewAlignmentFirstBaseline;
    box.layoutMargins = UIEdgeInsetsMake(9, 11, 9, 11);
    box.layoutMarginsRelativeArrangement = YES;
    box.backgroundColor = UIColor.tertiarySystemFillColor;
    box.layer.cornerRadius = 12;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.accessibilityIdentifier = identifier;
    box.isAccessibilityElement = YES;
    box.accessibilityLabel = message;
    return box;
}

/// Straight to the check before restoring this backup; the timeline is not in the way.
- (void)openInspection
{
    WQMAppModel *app = _app;
    if (_appState != WQMDetailAppStateFound || !app || !WQMBackupCanDo(_backup, WQMBackupActionRestore)) return;
    __weak WQMBackupActionsPresenter *actions = _actions;
    WQMRestoreWorkbenchViewController *inspection = [[WQMRestoreWorkbenchViewController alloc]
        initWithBackup:_backup targetApp:app restore:^(WQMBackupRecord *selected) {
            [actions beginRestoreForBackup:selected app:app];
        }];
    [self.navigationController pushViewController:inspection animated:YES];
}

#pragma mark Lists

- (UIView *)list:(NSArray<UIView *> *)rows
{
    NSMutableArray<UIView *> *views = [NSMutableArray new];
    for (UIView *row in rows) {
        if (views.count) {
            // A hairline from the text's edge, as in grouped lists.
            UIView *line = [UIView new];
            line.backgroundColor = UIColor.separatorColor;
            UIView *holder = [UIView new];
            line.translatesAutoresizingMaskIntoConstraints = NO;
            [holder addSubview:line];
            [NSLayoutConstraint activateConstraints:@[
                [line.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor constant:54],
                [line.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor],
                [line.topAnchor constraintEqualToAnchor:holder.topAnchor],
                [line.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor],
                [line.heightAnchor constraintEqualToConstant:1.0 / MAX(self.traitCollection.displayScale, 1)],
            ]];
            [views addObject:holder];
        }
        [views addObject:row];
    }
    return WQMDetailCard(views, 20, UIEdgeInsetsZero);
}

/// One action: a coloured tile, a title, a line under it, and what is at the right.
/// When the action cannot be done the row is faint, says why, and does nothing.
- (UIControl *)row:(WQMBackupAction)action symbol:(NSString *)symbol tint:(UIColor *)tint
             title:(NSString *)title detail:(nullable NSString *)detail identifier:(NSString *)identifier
           handler:(void (^)(void))handler
{
    return [self row:action symbol:symbol tint:tint title:title detail:detail detailLines:2 accessory:nil
          identifier:identifier destructive:NO handler:handler];
}

- (UIControl *)row:(WQMBackupAction)action symbol:(NSString *)symbol tint:(UIColor *)tint
             title:(NSString *)title detail:(nullable NSString *)detail detailLines:(NSInteger)detailLines
         accessory:(nullable UIView *)accessory identifier:(NSString *)identifier destructive:(BOOL)destructive
           handler:(nullable void (^)(void))handler
{
    NSString *reason = WQMBackupCannotDoReason(_backup, action);
    BOOL enabled = reason == nil;
    UIControl *row = [UIControl new];
    row.accessibilityIdentifier = identifier;

    UIImageView *glyph = nil;
    UIView *tile = WQMMakeSymbolDisc(28, tint, symbol, 13, UIImageSymbolWeightSemibold, &glyph);
    tile.layer.cornerRadius = 8;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    glyph.tintColor = UIColor.whiteColor;
    UILabel *titleLabel = WQMFlowLabel(title, 15.5, UIFontWeightRegular, destructive ? UIColor.systemRedColor : WQMTheme.textPrimaryColor);
    NSMutableArray<UIView *> *lines = [NSMutableArray arrayWithObject:titleLabel];
    NSString *line = reason ?: detail;
    UILabel *detailLabel = nil;
    if (line.length) {
        detailLabel = WQMFlowLabel(line, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        detailLabel.numberOfLines = reason ? 0 : detailLines;
        detailLabel.tag = 1;
        [lines addObject:detailLabel];
    }
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:lines];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    if (!accessory && handler && enabled) {
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        accessory = chevron;
    }
    NSMutableArray<UIView *> *items = [NSMutableArray arrayWithObjects:tile, texts, nil];
    if (accessory) {
        [accessory setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [accessory setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [items addObject:accessory];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:items];
    stack.spacing = 12;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.userInteractionEnabled = [accessory isKindOfClass:UISwitch.class];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14],
        [stack.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
        [stack.topAnchor constraintEqualToAnchor:row.topAnchor constant:11],
        [stack.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-11],
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:52],
    ]];
    if (!enabled) {
        for (UIView *view in @[tile, titleLabel]) view.alpha = 0.38;
        accessory.alpha = 0.38;
    }
    row.enabled = enabled;
    if ([accessory isKindOfClass:UISwitch.class]) {
        // The switch is the control: VoiceOver reads the row through it.
        accessory.accessibilityLabel = title;
        accessory.accessibilityHint = line;
        row.isAccessibilityElement = NO;
    } else {
        row.isAccessibilityElement = YES;
        row.accessibilityTraits = UIAccessibilityTraitButton | (enabled ? 0 : UIAccessibilityTraitNotEnabled);
        row.accessibilityLabel = title;
        row.accessibilityValue = line;
    }
    if (enabled && handler) {
        [row addAction:[UIAction actionWithHandler:^(__unused UIAction *a) { handler(); }] forControlEvents:UIControlEventTouchUpInside];
        __weak UIControl *weakRow = row;
        [row addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
            weakRow.backgroundColor = UIColor.systemFillColor;
        }] forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [row addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
            [UIView animateWithDuration:0.25 animations:^{ weakRow.backgroundColor = UIColor.clearColor; }];
        }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    }
    return row;
}

- (UIView *)manageList
{
    __weak typeof(self) weakSelf = self;
    BOOL canNote = WQMBackupCanDo(_backup, WQMBackupActionEditNote);
    UILabel *noteAction = nil;
    if (canNote) {
        noteAction = WQMFlowLabel(_backup.note.length ? WQML(@"BACKUP_DETAIL_NOTE_EDIT", @"编辑")
                                                      : WQML(@"BACKUP_DETAIL_NOTE_ADD", @"添加"),
                                  13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        noteAction.numberOfLines = 1;
    }
    UIControl *note = [self row:WQMBackupActionEditNote symbol:@"pencil" tint:UIColor.systemOrangeColor
                          title:WQML(@"BACKUP_DETAIL_NOTE", @"备注")
                         detail:_backup.note.length ? _backup.note : WQML(@"BACKUP_DETAIL_NOTE_EMPTY", @"未填写")
                    detailLines:3 accessory:noteAction identifier:@"backup.detail.note" destructive:NO handler:^{
        __strong typeof(weakSelf) self = weakSelf;
        [self->_actions editNoteForBackup:self->_backup];
    }];

    UISwitch *toggle = [UISwitch new];
    toggle.onTintColor = WQMTheme.highlightColor;
    toggle.on = _backup.protectedBackup;
    toggle.enabled = WQMBackupCanDo(_backup, WQMBackupActionProtect);
    toggle.accessibilityIdentifier = @"backup.detail.protect.switch";
    [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        UISwitch *sender = (UISwitch *)action.sender;
        if (!self || !WQMBackupCanDo(self->_backup, WQMBackupActionProtect)) return;
        [self->_actions updateMetadataForBackup:self->_backup note:self->_backup.note ?: @"" protected:sender.on];
    }] forControlEvents:UIControlEventValueChanged];
    UIControl *protect = [self row:WQMBackupActionProtect symbol:@"star.fill" tint:UIColor.systemYellowColor
                             title:WQML(@"BACKUP_DETAIL_PROTECT", @"重要备份")
                            detail:WQML(@"BACKUP_DETAIL_PROTECT_DETAIL", @"打开后不会被自动清理或误删")
                       detailLines:0 accessory:toggle identifier:@"backup.detail.protect" destructive:NO handler:nil];

    UIControl *remove = [self row:WQMBackupActionDelete symbol:@"trash" tint:UIColor.systemRedColor
                            title:WQML(@"DELETE_BACKUP", @"删除备份") detail:nil detailLines:0 accessory:[UIView new]
                       identifier:@"backup.detail.delete" destructive:YES handler:^{
        __strong typeof(weakSelf) self = weakSelf;
        [self->_actions trashBackup:self->_backup];
    }];
    return [self list:@[note, protect, remove]];
}

#pragma mark Information

- (NSString *)locationText
{
    NSString *root = WQMBackupStore.backupRoot.stringByStandardizingPath;
    NSString *path = _backup.path.stringByStandardizingPath ?: @"";
    if (root.length && [path hasPrefix:[root stringByAppendingString:@"/"]]) {
        return [WQML(@"BACKUP_DETAIL_LIBRARY", @"备份库") stringByAppendingPathComponent:[path substringFromIndex:root.length + 1]];
    }
    return path;
}

- (UIView *)info
{
    BOOL large = [self largeText];
    NSString *scope = _backup.scopeName ?: @"";
    if (_backup.excludedPaths.count) scope = [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_SCOPE_NO_CACHES", @"%@（不含缓存）"), scope];
    NSString *source;
    UIColor *sourceColor = WQMTheme.textPrimaryColor;
    switch (_backup.origin) {
        case WQMBackupOriginLocal: source = WQML(@"BACKUP_DETAIL_SOURCE_LOCAL", @"这台手机"); break;
        case WQMBackupOriginSafety: source = WQML(@"BACKUP_DETAIL_SOURCE_SAFETY", @"这台手机 · 恢复前自动保存"); break;
        case WQMBackupOriginLegacy: source = WQML(@"BACKUP_DETAIL_SOURCE_LEGACY", @"从 0.7.0 迁入"); break;
        case WQMBackupOriginImported:
        case WQMBackupOriginUnverified:
            source = [self kindText:WQMBackupTimelineKindDoubtful];
            sourceColor = UIColor.systemOrangeColor;
            break;
    }
    NSString *check = _failedAt ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_CHECK_FAILED", @"未通过 · %@"), WQMBackupTimelineDayAndTime(_failedAt)]
                    : _verifiedAt ? [NSString stringWithFormat:WQML(@"BACKUP_DETAIL_CHECK_PASSED", @"通过 · %@"), WQMBackupTimelineDayAndTime(_verifiedAt)]
                                  : WQML(@"BACKUP_DETAIL_VERIFY_NEVER", @"还没校验过");
    NSString *system = _backup.systemVersion.length ? [@"iOS " stringByAppendingString:_backup.systemVersion] : @"—";
    NSMutableArray<NSArray *> *pairs = [NSMutableArray arrayWithObjects:
        @[WQML(@"BACKUP_DETAIL_INFO_SCOPE", @"范围"), scope, WQMTheme.textPrimaryColor],
        @[WQML(@"BACKUP_DETAIL_INFO_FOLDERS", @"文件夹"), [self foldersText].length ? [self foldersText] : @"—", WQMTheme.textPrimaryColor],
        @[WQML(@"BACKUP_DETAIL_INFO_SOURCE", @"来源"), source, sourceColor],
        @[WQML(@"BACKUP_DETAIL_INFO_CHECK", @"上次校验"), check, _failedAt ? UIColor.systemRedColor : WQMTheme.textPrimaryColor],
        @[WQML(@"BACKUP_DETAIL_INFO_SYSTEM", @"系统"), system, WQMTheme.textPrimaryColor],
        @[WQML(@"BACKUP_DETAIL_INFO_LOCATION", @"位置"), [self locationText], WQMTheme.textPrimaryColor],
        nil];
    if (_backup.unsupportedFormat) {
        [pairs insertObject:@[WQML(@"BACKUP_DETAIL_INFO_FORMAT", @"格式"),
                              WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。"),
                              UIColor.systemRedColor] atIndex:3];
    }
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    for (NSArray *pair in pairs) {
        BOOL location = pair == pairs.lastObject;
        if (rows.count) {
            UIView *line = [UIView new];
            line.backgroundColor = UIColor.separatorColor;
            [line.heightAnchor constraintEqualToConstant:1.0 / MAX(self.traitCollection.displayScale, 1)].active = YES;
            [rows addObject:line];
        }
        UILabel *key = WQMFlowLabel(pair[0], 14, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        UILabel *value = WQMFlowLabel(pair[1], 14, UIFontWeightRegular, pair[2]);
        if (location) {
            value.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
                scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
            // The folder name at the end tells backups apart: cut from the start.
            value.numberOfLines = large ? 0 : 1;
            value.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingHead;
            value.accessibilityIdentifier = @"backup.detail.location";
        }
        value.textAlignment = large ? NSTextAlignmentNatural : NSTextAlignmentRight;
        [key setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [key setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[key, value]];
        row.spacing = large ? 2 : 12;
        row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
        row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentFirstBaseline;
        row.layoutMargins = UIEdgeInsetsMake(10, 0, 10, 0);
        row.layoutMarginsRelativeArrangement = YES;
        row.isAccessibilityElement = YES;
        row.accessibilityLabel = pair[0];
        row.accessibilityValue = location ? _backup.path : pair[1];
        [rows addObject:row];
    }
    return WQMDetailCard(rows, 20, UIEdgeInsetsMake(4, 14, 4, 14));
}

@end
