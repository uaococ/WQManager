#import "WQMAppActionsViewController.h"
#import "WQMAppIconView.h"
#import "WQMAppModel.h"
#import "WQMAppOverviewView.h"
#import "WQMAppPanelSummary.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

static NSString *WQMAppActionAccessibilityIdentifier(WQMAppAction action)
{
    switch (action) {
        case WQMAppActionQuickBackup: return @"app.action.quickBackup";
        case WQMAppActionRestore: return @"app.action.restore";
        case WQMAppActionInspectSpace: return @"app.action.inspectSpace";
        case WQMAppActionCopyBundleID: return @"app.action.copyBundleID";
        case WQMAppActionClearCache: return @"app.action.clearCache";
        case WQMAppActionCustomBackup: return @"app.action.customBackup";
        case WQMAppActionClearData: return @"app.action.clearData";
    }
    return @"app.action.unknown";
}

@implementation WQMAppActionsViewController {
    WQMAppModel *_app;
    UIScrollView *_scrollView;
    UIStackView *_stack;
    BOOL _didEnter;
    CFTimeInterval _enteredAt;
    /// 「当前情况」：体积、7 天变化、备份、缓存与回收站，点按后关闭面板再跳转。
    WQMAppCompactOverviewView *_overviewView;
    WQMAppPanelSummaryLoader *_summaryLoader;
    WQMAppPanelSummary *_summary;
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _app = app;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    // Half up by default; large stays a drag away.
    self.sheetPresentationController.detents = @[
        UISheetPresentationControllerDetent.mediumDetent,
        UISheetPresentationControllerDetent.largeDetent,
    ];
    self.sheetPresentationController.selectedDetentIdentifier =
        UISheetPresentationControllerDetentIdentifierMedium;
    self.sheetPresentationController.prefersGrabberVisible = YES;
    self.sheetPresentationController.preferredCornerRadius = WQMTheme.largeRadius;
    self.sheetPresentationController.prefersScrollingExpandsWhenScrolledToEdge = YES;

    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 10;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView = [UIScrollView new];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:_scrollView];
    [_scrollView addSubview:_stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = _scrollView.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:28],
        [_stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [_stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-32],
        [_stack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor constant:-40],
    ]];
    _summaryLoader = [WQMAppPanelSummaryLoader new];
    __weak typeof(self) weakSelf = self;
    void (^apply)(WQMAppPanelSummary *) = ^(WQMAppPanelSummary *summary) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_summary = summary;
        [self->_overviewView updateWithSummary:summary];
    };
    [_summaryLoader loadForApp:_app progress:apply completion:apply];
    [self buildContent];
    // The option banners drop to one column at accessibility text sizes.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class]
                       withTarget:self
                           action:@selector(buildContent)];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    _enteredAt = CACurrentMediaTime();
    [self playEntrance];
}

/// As the panel comes up its blocks rise into place one after another, and the app's icon pops.
/// Layer animations, not view ones: the panel is not on screen yet when this runs,
/// and a view animation started that early ends at once.
- (void)playEntrance
{
    if (WQMTheme.shouldReduceMotion) return;
    CFTimeInterval now = CACurrentMediaTime();
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
    NSArray<UIView *> *blocks = _stack.arrangedSubviews;
    [blocks enumerateObjectsUsingBlock:^(UIView *block, NSUInteger index, __unused BOOL *stop) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0;
        fade.toValue = @1;
        CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue = @20;
        rise.toValue = @0;
        CAAnimationGroup *enter = [CAAnimationGroup animation];
        enter.animations = @[fade, rise];
        enter.duration = 0.5;
        // Late enough that the sheet has uncovered a block before it comes in.
        enter.beginTime = now + 0.16 + index * 0.055;
        enter.fillMode = kCAFillModeBackwards;
        enter.timingFunction = ease;
        [block.layer addAnimation:enter forKey:@"wqm.enter"];
    }];
    UIView *header = blocks.firstObject;
    UIView *disc = [header isKindOfClass:UIStackView.class] ? ((UIStackView *)header).arrangedSubviews.firstObject : nil;
    if (!disc) return;
    CASpringAnimation *pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.6;
    pop.toValue = @1;
    pop.mass = 1;
    pop.stiffness = 260;
    pop.damping = 17;
    pop.duration = pop.settlingDuration;
    pop.beginTime = now + 0.18;
    pop.fillMode = kCAFillModeBackwards;
    [disc.layer addAnimation:pop forKey:@"wqm.pop"];
}

- (BOOL)usesAccessibilityTextSize
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)buildContent
{
    for (UIView *view in _stack.arrangedSubviews.copy) [view removeFromSuperview];
    BOOL large = [self usesAccessibilityTextSize];

    UIView *header = [self headerView];
    UIView *meta = [self metaView];
    UIView *overview = [self overviewView];
    // All six options are the same glass banner, two to a row; quick
    // backup is one of them, not a full-width banner of its own.
    NSArray<UIView *> *options = @[
        [self pillWithTitle:WQML(@"QUICK_BACKUP", @"快速备份") subtitle:WQML(@"QUICK_BACKUP_SUB", @"Documents 和 Library")
                     symbol:@"arrow.down.doc" action:WQMAppActionQuickBackup],
        [self pillWithTitle:WQML(@"LENS_TITLE", @"文件浏览") subtitle:WQML(@"LENS_SUB", @"查看容器里的文件")
                     symbol:@"circle.grid.2x2" action:WQMAppActionInspectSpace],
        [self pillWithTitle:WQML(@"CUSTOM_BACKUP", @"自定义备份") subtitle:WQML(@"CUSTOM_BACKUP_SUBTITLE", @"选择需要保留的目录")
                     symbol:@"folder.badge.gearshape" action:WQMAppActionCustomBackup],
        [self pillWithTitle:WQML(@"CLEAR_APP_CACHE", @"清空缓存") subtitle:WQML(@"CLEAR_APP_CACHE_SUB", @"只清缓存和临时文件")
                     symbol:@"Broom" action:WQMAppActionClearCache],
        [self pillWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复备份") subtitle:WQML(@"WORKBENCH_ACTION_SUB", @"校验备份并预览恢复范围")
                     symbol:@"arrow.triangle.2.circlepath" action:WQMAppActionRestore],
        [self pillWithTitle:WQML(@"CLEAR_APP_DATA", @"清空数据") subtitle:WQML(@"CLEAR_APP_DATA_SUB", @"删全部数据，像刚装一样")
                     symbol:@"trash" action:WQMAppActionClearData],
    ];
    UIView *grid = [self gridWithViews:options columns:large ? 1 : 2];

    for (UIView *view in @[header, meta, overview, grid]) {
        [_stack addArrangedSubview:view];
    }
    [_stack setCustomSpacing:6 afterView:header];
    [_stack setCustomSpacing:12 afterView:meta];
    [_stack setCustomSpacing:22 afterView:overview];
    // Rebuilt while the panel is still coming up: the new blocks make the entrance too.
    if (_didEnter && CACurrentMediaTime() - _enteredAt < 0.3) [self playEntrance];
}

#pragma mark Pieces

- (UIView *)headerView
{
    UIView *disc = [UIView new];
    disc.backgroundColor = WQMSoftFillColor();
    disc.layer.cornerRadius = 32;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    WQMAppIconView *icon = [[WQMAppIconView alloc] initWithSide:44];
    icon.cornerRatio = 11.0 / 44;
    [icon showBundleIdentifier:_app.bundleIdentifier displayName:_app.displayName];
    [disc addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [disc.widthAnchor constraintEqualToConstant:64],
        [disc.heightAnchor constraintEqualToConstant:64],
        [icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
    ]];

    UILabel *name = [UILabel new];
    name.text = _app.displayName ?: _app.bundleIdentifier;
    name.font = WQMScaledFont(22, UIFontWeightSemibold, UIFontTextStyleTitle2, 40);
    name.textColor = UIColor.labelColor;
    name.numberOfLines = 0;
    name.accessibilityTraits = UIAccessibilityTraitHeader;

    UILabel *bundle = [UILabel new];
    bundle.text = _app.bundleIdentifier.length ? _app.bundleIdentifier : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID");
    bundle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
    bundle.textColor = UIColor.secondaryLabelColor;
    // One line with "复制" beside it; long identifiers lose their middle.
    // At accessibility sizes it wraps instead, with "复制" on the next line.
    BOOL wraps = [self usesAccessibilityTextSize];
    bundle.numberOfLines = wraps ? 0 : 1;
    bundle.lineBreakMode = wraps ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
    [bundle setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1
                                            forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *bundleRow = [@[bundle] mutableCopy];
    if (_app.bundleIdentifier.length) {
        UIButtonConfiguration *copy = [UIButtonConfiguration plainButtonConfiguration];
        copy.title = WQML(@"APP_ACTIONS_COPY_SHORT", @"复制");
        copy.baseForegroundColor = UIColor.labelColor;
        copy.background.backgroundColor = WQMSoftFillColor();
        copy.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        copy.contentInsets = NSDirectionalEdgeInsetsMake(3, 9, 3, 9);
        copy.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
            NSMutableDictionary *attributes = [incoming mutableCopy];
            attributes[NSFontAttributeName] = WQMScaledFont(12, UIFontWeightSemibold, UIFontTextStyleCaption1, 22);
            return attributes;
        };
        UIButton *copyButton = [UIButton buttonWithConfiguration:copy primaryAction:nil];
        copyButton.tag = WQMAppActionCopyBundleID;
        copyButton.accessibilityIdentifier = @"app.action.copyBundleID.inline";
        copyButton.accessibilityLabel = WQML(@"COPY_BUNDLE", @"复制 Bundle ID");
        [copyButton addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [copyButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [copyButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [bundleRow addObject:copyButton];
    }
    // "复制" sits at the trailing edge, aligned with the option boxes
    // below; the identifier takes the rest and only loses its middle
    // when it truly does not fit.
    [bundle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (![self usesAccessibilityTextSize] && bundleRow.count > 1) {
        [bundleRow insertObject:[UIView new] atIndex:1];
    }
    UIStackView *bundleStack = [[UIStackView alloc] initWithArrangedSubviews:bundleRow];
    bundleStack.spacing = 8;
    bundleStack.alignment = UIStackViewAlignmentCenter;
    if ([self usesAccessibilityTextSize]) {
        bundleStack.axis = UILayoutConstraintAxisVertical;
        bundleStack.alignment = UIStackViewAlignmentLeading;
    }
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundleStack]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 4;

    // No close button: the sheet is dismissed by dragging it down.
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts]];
    header.spacing = 14;
    header.alignment = UIStackViewAlignmentTop;
    [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    return header;
}

/// Size, source and access as one grey line under the header; growth lives in the overview.
- (UIView *)metaView
{
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    UIFont *font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    NSDictionary *plain = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor};
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:_app.formattedSize];
    [parts addObject:self.systemApp ? WQML(@"APP_SOURCE_SYSTEM", @"系统") : WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方")];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[parts componentsJoinedByString:@" · "]
                                                                 attributes:plain]];
    if (!_app.accessAvailable) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:plain]];
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:WQML(@"APP_LEGEND_LIMITED", @"访问受限")
                attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.systemOrangeColor}]];
    }
    UILabel *label = [UILabel new];
    label.attributedText = text;
    label.numberOfLines = 0;
    label.accessibilityIdentifier = @"app.action.meta";
    return label;
}

/// 「当前情况」四格：7 天变化 / 备份 / 缓存 / 回收站（回收站为空时是数据）。
- (UIView *)overviewView
{
    _overviewView = [WQMAppCompactOverviewView new];
    _overviewView.columns = [self usesAccessibilityTextSize] ? 2 : 4;
    __weak typeof(self) weakSelf = self;
    _overviewView.routeHandler = ^(WQMAppPanelRoute route) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        void (^handler)(NSInteger) = self.overviewHandler;
        [self dismissViewControllerAnimated:YES completion:^{
            [self notifyDismissal];
            if (handler) handler((NSInteger)route);
        }];
        if (self.willDismissHandler) self.willDismissHandler(self.transitionCoordinator);
    };
    if (_summary) [_overviewView updateWithSummary:_summary];
    return _overviewView;
}

/// A symbol drawn centred on a fixed-size canvas. The options' symbols
/// have different intrinsic widths, so at their natural sizes the titles
/// started at different x positions from pill to pill.
static UIImage *WQMAppActionSymbol(NSString *symbol)
{
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightRegular];
    BOOL isBroom = [symbol isEqualToString:@"Broom"];
    UIImage *image = isBroom
        ? [[UIImage imageNamed:@"Broom"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
        : [UIImage systemImageNamed:symbol withConfiguration:configuration];
    if (!image) return nil;
    CGSize canvas = CGSizeMake(24, 24);
    // The Broom asset's intrinsic size is 200x200; drawing it unscaled
    // into the 24pt canvas cropped it to a solid black block. Scale any
    // oversized image down to fit, like the tab bar does. Broom's ink
    // fills nearly the whole asset height, so at the generic 22pt cap it
    // rendered ~21pt tall beside the 17pt SF Symbols (~13-17.7pt ink
    // tall on device); cap it at 18.5pt so its ink height matches the
    // tallest of the other five (trash, ~17.7pt).
    CGFloat limit = isBroom ? 18.5 : 22;
    CGFloat scale = MIN(1, MIN(limit / image.size.width, limit / image.size.height));
    CGSize drawSize = CGSizeMake(image.size.width * scale, image.size.height * scale);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas];
    UIImage *padded = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake((canvas.width - drawSize.width) / 2,
                                     (canvas.height - drawSize.height) / 2,
                                     drawSize.width, drawSize.height)];
    }];
    return [padded imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

- (UIButton *)pillWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol
                     action:(WQMAppAction)action
{
    // Every option takes the glass material quick backup had; plain with an
    // outline read as a different, flat style beside it.
    UIButtonConfiguration *pill = WQMPillConfiguration(YES, title, 16, UIFontTextStyleHeadline, 30);
    pill.subtitle = subtitle;
    pill.image = WQMAppActionSymbol(symbol);
    pill.imagePadding = 8;
    pill.titlePadding = 1;
    pill.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(14, 14, 14, 14);
    pill.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(11, UIFontWeightRegular, UIFontTextStyleCaption2, 22);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:pill primaryAction:nil];
    // The configuration centres its image-and-title block in the pill by
    // default, so a shorter title or subtitle shifted the whole block
    // right ("文件浏览" sat right of the options below it). Pin the block
    // to the leading inset: every pill's icon and text start at the same x.
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.tag = action;
    button.accessibilityIdentifier = WQMAppActionAccessibilityIdentifier(action);
    [button addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:62].active = YES;
    return button;
}

- (UIView *)gridWithViews:(NSArray<UIView *> *)views columns:(NSUInteger)columns
{
    UIStackView *grid = [UIStackView new];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 10;
    for (NSUInteger start = 0; start < views.count; start += columns) {
        NSMutableArray<UIView *> *row = [[views subarrayWithRange:NSMakeRange(start, MIN(columns, views.count - start))] mutableCopy];
        // Keep a short last row in the same columns.
        while (row.count < columns) [row addObject:[UIView new]];
        UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:row];
        line.spacing = 10;
        line.distribution = UIStackViewDistributionFillEqually;
        line.alignment = UIStackViewAlignmentFill;
        [grid addArrangedSubview:line];
    }
    return grid;
}

#pragma mark Actions

- (void)dealloc
{
    [_summaryLoader cancel];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    // A swipe down closes the panel without any of the handlers below.
    if (self.isBeingDismissed || !self.presentingViewController) [self notifyDismissal];
}

- (void)notifyDismissal
{
    [_summaryLoader cancel];
    dispatch_block_t handler = self.dismissalHandler;
    self.dismissalHandler = nil;
    if (handler) handler();
}

- (void)actionTapped:(UIControl *)sender
{
    WQMAppAction action = (WQMAppAction)sender.tag;
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    void (^handler)(WQMAppAction) = self.actionHandler;
    [self dismissViewControllerAnimated:YES completion:^{
        [self notifyDismissal];
        if (handler) handler(action);
    }];
    if (self.willDismissHandler) self.willDismissHandler(self.transitionCoordinator);
}

@end
