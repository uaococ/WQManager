//
//  AppDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "AppDelegate.h"
#import "WQMBackupStore.h"
#import "WQMPerfProbe.h"
#import "WQMExtraTools.h"
#import "WQMAppIconService.h"

@interface AppDelegate ()

@end

@implementation AppDelegate


- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // Scan experiments, only in timing builds and only when asked for (docs/SCAN_INDEX_PLAN.md §8).
    WQMPerfProbeRunIfRequested();
    // Saved blobswap tokens are re-consumed so covered paths open fast.
    [WQMExtraTools consumeSavedTokens];
    // Cold launch: pick up icons added to the subscription sources since the
    // last launch. Once per process; foreground returns do not re-download.
    [WQMAppIconService refreshIconSourcesOnLaunch];
    return YES;
}



#pragma mark - UISceneSession lifecycle


- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    // Called when a new scene session is being created.
    // Use this method to select a configuration to create the new scene with.
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}


- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    // Called when the user discards a scene session.
    // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
    // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
}


@end
