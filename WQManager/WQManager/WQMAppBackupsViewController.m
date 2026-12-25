#import "WQMAppBackupsViewController.h"
#import "WQMAppIconView.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupStore.h"
#import "WQMBackupTimelineView.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

@interface WQMAppBackupsViewController () <UIScrollViewDelegate>
@end

@implementation WQMAppBackupsViewController {
    NSString *_bundleIdentifier;
    NSString *_displayName;
    NSArray<WQMBackupRecord *> *_backups;
    NSDictionary<NSString *, NSArray *> *_verification;
    BOOL _loaded;
    BOOL _autoVerifyPending;
    BOOL _hasAppeared;
    BOOL _leftPage;
    NSUInteger _reloadGeneration;
    WQMBackupActionsPresenter *_actions;
    UIScrollView *_scroll;
    UIStackView *_content;
    WQMAppIconView *_icon;
    UIView *_emptyTitleView;
}

- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _bundleIdentifier = [bundleIdentifier copy];
        _displayName = displayName.length ? [displayName copy] : [bundleIdentifier copy];
        _backups = @[];
    }
    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _displayName;
    self.view.backgroundColor = WQMTheme.canvasColor;
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // The name is in the header; the bar shows it only once the header scrolls away.
    _emptyTitleView = [UIView new];
    item.titleView = _emptyTitleView;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _scroll.delegate = self;
    _scroll.accessibilityIdentifier = @"app.backups.scroll";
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
    __weak typeof(self) weakSelf = self;
    _actions.changeHandler = ^{ [weakSelf reloadBackups]; };
    [_actions prepareMenuForBundleIdentifier:_bundleIdentifier];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadBackups)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(rebuild)];
    _autoVerifyPending = YES;   // entering the page checks every backup
    [self rebuild];
    [self reloadBackups];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // Every true entry re-checks the backups; the reload below feeds
    // it. A cancelled interactive pop fires viewWillAppear again
    // although the page never left, and must not restart the check
    // (same guard as the access page).
    if (!_hasAppeared || _leftPage) _autoVerifyPending = YES;
    _leftPage = NO;
    // "8 分钟前" moves on while another page is on top.
    if (_loaded) [self reloadBackups];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    _hasAppeared = YES;
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    _leftPage = YES;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    // Past the name in the header, the bar takes over the title.
    CGFloat top = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    UIView *titleView = top > 70 ? nil : _emptyTitleView;
    if (self.navigationItem.titleView != titleView) self.navigationItem.titleView = titleView;
}

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

#pragma mark Data

- (void)reloadBackups
{
    // The store's change notice may come from a background thread: the generation and the
    // backups are only touched on the main thread.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadBackups]; });
        return;
    }
    NSUInteger generation = ++_reloadGeneration;
    NSString *bundleIdentifier = _bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *all = [WQMBackupStore allBackups];
        NSArray<WQMBackupRecord *> *mine = [all filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", bundleIdentifier]];
        NSDictionary<NSString *, NSArray *> *verification = WQMBackupVerificationStates(mine);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            self->_backups = mine;
            self->_verification = verification;
            self->_loaded = YES;
            [self rebuild];
            // Only the entry reload starts the automatic check, so the
            // change notices the check itself sends do not restart it.
            if (self->_autoVerifyPending && self.viewIfLoaded.window) {
                self->_autoVerifyPending = NO;
                [self->_actions verifyBackupsAutomatically:mine];
            }
        });
    });
}

#pragma mark Page

- (void)rebuild
{
    if (!_content) return;
    for (UIView *view in _content.arrangedSubviews) [view removeFromSuperview];
    [_content addArrangedSubview:[self header]];
    if (!_loaded) return;   // no empty state before the backups are read
    if (!_backups.count) {
        [_content addArrangedSubview:[self emptyState]];
        return;
    }
    WQMBackupTimelineView *timeline = [[WQMBackupTimelineView alloc] initWithBackups:_backups];
    timeline.cardIdentifierPrefix = @"app.backups.version";
    __weak typeof(self) weakSelf = self;
    timeline.menuProvider = ^UIMenu *(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        return self ? [self->_actions menuForBackup:backup] : nil;
    };
    timeline.deleteHandler = ^(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_actions trashBackup:backup];
    };
    timeline.protectHandler = ^(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_actions toggleProtectForBackup:backup];
    };
    timeline.verificationStates = _verification ?: @{};
    timeline.verifyingPaths = _actions.verifyingBackupPaths;
    timeline.verifyHandler = ^(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_actions verifyContentForBackup:backup];
    };
    [_content addArrangedSubview:timeline];
    UILabel *foot = WQMFlowLabel(WQML(@"APP_BACKUPS_FOOT", @"长按一份备份打开菜单，可恢复、浏览或管理。恢复前会先自动保存当前数据。"),
                                 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[foot]];
    wrap.layoutMargins = UIEdgeInsetsMake(-4, 6, 0, 6);
    wrap.layoutMarginsRelativeArrangement = YES;
    [_content addArrangedSubview:wrap];
}

- (UIView *)header
{
    BOOL large = [self largeText];
    _icon = [[WQMAppIconView alloc] initWithSide:54];
    _icon.cornerRatio = 13.0 / 54;
    [_icon showBundleIdentifier:_bundleIdentifier displayName:_displayName];

    UILabel *name = WQMFlowLabel(_displayName, 21, UIFontWeightBold, WQMTheme.textPrimaryColor);
    name.font = WQMScaledFont(21, UIFontWeightBold, UIFontTextStyleTitle2, 38);
    name.accessibilityTraits = UIAccessibilityTraitHeader;
    if (!large) {
        // The quick-backup capsule keeps its width; a long name truncates.
        name.numberOfLines = 1;
        name.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    UILabel *bundle = WQMFlowLabel(_bundleIdentifier, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    bundle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
    bundle.numberOfLines = large ? 0 : 1;
    bundle.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
    // Name over identifier, both left-aligned beside the icon, fixed
    // identifier size on every page.
    UIStackView *nameColumn = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundle]];
    nameColumn.axis = UILayoutConstraintAxisVertical;
    nameColumn.spacing = 4;
    nameColumn.alignment = UIStackViewAlignmentLeading;
    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[_icon, nameColumn]];
    column.spacing = 14;
    column.alignment = UIStackViewAlignmentCenter;
    if (large) {
        column.alignment = UIStackViewAlignmentLeading;
        column.axis = UILayoutConstraintAxisVertical;
        column.spacing = 10;
    }
    // One white card like the backups tab hero card: identity above,
    // a hairline, then the statistics on a single small line.
    UIView *line = [UIView new];
    line.backgroundColor = UIColor.separatorColor;
    CGFloat hair = 1.0 / MAX(self.traitCollection.displayScale, 1);
    [line.heightAnchor constraintEqualToConstant:hair].active = YES;
    UILabel *stats = [self statisticsLine];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[column, line, stats]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [stack setCustomSpacing:10 afterView:line];
    stack.layoutMargins = UIEdgeInsetsMake(14, 16, 12, 16);
    stack.layoutMarginsRelativeArrangement = YES;
    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    card.accessibilityIdentifier = @"app.backups.stats";
    [card addSubview:stack];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
    ]];
    return card;
}

/// "备份 1 份 · 占用 111.80 MB · 最近 4小时前" — label first, value
/// after, one small line; labels grey, values bold.
- (UILabel *)statisticsLine
{
    unsigned long long total = 0;
    for (WQMBackupRecord *backup in _backups) total += backup.totalBytes;
    BOOL any = _backups.count > 0;
    NSString *dash = @"—";
    NSString *count = _loaded ? [NSString localizedStringWithFormat:@"%lu", (unsigned long)_backups.count] : dash;
    NSString *size = _loaded && any ? WQMFormatBytes(total) : dash;
    NSString *latest = _loaded && any ? WQMBackupRelativeText(_backups.firstObject.createdAt) : dash;
    NSArray<NSArray<NSString *> *> *items = @[
        @[WQML(@"APP_BACKUPS_STAT_COUNT_LABEL", @"备份"), [count stringByAppendingString:WQML(@"APP_BACKUPS_STAT_COUNT_UNIT", @" 份")]],
        @[WQML(@"APP_BACKUPS_STAT_SIZE_LABEL", @"占用"), size],
        @[WQML(@"APP_BACKUPS_STAT_LATEST_LABEL", @"最近"), latest],
    ];
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSDictionary *labelAttrs = @{NSFontAttributeName: WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 20),
                                 NSForegroundColorAttributeName: WQMTheme.textSecondaryColor};
    NSDictionary *valueAttrs = @{NSFontAttributeName: WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 20),
                                 NSForegroundColorAttributeName: WQMTheme.textPrimaryColor};
    for (NSArray<NSString *> *pair in items) {
        if (text.length) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  ·  " attributes:labelAttrs]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[pair[0] stringByAppendingString:@" "] attributes:labelAttrs]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:pair[1] attributes:valueAttrs]];
    }
    UILabel *label = [UILabel new];
    label.attributedText = text;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = [self largeText] ? 0 : 1;
    label.adjustsFontSizeToFitWidth = ![self largeText];
    label.minimumScaleFactor = 0.8;
    label.isAccessibilityElement = YES;
    label.accessibilityLabel = text.string;
    return label;
}

- (UIView *)emptyState
{
    UIView *disc = WQMMakeSymbolDisc(52, UIColor.tertiarySystemFillColor, @"externaldrive.badge.xmark", 22,
                                     UIImageSymbolWeightRegular, NULL);
    for (UIView *view in disc.subviews) view.tintColor = WQMTheme.textSecondaryColor;
    UILabel *title = WQMFlowLabel(WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份"), 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    NSString *detailText = [NSString stringWithFormat:@"%@\n%@", WQML(@"APP_BACKUPS_EMPTY_DETAIL", @"这个 App 的备份都已删除。"),
                            WQML(@"APP_BACKUPS_EMPTY_HINT", @"在备份页「新建备份」里选这个 App 留一份。")];
    UILabel *detail = WQMFlowLabel(detailText, 13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    title.textAlignment = NSTextAlignmentCenter;
    detail.textAlignment = NSTextAlignmentCenter;
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[disc, title, detail]];
    card.axis = UILayoutConstraintAxisVertical;
    card.alignment = UIStackViewAlignmentCenter;
    card.spacing = 4;
    [card setCustomSpacing:12 afterView:disc];
    card.layoutMargins = UIEdgeInsetsMake(28, 20, 28, 20);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.accessibilityIdentifier = @"app.backups.empty";
    return card;
}

@end
