#import "WQMAppLauncher.h"
#import <objc/message.h>

BOOL WQMOpenAppWithBundleIdentifier(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return NO;
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (![workspaceClass respondsToSelector:defaultSel]) return NO;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, defaultSel);
    if (![workspace respondsToSelector:openSel]) return NO;
    @try {
        return ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bundleIdentifier);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}
