#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"

@implementation WQMAlertPresenter

+ (UIWindow *)applicationWindow
{
    UIWindowScene *fallbackScene = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (!fallbackScene) fallbackScene = windowScene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow && window.windowLevel <= UIWindowLevelAlert) return window;
        }
    }
    for (UIWindow *window in fallbackScene.windows) {
        if (window.rootViewController && window.windowLevel <= UIWindowLevelAlert) return window;
    }
    return nil;
}

+ (UIViewController *)deepestViewController:(UIViewController *)controller
{
    while (controller.presentedViewController) {
        controller = controller.presentedViewController;
    }
    if ([controller isKindOfClass:UITabBarController.class]) {
        UIViewController *selected = ((UITabBarController *)controller).selectedViewController;
        if (selected) return [self deepestViewController:selected];
    }
    if ([controller isKindOfClass:UINavigationController.class]) {
        UIViewController *top = ((UINavigationController *)controller).topViewController;
        if (top) return [self deepestViewController:top];
    }
    return controller;
}

+ (UIViewController *)topViewController
{
    UIWindow *window = [self applicationWindow];
    if (!window.rootViewController) return nil;
    return [self deepestViewController:window.rootViewController];
}

+ (void)presentViewController:(UIViewController *)viewController
                     animated:(BOOL)animated
                   completion:(void (^)(void))completion
{
    UIViewController *top = [self topViewController];
    if (!top || !top.view.window) {
        top = [self applicationWindow].rootViewController;
    }
    if (!top) {
        if (completion) completion();
        return;
    }
    if (top.presentedViewController) {
        top = [self deepestViewController:top.presentedViewController];
    }
    [top presentViewController:viewController animated:animated completion:completion];
}

+ (void)presentAlertWithTitle:(NSString *)title message:(NSString *)message
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}


+ (void)showToast:(NSString *)message
{
    UIWindow *window = [self applicationWindow];
    if (!window || !message.length) return;
    for (UIView *old in window.subviews) {
        if (old.tag == 0x57514D54) [old removeFromSuperview];
    }
    UIView *capsule = [UIView new];
    capsule.tag = 0x57514D54;
    capsule.backgroundColor = UIColor.whiteColor;
    capsule.layer.cornerRadius = 18;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    capsule.layer.borderWidth = 0.5;
    capsule.layer.borderColor = [UIColor.blackColor colorWithAlphaComponent:0.12].CGColor;
    capsule.layer.shadowColor = UIColor.blackColor.CGColor;
    capsule.layer.shadowOpacity = 0.14;
    capsule.layer.shadowRadius = 10;
    capsule.layer.shadowOffset = CGSizeMake(0, 3);
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.alpha = 0;
    capsule.transform = CGAffineTransformMakeTranslation(0, 12);
    capsule.userInteractionEnabled = NO;
    UILabel *label = [UILabel new];
    label.text = message;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    label.textColor = UIColor.blackColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [capsule addSubview:label];
    [window addSubview:capsule];
    UILayoutGuide *guide = window.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:capsule.topAnchor constant:9],
        [label.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor constant:-9],
        [label.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:18],
        [label.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-18],
        // Bottom, above the tab bar, centred: at the top it covered
        // the navigation bar buttons.
        [capsule.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-84],
        [capsule.centerXAnchor constraintEqualToAnchor:guide.centerXAnchor],
        [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:guide.leadingAnchor constant:24],
        [capsule.trailingAnchor constraintLessThanOrEqualToAnchor:guide.trailingAnchor constant:-24],
    ]];
    [UIView animateWithDuration:0.25 animations:^{
        capsule.alpha = 1;
        capsule.transform = CGAffineTransformIdentity;
    } completion:^(__unused BOOL finished) {
        [UIView animateWithDuration:0.3 delay:1.4 options:UIViewAnimationOptionCurveEaseIn
                         animations:^{ capsule.alpha = 0; }
                         completion:^(__unused BOOL done) { [capsule removeFromSuperview]; }];
    }];
}

@end
