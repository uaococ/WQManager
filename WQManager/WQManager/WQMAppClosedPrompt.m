#import "WQMAppClosedPrompt.h"
#import "WQAccess.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import <UIKit/UIKit.h>

@implementation WQMAppClosedPrompt

+ (void)confirmClosedForApps:(NSDictionary<NSString *, NSString *> *)names
                     proceed:(void (^)(NSSet<NSString *> *confirmedClosed))proceed
                      cancel:(dispatch_block_t)cancel
{
    NSMutableSet<NSString *> *unknown = [NSMutableSet new];
    NSMutableArray<NSString *> *labels = [NSMutableArray new];
    for (NSString *bundleIdentifier in [names.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (!bundleIdentifier.length || wq_app_run_state(bundleIdentifier) != WQAppRunStateUnknown) continue;
        [unknown addObject:bundleIdentifier];
        NSString *name = names[bundleIdentifier];
        [labels addObject:name.length ? name : bundleIdentifier];
    }
    if (!unknown.count) {
        proceed([NSSet set]);
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"APP_STATE_UNKNOWN_TITLE", @"无法确认 App 是否已关闭")
                         message:[NSString stringWithFormat:
                                  WQML(@"APP_STATE_UNKNOWN_MESSAGE",
                                       @"系统没有告诉 WQManager 这些 App 是否在运行：%@。\n\n请在多任务界面把它们完全关闭，再继续。"),
                                  [labels componentsJoinedByString:WQML(@"LIST_SEPARATOR", @"、")]]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { if (cancel) cancel(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"APP_STATE_UNKNOWN_CONTINUE", @"已关闭，继续")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { proceed([unknown copy]); }]];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

+ (void)confirmClosedForContainerApps:(NSDictionary<NSString *, NSString *> *)names
                              proceed:(void (^)(BOOL confirmedClosed))proceed
                               cancel:(dispatch_block_t)cancel
{
    NSMutableDictionary<NSString *, NSString *> *listed = [NSMutableDictionary new];
    for (NSString *bundleIdentifier in names) {
        if (bundleIdentifier.length) listed[bundleIdentifier] = names[bundleIdentifier];
    }
    if (listed.count) {
        [self confirmClosedForApps:listed proceed:^(NSSet<NSString *> *confirmedClosed) {
            proceed(confirmedClosed.count > 0);
        } cancel:cancel];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"APP_STATE_UNKNOWN_TITLE", @"无法确认 App 是否已关闭")
                         message:WQML(@"APP_STATE_UNKNOWN_OWNERS_MESSAGE",
                                      @"无法确定哪些 App 在使用这个共享容器。\n\n请在多任务界面关闭可能用到它的 App，再继续。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { if (cancel) cancel(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"APP_STATE_UNKNOWN_CONTINUE", @"已关闭，继续")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { proceed(YES); }]];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

@end
