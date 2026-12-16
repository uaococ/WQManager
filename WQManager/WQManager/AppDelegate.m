//
//  AppDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "AppDelegate.h"
#import "WQMFixtureNames.h"
#import "WQMBackupStore.h"
#import "WQMContainerOverviewService.h"
#import "WQMPerfProbe.h"
#import "WQMExtraTools.h"
#import "WQMAppIconService.h"
#if DEBUG
#import "WQAppsSupport.h"
#endif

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
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        ([WQMBackupStore allBackups].count == 0 || getenv("WQM_UI_RESEED_BACKUPS"))) {
        [self seedBackupFixtures];
    }
#endif
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"WQMContainerReport"]) {
        // Evidence probe for a signed device install: builds the container
        // overview once at launch so Caches/container-report.json exists even if
        // the screen was never opened. No effect unless the key is set.
        [[WQMContainerOverviewService new] buildWithCancellation:nil progress:nil
                                                      completion:^(WQMContainerOverviewResult *result) {}];
    }
    return YES;
}


#if DEBUG
- (void)seedBackupFixtures
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [WQMBackupStore backupRoot];
    NSDate *now = NSDate.date;
    NSMutableArray<NSArray *> *fixtures = [@[
        @[@"社交", @"com.example.social", @"快速备份", @"quick", @(6442450944ULL), @0, @(-2)],
        @[@"社交", @"com.example.social", @"快速备份", @"quick", @(6442450944ULL), @4, @(-14)],
        @[@"社交", @"com.example.social", @"完整备份", @"full", @(12884901888ULL), @1, @(-26)],
        @[@"剪辑", @"com.example.editor", @"快速备份", @"quick", @(4939212390ULL), @2, @(-50)],
        @[@"短视频", @"com.example.video", @"恢复前自动安全备份", @"safety", @(3758096384ULL), @3, @(-74)],
    ] mutableCopy];
    // Older backups so a list is taller than the screen whatever an earlier run left behind.
    NSInteger extra = [NSProcessInfo.processInfo.environment[@"WQM_UI_EXTRA_BACKUPS"] integerValue];
    for (NSInteger index = 0; index < MIN(extra, 50); index++) {
        [fixtures addObject:@[@"社交", @"com.example.social", @"快速备份", @"quick", @(1073741824ULL),
                              @(5 + index), @(-(100 + index * 24))]];
    }
    for (NSArray *fixture in fixtures) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyyMMdd-HHmmss";
        NSDate *created = [now dateByAddingTimeInterval:[fixture[6] doubleValue] * 3600];
        NSString *directory = [[root stringByAppendingPathComponent:fixture[1]]
                               stringByAppendingPathComponent:[formatter stringFromDate:created]];
        NSString *documents = [directory stringByAppendingPathComponent:@"Documents"];
        [fm createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:nil];
        [@"fixture" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
                     atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *hash = WQAppsSupportTreeContentSignature(documents, NULL, NULL);
        if (!hash) continue;
        NSDictionary *manifest = @{
            @"Complete": @YES,
            @"Format": @2,
            @"BundleID": fixture[1],
            @"DisplayName": WQMFixtureName(fixture[0]),
            @"Scope": fixture[2],
            @"ScopeCode": fixture[3],
            @"Reason": fixture[2],
            @"Created": created,
            @"Parts": @[@"Documents"],
            @"PartHashes": @{@"Documents": hash},
            @"TotalBytes": fixture[4],
            @"SystemVersion": @"26.0",
        };
        [manifest writeToFile:[directory stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_BACKUP_CORRUPT_AFTER_VERIFY"] boolValue] &&
            [fixture[5] integerValue] == 0) {
            [WQMBackupStore recordContentVerifiedForPath:directory error:nil];
            [@"fixture-corrupted" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
                                  atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    }
}
#endif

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
