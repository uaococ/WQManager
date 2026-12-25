#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"

@interface WQMBannerWindow : UIWindow
@end

static BOOL WQMBannerHidesSpinner(void) { return NO; }

@implementation WQMBannerWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *view = [super hitTest:point withEvent:event];
    if (view == self || view == self.rootViewController.view) return nil;
    return view;
}

@end

@interface WQMLongOperationBanner ()

@property (nonatomic, strong, nullable) WQMBannerWindow *window;
@property (nonatomic, strong, nullable) UIView *capsule;
@property (nonatomic, strong, nullable) UIView *headerView;
@property (nonatomic, strong, nullable) UIView *detailView;
@property (nonatomic, strong, nullable) UIActivityIndicatorView *spinner;
@property (nonatomic, strong, nullable) UILabel *titleLabel;
@property (nonatomic, strong, nullable) UILabel *statusLabel;
@property (nonatomic, strong, nullable) UIButton *stopButton;
@property (nonatomic, strong, nullable) UIButton *collapseButton;
@property (nonatomic, strong, nullable) NSLayoutConstraint *detailTopConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *detailBottomConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *detailHeightConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *expandedWidthConstraint;
@property (nonatomic, copy, nullable) NSString *titleText;
@property (nonatomic, copy, nullable) NSString *statusText;
@property (nonatomic, copy, nullable) void (^cancelHandler)(void);
@property (nonatomic, readwrite, getter=isBusy) BOOL busy;
@property (nonatomic) NSUInteger presentationGeneration;
@property (nonatomic) BOOL expanded;
@property (nonatomic) BOOL stopping;
@property (nonatomic) BOOL quiet;
/// Set by the atomic claim in +tryStartOperation… until the capsule is
/// actually shown, so the entrance still plays for a claimed banner.
@property (nonatomic) BOOL claimedPendingShow;

@end

@implementation WQMLongOperationBanner

+ (BOOL)tryStartOperationWithTitle:(NSString *)title
                            status:(NSString *)status
                     cancelHandler:(void (^)(void))cancelHandler
{
    // Claim first, atomically: checking isBusy and showing later (the
    // show hops to the main queue) let two callers both pass the check.
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    @synchronized (banner) {
        if (banner.isBusy) return NO;
        banner.busy = YES;
        banner.quiet = NO;
        banner.claimedPendingShow = YES;
    }
    [banner showWithTitle:title status:status cancelHandler:cancelHandler];
    return YES;
}

+ (BOOL)tryClaimQuietOperation
{
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    @synchronized (banner) {
        if (banner.isBusy) return NO;
        banner.busy = YES;
        banner.quiet = YES;
        return YES;
    }
}

- (void)releaseQuietOperation
{
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self releaseQuietOperation]; });
        return;
    }
    @synchronized (self) {
        if (!self.quiet) return;
        self.quiet = NO;
        self.busy = NO;
    }
}

+ (BOOL)startOperationWithTitle:(NSString *)title
                         status:(NSString *)status
                  cancelHandler:(void (^)(void))cancelHandler
{
    if ([self tryStartOperationWithTitle:title status:status cancelHandler:cancelHandler]) return YES;
    [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                     message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
    return NO;
}

+ (instancetype)shared
{
    static WQMLongOperationBanner *banner;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ banner = [WQMLongOperationBanner new]; });
    return banner;
}

- (void)showWithTitle:(NSString *)title status:(NSString *)status
{
    [self showWithTitle:title status:status cancelHandler:nil];
}

- (void)showWithTitle:(NSString *)title
               status:(NSString *)status
        cancelHandler:(void (^)(void))cancelHandler
{
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showWithTitle:title status:status cancelHandler:cancelHandler];
        });
        return;
    }
    self.presentationGeneration += 1;
    self.titleText = title ?: @"";
    self.statusText = status ?: @"";
    self.cancelHandler = cancelHandler;
    if (![self ensureWindow]) {
        // No scene to show in: give the claim back instead of holding
        // the gate forever with nothing on screen.
        @synchronized (self) {
            if (self.claimedPendingShow) {
                self.claimedPendingShow = NO;
                self.busy = NO;
            }
        }
        return;
    }

    BOOL wasHidden = !self.busy || self.claimedPendingShow;
    self.claimedPendingShow = NO;
    self.busy = YES;
    self.quiet = NO;
    self.stopping = NO;
    self.stopButton.enabled = YES;
    self.stopButton.hidden = (cancelHandler == nil);
    self.collapseButton.hidden = NO;
    self.window.hidden = NO;
    [self.window.rootViewController.view bringSubviewToFront:self.capsule];
    [self refreshLabels];
    if (!WQMBannerHidesSpinner()) [self.spinner startAnimating];
    [self.window layoutIfNeeded];

    if (wasHidden) {
        [self resetExpandedState];
        self.capsule.alpha = 0;
        if (UIAccessibilityIsReduceMotionEnabled()) {
            // Fade in place. The slide's start offset must not be left behind here, or the
            // capsule stays 70pt too low, over the tab bar.
            self.capsule.transform = CGAffineTransformIdentity;
            [UIView animateWithDuration:0.2 animations:^{ self.capsule.alpha = 1; }];
        } else {
            self.capsule.transform = CGAffineTransformMakeTranslation(0, 70);
            [UIView animateWithDuration:0.34 delay:0
                 usingSpringWithDamping:0.86 initialSpringVelocity:0.4
                                options:UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                self.capsule.transform = CGAffineTransformIdentity;
                self.capsule.alpha = 1;
            } completion:nil];
        }
    }
}

- (void)updateStatus:(NSString *)status
{
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateStatus:status]; });
        return;
    }
    self.statusText = status ?: @"";
    if (self.busy && !self.quiet) [self refreshLabels];
}

- (void)hide
{
    [self hideWithCompletion:nil];
}

- (void)hideWithCompletion:(void (^)(void))completion
{
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self hideWithCompletion:completion]; });
        return;
    }
    BOOL ownsGate = NO;
    @synchronized (self) {
        // A quiet claim owns the gate without a capsule; hide() is not
        // its owner and must not free the gate under it. Only
        // -releaseQuietOperation ends a quiet claim.
        if (self.busy && !self.quiet) {
            ownsGate = YES;
            self.busy = NO;
            self.claimedPendingShow = NO;
        }
    }
    if (!ownsGate) {
        if (completion) completion();
        return;
    }
    NSUInteger generation = self.presentationGeneration;
    [self animateOutWithCompletion:^{
        if (generation != self.presentationGeneration) { if (completion) completion(); return; }
        self.window.hidden = YES;
        [self.spinner stopAnimating];
        self.cancelHandler = nil;
        [self resetExpandedState];
        if (completion) completion();
    }];
}

- (BOOL)ensureWindow
{
    if (self.window && self.window.windowScene) return YES;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:UIWindowScene.class]) continue;
        if (candidate.activationState == UISceneActivationStateForegroundActive ||
            candidate.activationState == UISceneActivationStateForegroundInactive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) return NO;

    WQMBannerWindow *window = [[WQMBannerWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelStatusBar + 1;
    window.backgroundColor = UIColor.clearColor;
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    window.rootViewController = root;

    UIView *capsule = [UIView new];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.backgroundColor = UIColor.whiteColor;
    capsule.layer.cornerRadius = 22;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    capsule.layer.borderWidth = 0.5;
    capsule.layer.borderColor = [UIColor.blackColor colorWithAlphaComponent:0.12].CGColor;
    capsule.layer.shadowColor = UIColor.blackColor.CGColor;
    capsule.layer.shadowOpacity = 0.14;
    capsule.layer.shadowRadius = 10;
    capsule.layer.shadowOffset = CGSizeMake(0, 3);
    capsule.clipsToBounds = NO;
    capsule.isAccessibilityElement = YES;
    capsule.accessibilityTraits = UIAccessibilityTraitButton;
    capsule.accessibilityIdentifier = @"operation.banner";

    UIView *header = [UIView new];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [capsule addSubview:header];

    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    spinner.color = UIColor.blackColor;
    spinner.hidesWhenStopped = NO;
    spinner.userInteractionEnabled = NO;
    [header addSubview:spinner];

    UILabel *titleLabel = [UILabel new];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    titleLabel.textColor = UIColor.blackColor;
    titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
    titleLabel.numberOfLines = 0;
    titleLabel.userInteractionEnabled = NO;
    [titleLabel setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh
                                                forAxis:UILayoutConstraintAxisHorizontal];
    [header addSubview:titleLabel];

    UIView *detail = [UIView new];
    detail.translatesAutoresizingMaskIntoConstraints = NO;
    detail.alpha = 0;
    [capsule addSubview:detail];

    UILabel *statusLabel = [UILabel new];
    statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    statusLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    statusLabel.textColor = UIColor.blackColor;
    statusLabel.numberOfLines = 0;
    statusLabel.lineBreakMode = NSLineBreakByWordWrapping;
    [detail addSubview:statusLabel];

    UIButtonConfiguration *stopConfig = [UIButtonConfiguration borderedButtonConfiguration];
    stopConfig.title = WQML(@"STOP", @"停止");
    stopConfig.baseForegroundColor = UIColor.systemRedColor;
    stopConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    UIButton *stopButton = [UIButton buttonWithConfiguration:stopConfig primaryAction:nil];
    stopButton.translatesAutoresizingMaskIntoConstraints = NO;
    [stopButton addTarget:self action:@selector(handleStop) forControlEvents:UIControlEventTouchUpInside];
    [detail addSubview:stopButton];

    UIButtonConfiguration *collapseConfig = [UIButtonConfiguration plainButtonConfiguration];
    collapseConfig.title = WQML(@"COLLAPSE", @"收起");
    collapseConfig.baseForegroundColor = UIColor.blackColor;
    collapseConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 10, 6, 4);
    UIButton *collapseButton = [UIButton buttonWithConfiguration:collapseConfig primaryAction:nil];
    collapseButton.translatesAutoresizingMaskIntoConstraints = NO;
    [collapseButton addTarget:self action:@selector(collapseTapped)
             forControlEvents:UIControlEventTouchUpInside];
    [detail addSubview:collapseButton];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                         action:@selector(headerTapped)];
    [header addGestureRecognizer:tap];

    [root.view addSubview:capsule];

    NSLayoutConstraint *detailTop = [detail.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:0];
    NSLayoutConstraint *detailBottom = [detail.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor constant:0];
    NSLayoutConstraint *detailHeight = [detail.heightAnchor constraintEqualToConstant:0];
    [NSLayoutConstraint activateConstraints:@[
        // Bottom, centred above the tab bar, like the toast: at the top it
        // covered the navigation bar. Expanding grows upward.
        [capsule.bottomAnchor constraintEqualToAnchor:root.view.safeAreaLayoutGuide.bottomAnchor constant:-84],
        [capsule.centerXAnchor constraintEqualToAnchor:root.view.centerXAnchor],
        [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:root.view.leadingAnchor constant:16],
        [capsule.trailingAnchor constraintLessThanOrEqualToAnchor:root.view.trailingAnchor constant:-16],

        [header.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:capsule.topAnchor],
        [header.heightAnchor constraintGreaterThanOrEqualToConstant:44],

        [spinner.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:14],
        [spinner.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [spinner.widthAnchor constraintEqualToConstant:20],
        [spinner.heightAnchor constraintEqualToConstant:20],

        [titleLabel.leadingAnchor constraintEqualToAnchor:spinner.trailingAnchor constant:10],
        [titleLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [titleLabel.topAnchor constraintGreaterThanOrEqualToAnchor:header.topAnchor constant:10],
        [titleLabel.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor constant:-10],
        [titleLabel.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],

        [detail.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:16],
        [detail.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-16],
        detailTop,
        detailBottom,
        detailHeight,

        [statusLabel.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [statusLabel.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],
        [statusLabel.topAnchor constraintEqualToAnchor:detail.topAnchor],

        [stopButton.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [stopButton.topAnchor constraintEqualToAnchor:statusLabel.bottomAnchor constant:10],
        [stopButton.heightAnchor constraintEqualToConstant:32],

        [collapseButton.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],
        [collapseButton.centerYAnchor constraintEqualToAnchor:stopButton.centerYAnchor],
        [collapseButton.heightAnchor constraintEqualToConstant:32],

    ]];

    NSLayoutConstraint *detailContentBottom =
        [detail.bottomAnchor constraintEqualToAnchor:stopButton.bottomAnchor];
    detailContentBottom.priority = UILayoutPriorityRequired - 1;
    detailContentBottom.active = YES;

    window.hidden = YES;
    self.window = window;
    self.capsule = capsule;
    self.headerView = header;
    self.detailView = detail;
    self.spinner = spinner;
    self.titleLabel = titleLabel;
    self.statusLabel = statusLabel;
    self.stopButton = stopButton;
    self.collapseButton = collapseButton;
    self.detailTopConstraint = detailTop;
    self.detailBottomConstraint = detailBottom;
    self.detailHeightConstraint = detailHeight;
    self.capsule.alpha = 0;
    return YES;
}

- (void)refreshLabels
{
    NSString *title = self.titleText ?: @"";
    NSString *status = self.statusText ?: @"";
    self.titleLabel.text = title;
    self.statusLabel.text = status.length ? status : WQML(@"PREPARING", @"准备中…");
    [self refreshAccessibility];
}

- (void)refreshAccessibility
{
    self.capsule.accessibilityLabel = self.titleText ?: @"";
    self.capsule.accessibilityValue = self.statusText ?: @"";
    self.headerView.accessibilityHint = self.expanded
        ? WQML(@"COLLAPSE", @"收起")
        : WQML(@"LONG_OPERATION_TAP_HINT", @"轻点查看详情");
}

- (void)headerTapped
{
    if (!self.busy) return;
    [self setExpanded:!self.expanded animated:YES];
}

- (void)collapseTapped
{
    [self setExpanded:NO animated:YES];
}

- (void)handleStop
{
    if (self.stopping) return;
    void (^cancel)(void) = self.cancelHandler;
    if (!cancel) return;
    self.stopping = YES;
    self.stopButton.enabled = NO;
    [self updateStatus:WQML(@"STOPPING", @"正在停止…")];
    cancel();
}

- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated
{
    if (self.expanded == expanded) return;
    self.expanded = expanded;

    if (expanded) {
        CGFloat available = self.capsule.superview.bounds.size.width - 32.0;
        CGFloat wanted = MIN(360.0, available);
        NSLayoutConstraint *width = [self.capsule.widthAnchor constraintEqualToConstant:wanted];
        width.priority = UILayoutPriorityRequired - 1;
        width.active = YES;
        self.expandedWidthConstraint = width;
        self.detailHeightConstraint.active = NO;
        self.detailTopConstraint.constant = 6;
        self.detailBottomConstraint.constant = -14;
    } else {
        self.detailTopConstraint.constant = 0;
        self.detailBottomConstraint.constant = 0;
        self.detailHeightConstraint.active = YES;
        self.expandedWidthConstraint.active = NO;
        self.expandedWidthConstraint = nil;
    }

    void (^updates)(void) = ^{
        self.detailView.alpha = expanded ? 1 : 0;
        [self.window layoutIfNeeded];
    };

    [self refreshAccessibility];
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        updates();
        return;
    }
    [UIView animateWithDuration:0.38 delay:0
         usingSpringWithDamping:0.82 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:updates completion:nil];
}

- (void)resetExpandedState
{
    self.expanded = NO;
    self.stopping = NO;
    self.detailTopConstraint.constant = 0;
    self.detailBottomConstraint.constant = 0;
    self.detailHeightConstraint.active = YES;
    self.expandedWidthConstraint.active = NO;
    self.expandedWidthConstraint = nil;
    self.detailView.alpha = 0;
    self.stopButton.enabled = YES;
    [self.window layoutIfNeeded];
}

- (void)animateOutWithCompletion:(void (^)(void))completion
{
    if (UIAccessibilityIsReduceMotionEnabled()) {
        self.capsule.alpha = 0;
        self.capsule.transform = CGAffineTransformIdentity;
        if (completion) completion();
        return;
    }
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.capsule.alpha = 0;
        self.capsule.transform = CGAffineTransformMakeTranslation(0, 60);
    } completion:^(__unused BOOL finished) {
        self.capsule.transform = CGAffineTransformIdentity;
        if (completion) completion();
    }];
}

@end
