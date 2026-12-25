//
//  WQMAppIconService.h
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMAppIconDidResolveNotification;
/// The icon subscription sources changed: letter tiles were dropped, so a
/// list showing one should ask for its icon again.
extern NSNotificationName const WQMAppIconSourcesDidChangeNotification;
extern NSString *const WQMAppIconBundleIdentifierKey;

/// Where an app's icon stands, so a list can tell a loading icon from a final letter tile.
typedef NS_ENUM(NSInteger, WQMAppIconState) {
    /// The local lookup or the App Store artwork fetch is still running.
    WQMAppIconStateLoading = 0,
    /// The real icon is in memory.
    WQMAppIconStateReady,
    /// There is no icon to be had (sideloaded, delisted): the letter tile is final.
    WQMAppIconStateUnavailable,
};

@interface WQMAppIconService : NSObject

+ (UIImage *)iconForBundleIdentifier:(NSString *_Nullable)bundleIdentifier
                         displayName:(NSString *_Nullable)displayName;
+ (void)requestIconForBundleIdentifier:(NSString *_Nullable)bundleIdentifier
                           displayName:(NSString *_Nullable)displayName;
+ (WQMAppIconState)iconStateForBundleIdentifier:(NSString *_Nullable)bundleIdentifier;
/// Icons of these apps made ready on disk in the background, at the lowest priority (behind
/// any icon a screen asks for), so any page later finds them without resolving them again.
+ (void)prewarmIconsForBundleIdentifiers:(NSArray<NSString *> *)bundleIdentifiers;
+ (void)cancelPendingRequests;
+ (void)clearCache;
/// Icon subscription sources (AltStore/SideStore source JSON URLs) the user
/// added in Settings, in matching order.
+ (NSArray<NSString *> *)iconSourceURLs;
+ (void)setIconSourceURLs:(NSArray<NSString *> *)urls;
/// Cold launch only: re-download every icon source once for this process and,
/// when all of them read cleanly, drop remembered misses and letter tiles so
/// icons added since the last launch match without waiting out the miss
/// record. Returning from the background does not call this.
+ (void)refreshIconSourcesOnLaunch;
/// Settings manual refresh: on success also evict cached icons so stale
/// source icons are re-fetched.
+ (void)refreshIconSourcesManuallyWithCompletion:(void (^)(BOOL success))completion;

@end

NS_ASSUME_NONNULL_END
