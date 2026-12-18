#import "WQMAppIconView.h"
#import "WQMAppIconService.h"
#import "WQMTheme.h"

@implementation WQMAppIconView {
    UIImageView *_imageView;
    UIView *_skeleton;
    CAGradientLayer *_shimmer;
    NSString *_bundleIdentifier;
    NSString *_displayName;
}

- (instancetype)initWithSide:(CGFloat)side
{
    self = [super initWithFrame:CGRectMake(0, 0, side, side)];
    if (!self) return nil;
    _cornerRatio = 0.235;
    self.userInteractionEnabled = NO;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _imageView = [UIImageView new];
    _imageView.contentMode = UIViewContentModeScaleAspectFill;
    _imageView.layer.cornerCurve = kCACornerCurveContinuous;
    _imageView.clipsToBounds = YES;
    _imageView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_imageView];
    [NSLayoutConstraint activateConstraints:@[
        [_imageView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_imageView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_imageView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_imageView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    if (side > 0) {
        [NSLayoutConstraint activateConstraints:@[[self.widthAnchor constraintEqualToConstant:side],
                                                  [self.heightAnchor constraintEqualToConstant:side]]];
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconResolved:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconSourcesChanged:)
                                               name:WQMAppIconSourcesDidChangeNotification object:nil];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(appearanceChanged)];
    self.isAccessibilityElement = NO;
    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIImage *)image
{
    return _imageView.image;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat radius = round(MIN(self.bounds.size.width, self.bounds.size.height) * _cornerRatio);
    _imageView.layer.cornerRadius = radius;
    if (_skeleton) {
        _skeleton.layer.cornerRadius = radius;
        _shimmer.frame = _skeleton.bounds;
    }
}

- (void)setBorderWidth:(CGFloat)borderWidth
{
    _borderWidth = borderWidth;
    _imageView.layer.borderWidth = borderWidth;
    [self updateBorderColor];
}

- (void)setBorderColor:(UIColor *)borderColor
{
    _borderColor = borderColor;
    [self updateBorderColor];
}

/// Light/dark changed: the border and skeleton colours are re-taken, and a
/// letter tile (whose colours are baked into its bitmap) is shown again so
/// it is re-rendered for the new appearance. A real icon is left alone.
- (void)appearanceChanged
{
    [self updateBorderColor];
    [self updateSkeletonColors];
    if (!_bundleIdentifier.length) {
        if (_displayName.length) {
            [self showBundleIdentifier:nil displayName:_displayName];
        }
        return;
    }
    if ([WQMAppIconService iconStateForBundleIdentifier:_bundleIdentifier] ==
        WQMAppIconStateReady) return;
    [self showBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

/// Coming back into a window (returning to the tab or page) asks again for
/// an icon that is not ready. Cancelling pending requests when a page
/// leaves used to strand the visible skeleton/letter tile for good: the
/// request was gone and nothing ever re-asked.
- (void)didMoveToWindow
{
    [super didMoveToWindow];
    if (!self.window || !_bundleIdentifier.length) return;
    if ([WQMAppIconService iconStateForBundleIdentifier:_bundleIdentifier] ==
        WQMAppIconStateReady) return;
    [self showBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

- (void)updateBorderColor
{
    _imageView.layer.borderColor = [_borderColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)setCornerRatio:(CGFloat)cornerRatio
{
    _cornerRatio = cornerRatio;
    [self setNeedsLayout];
}

#pragma mark Showing

- (void)showBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    _bundleIdentifier = [bundleIdentifier copy];
    _imageView.contentMode = UIViewContentModeScaleAspectFill;
    _displayName = [displayName copy];
    [_imageView.layer removeAnimationForKey:@"wqm.arrive"];
    if (!bundleIdentifier.length) {
        _imageView.image = displayName.length ? [WQMAppIconService iconForBundleIdentifier:nil displayName:displayName] : nil;
        [self hideSkeletonAnimated:NO];
        return;
    }
    WQMAppIconState state = [WQMAppIconService iconStateForBundleIdentifier:bundleIdentifier];
    if (state == WQMAppIconStateLoading && _showsLoadingPlaceholder) {
        _imageView.image = nil;
        [self showSkeleton];
    } else {
        _imageView.image = [WQMAppIconService iconForBundleIdentifier:bundleIdentifier displayName:displayName];
        [self hideSkeletonAnimated:NO];
    }
    // Asked for only while it is being looked up (the service drops repeats); the answer comes
    // through the notification.
    if (state == WQMAppIconStateLoading) [WQMAppIconService requestIconForBundleIdentifier:bundleIdentifier displayName:displayName];
}

- (void)showImage:(UIImage *)image contentMode:(UIViewContentMode)contentMode
{
    _bundleIdentifier = nil;
    _displayName = nil;
    [_imageView.layer removeAnimationForKey:@"wqm.arrive"];
    [self hideSkeletonAnimated:NO];
    _imageView.contentMode = contentMode;
    _imageView.image = image;
}

/// The icon subscription sources changed and letter tiles were dropped:
/// ask again for this app, so the new sources get to match it (a real icon
/// already showing is left alone by the state check in show).
- (void)iconSourcesChanged:(NSNotification *)notification
{
    if (!_bundleIdentifier.length) return;
    if ([WQMAppIconService iconStateForBundleIdentifier:_bundleIdentifier] ==
        WQMAppIconStateReady) return;
    [self showBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

/// Every icon view hears every arrival: compare, then only for this one fetch and assign.
- (void)iconResolved:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (!_bundleIdentifier.length || ![bundleIdentifier isEqualToString:_bundleIdentifier]) return;
    UIImage *image = [WQMAppIconService iconForBundleIdentifier:_bundleIdentifier displayName:_displayName];
    // Still loading (a transient failure whose retry interval has now
    // passed, woken by the service): ask again without disturbing what is
    // showing. The service ignores the ask while a lookup is running or
    // the retry is not due.
    if ([WQMAppIconService iconStateForBundleIdentifier:_bundleIdentifier] ==
        WQMAppIconStateLoading) {
        [WQMAppIconService requestIconForBundleIdentifier:_bundleIdentifier
                                              displayName:_displayName];
    }
    if (image == _imageView.image) return;
    BOOL fromSkeleton = _skeleton && !_skeleton.hidden;
    _imageView.image = image;
    BOOL play = self.window != nil;
    [self hideSkeletonAnimated:play];
    if (play) [self playArrival:fromSkeleton];
}

#pragma mark Placeholder

- (void)showSkeleton
{
    if (!_skeleton) {
        _skeleton = [UIView new];
        _skeleton.layer.cornerCurve = kCACornerCurveContinuous;
        _skeleton.clipsToBounds = YES;
        _skeleton.userInteractionEnabled = NO;
        _skeleton.translatesAutoresizingMaskIntoConstraints = NO;
        _shimmer = [CAGradientLayer layer];
        _shimmer.startPoint = CGPointMake(0, 0.5);
        _shimmer.endPoint = CGPointMake(1, 0.5);
        _shimmer.locations = @[@0.3, @0.5, @0.7];
        [_skeleton.layer addSublayer:_shimmer];
        [self addSubview:_skeleton];
        [NSLayoutConstraint activateConstraints:@[
            [_skeleton.leadingAnchor constraintEqualToAnchor:_imageView.leadingAnchor],
            [_skeleton.trailingAnchor constraintEqualToAnchor:_imageView.trailingAnchor],
            [_skeleton.topAnchor constraintEqualToAnchor:_imageView.topAnchor],
            [_skeleton.bottomAnchor constraintEqualToAnchor:_imageView.bottomAnchor],
        ]];
        // Gradient colours do not follow light and dark by themselves.
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateSkeletonColors)];
    }
    [_skeleton.layer removeAllAnimations];
    _skeleton.hidden = NO;
    _skeleton.alpha = 1;
    [self updateSkeletonColors];
    [_shimmer removeAnimationForKey:@"wqm.shimmer"];
    if (WQMTheme.shouldReduceMotion) return;   // a still placeholder
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = @[@-0.6, @-0.4, @-0.2];
    sweep.toValue = @[@1.2, @1.4, @1.6];
    sweep.duration = 1.3;
    sweep.repeatCount = HUGE_VALF;
    [_shimmer addAnimation:sweep forKey:@"wqm.shimmer"];
}

- (void)hideSkeletonAnimated:(BOOL)animated
{
    if (!_skeleton || _skeleton.hidden) return;
    if (!animated) {
        [_shimmer removeAnimationForKey:@"wqm.shimmer"];
        _skeleton.hidden = YES;
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{
        self->_skeleton.alpha = 0;
    } completion:^(BOOL finished) {
        if (!finished || self->_skeleton.alpha > 0) return;
        [self->_shimmer removeAnimationForKey:@"wqm.shimmer"];
        self->_skeleton.hidden = YES;
        self->_skeleton.alpha = 1;
    }];
}

- (void)updateSkeletonColors
{
    if (!_skeleton) return;
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *base = [UIColor colorWithWhite:dark ? 0.16 : 0.91 alpha:1];
    UIColor *light = [UIColor colorWithWhite:dark ? 0.22 : 0.965 alpha:1];
    _shimmer.colors = @[(id)base.CGColor, (id)light.CGColor, (id)base.CGColor];
    _skeleton.backgroundColor = base;
}

/// The real icon arriving: a pop from the placeholder (92% → 102% → 100% with a fade), or a short
/// fade over the letter tile. Reduce Motion: the fade alone.
- (void)playArrival:(BOOL)fromSkeleton
{
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = fromSkeleton ? @0 : @0.35;
    fade.toValue = @1;
    if (WQMTheme.shouldReduceMotion || !fromSkeleton) {
        fade.duration = 0.2;
        [_imageView.layer addAnimation:fade forKey:@"wqm.arrive"];
        return;
    }
    CAKeyframeAnimation *scale = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    scale.values = @[@0.92, @1.02, @1.0];
    scale.keyTimes = @[@0, @0.7, @1];
    CAAnimationGroup *arrive = [CAAnimationGroup animation];
    arrive.animations = @[fade, scale];
    arrive.duration = 0.35;
    arrive.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
    [_imageView.layer addAnimation:arrive forKey:@"wqm.arrive"];
}

@end
