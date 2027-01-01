//
//  WQMAppIconService.m
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//
//  The bundle-icon fallback is compatible with the approach documented by
//  WQFiles. Scheduling, cancellation, disk caching, placeholders, and UI
//  ownership are WQManager-specific.
//

#import "WQMAppIconService.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"
#import "WQMTheme.h"
#import "WQMRenderedIconData.h"

#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>

NSNotificationName const WQMAppIconDidResolveNotification = @"WQMAppIconDidResolveNotification";
NSNotificationName const WQMAppIconSourcesDidChangeNotification = @"WQMAppIconSourcesDidChangeNotification";
NSString *const WQMAppIconBundleIdentifierKey = @"bundleIdentifier";

static const NSTimeInterval WQMAppIconDiskCacheAge = 7 * 24 * 60 * 60;
// Bounds so a hostile or broken source, or a very long-lived install, cannot
// grow the icon caches without limit. Icons are stored at 80pt, so these are
// generous for real use.
static const NSUInteger WQMAppIconMemoryCacheCostLimit = 32 * 1024 * 1024;
static const NSUInteger WQMAppIconFallbackCacheCostLimit = 8 * 1024 * 1024;
static const unsigned long long WQMAppIconDiskCacheByteLimit = 64ULL * 1024 * 1024;
static const NSUInteger WQMAppIconRemoteImageByteLimit = 8 * 1024 * 1024;
static const NSUInteger WQMAppIconSourceByteLimit = 16 * 1024 * 1024;
static const NSUInteger WQMAppIconLookupByteLimit = 2 * 1024 * 1024;
static const NSUInteger WQMAppIconRemoteMissLimit = 512;
static const NSUInteger WQMAppIconSourceEntryLimit = 10000;
static const NSUInteger WQMAppIconSourceCountLimit = 64;
static NSString *const WQMAppIconOriginLocal = @"local";
static NSString *const WQMAppIconOriginAppStore = @"appstore";
static NSString *const WQMAppIconOriginSourcePrefix = @"source:";

static BOOL WQMAppIconLooksUsable(UIImage *image);
static NSArray<NSString *> *WQMAppIconSourceURLs(void);
static void WQMAppIconFinishRemote(NSString *bundleIdentifier, NSUInteger generation);
static BOOL WQMAppIconLooksLikeKnownPlaceholder(UIImage *image);
static UIImage *WQMIconServicesIcon(NSString *bundleIdentifier);
static NSString *WQMAppIconStamp(NSString *bundleIdentifier);
static NSString *WQMAppIconDigestOfImage(UIImage *image);
static BOOL WQMAppIconIsKnownGenericPlaceholderImage(UIImage *image);
static void WQMAppIconSetMemoryImage(UIImage *image, NSString *bundleIdentifier);
static void WQMAppIconSetOrigin(NSString *bundleIdentifier, NSString *origin);
static NSString *WQMAppIconOrigin(NSString *bundleIdentifier);
static void WQMAppIconEvictIconsFromSource(NSString *sourceURL);
static void WQMAppIconEvictRemoteIcons(void);
static BOOL WQMAppIconURLIsRemote(NSURL *url);
static NSMutableSet<NSString *> *WQMAppIconFallbackIdentifiers(void);


@interface UIImage (WQMPrivateIcon)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier
                                               format:(int)format
                                                scale:(CGFloat)scale;
@end

static NSCache<NSString *, UIImage *> *WQMAppIconMemoryCache(void)
{
    static NSCache *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSCache new];
        cache.countLimit = 256;
        cache.totalCostLimit = WQMAppIconMemoryCacheCostLimit;
    });
    return cache;
}

static NSOperationQueue *WQMAppIconWorkQueue(void)
{
    static NSOperationQueue *queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = [NSOperationQueue new];
        queue.name = @"com.mumu.wqmanager.app-icons";
        queue.maxConcurrentOperationCount = 2;
        queue.qualityOfService = NSQualityOfServiceUserInitiated;
    });
    return queue;
}

/// Local lookups in flight, bundle identifier -> the generation they started
/// in. A finishing lookup only removes its own entry: after a cancel, a new
/// lookup for the same app must not lose its pending mark to the old one.
static NSMutableDictionary<NSString *, NSNumber *> *WQMAppIconPendingIdentifiers(void)
{
    static NSMutableDictionary *identifiers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ identifiers = [NSMutableDictionary new]; });
    return identifiers;
}

static NSMutableDictionary<NSString *, NSNumber *> *WQMAppIconWarmingIdentifiers(void)
{
    static NSMutableDictionary *identifiers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ identifiers = [NSMutableDictionary new]; });
    return identifiers;
}

static NSUInteger WQMAppIconImageCost(UIImage *image)
{
    CGFloat scale = MAX(image.scale, 1);
    double pixels = (double)image.size.width * scale * (double)image.size.height * scale;
    return (NSUInteger)MIN(pixels * 4, (double)NSUIntegerMax);
}

static void WQMAppIconSetMemoryImage(UIImage *image, NSString *bundleIdentifier)
{
    if (!image || !bundleIdentifier.length) return;
    [WQMAppIconMemoryCache() setObject:image
                                forKey:bundleIdentifier
                                  cost:WQMAppIconImageCost(image)];
}

static BOOL WQMAppIconURLIsRemote(NSURL *url)
{
    NSString *scheme = url.scheme.lowercaseString;
    return url.host.length > 0 &&
        ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]);
}

static NSUInteger WQMAppIconGeneration;
static CGFloat WQMAppIconRenderScale = 2.0;

static CGFloat WQMAppIconCurrentScreenScale(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            return ((UIWindowScene *)scene).screen.scale;
        }
    }
    return 3.0;
}

static NSCache<NSString *, UIImage *> *WQMAppIconFallbackCache(void)
{
    static NSCache *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSCache new];
        cache.countLimit = 128;
        cache.totalCostLimit = WQMAppIconFallbackCacheCostLimit;
    });
    return cache;
}

static NSURL *WQMAppIconDiskDirectory(void)
{
    static NSURL *directory;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fileManager = NSFileManager.defaultManager;
        NSURL *cacheRoot = [[fileManager URLsForDirectory:NSCachesDirectory
                                                 inDomains:NSUserDomainMask] firstObject];
        NSURL *managerDirectory = [cacheRoot URLByAppendingPathComponent:@"WQManager"
                                                              isDirectory:YES];
        directory = [managerDirectory URLByAppendingPathComponent:@"AppIcons"
                                                      isDirectory:YES];
        [fileManager createDirectoryAtURL:directory
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil];
    });
    return directory;
}

/// The old name replaced every unsafe character with "_", so different
/// identifiers (a/b, a_b, a:b) shared one file and could show each other's
/// icon. The new name percent-encodes the UTF-8 bytes outside [a-z0-9.-]
/// (uppercase included, so names also stay distinct on a case-insensitive
/// file system): one identifier, one file. A file stored under the old name
/// is moved over on first read, so the existing cache survives the rename.
static NSURL *WQMAppIconDiskURL(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return nil;
    NSData *bytes = [bundleIdentifier dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *raw = bytes.bytes;
    NSMutableString *safe = [NSMutableString stringWithCapacity:bytes.length];
    for (NSUInteger index = 0; index < bytes.length; index++) {
        uint8_t byte = raw[index];
        BOOL plain = (byte >= 'a' && byte <= 'z') || (byte >= '0' && byte <= '9') ||
                     byte == '.' || byte == '-';
        if (plain) [safe appendFormat:@"%c", byte];
        else [safe appendFormat:@"%%%02x", byte];
    }
    if (!safe.length || safe.length > 200) return nil;
    return [WQMAppIconDiskDirectory() URLByAppendingPathComponent:
            [safe stringByAppendingPathExtension:@"png"]];
}

static NSURL *WQMAppIconLegacyDiskURL(NSString *bundleIdentifier)
{
    NSCharacterSet *unsafe = [[NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"]
                              invertedSet];
    NSString *safe = [[bundleIdentifier componentsSeparatedByCharactersInSet:unsafe]
                      componentsJoinedByString:@"_"];
    if (!safe.length) return nil;
    return [WQMAppIconDiskDirectory() URLByAppendingPathComponent:
            [safe stringByAppendingPathExtension:@"png"]];
}

static void WQMAppIconRemoveDiskFiles(NSString *bundleIdentifier)
{
    NSURL *url = WQMAppIconDiskURL(bundleIdentifier);
    if (url) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    NSURL *legacy = WQMAppIconLegacyDiskURL(bundleIdentifier);
    if (legacy && ![legacy isEqual:url]) {
        [NSFileManager.defaultManager removeItemAtURL:legacy error:nil];
    }
}

#pragma mark - Icon origins

/// Where each cached icon came from: "local" (the system or the app bundle),
/// "appstore", or "source:<url>". Refreshing the sources may only drop
/// remote icons; a local icon is not stale because a source changed, and
/// removing one source may only drop that source's icons. Icons stored
/// before origins were recorded have no entry: a refresh drops them once
/// (they are then re-stored with an origin), a source removal leaves them,
/// because which source they came from cannot be told.
static NSMutableDictionary<NSString *, NSString *> *WQMAppIconOrigins(void)
{
    static NSMutableDictionary *origins;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *url = [WQMAppIconDiskDirectory() URLByAppendingPathComponent:@"origins.plist"];
        NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:url];
        origins = [NSMutableDictionary new];
        if ([stored isKindOfClass:NSDictionary.class]) {
            for (id key in stored) {
                if ([key isKindOfClass:NSString.class] &&
                    [stored[key] isKindOfClass:NSString.class]) {
                    origins[key] = stored[key];
                }
            }
        }
    });
    return origins;
}

static void WQMAppIconSaveOriginsSoon(void)
{
    static BOOL scheduled;
    @synchronized (WQMAppIconOrigins()) {
        if (scheduled) return;
        scheduled = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *snapshot;
        @synchronized (WQMAppIconOrigins()) {
            scheduled = NO;
            snapshot = [WQMAppIconOrigins() copy];
        }
        [snapshot writeToURL:[WQMAppIconDiskDirectory()
                              URLByAppendingPathComponent:@"origins.plist"]
                  atomically:YES];
    });
}

static NSString *WQMAppIconOrigin(NSString *bundleIdentifier)
{
    @synchronized (WQMAppIconOrigins()) { return WQMAppIconOrigins()[bundleIdentifier]; }
}

static void WQMAppIconSetOrigin(NSString *bundleIdentifier, NSString *origin)
{
    if (!bundleIdentifier.length) return;
    @synchronized (WQMAppIconOrigins()) {
        if (origin) WQMAppIconOrigins()[bundleIdentifier] = origin;
        else [WQMAppIconOrigins() removeObjectForKey:bundleIdentifier];
    }
    WQMAppIconSaveOriginsSoon();
}

#pragma mark - Disk index

// Which version of each app its stored icon was taken from (shortVersion|bundleVersion|bundle
// folder), and that it passed the placeholder checks. An icon stays until its app changes:
// no fixed age, no checks again on every read; an app no longer installed keeps its icon
// (its backups still show it).
static NSMutableDictionary<NSString *, NSString *> *WQMAppIconIndex(void)
{
    static NSMutableDictionary *index;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *url = [WQMAppIconDiskDirectory() URLByAppendingPathComponent:@"index.plist"];
        NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:url];
        index = [stored isKindOfClass:NSDictionary.class] ? [stored mutableCopy] : [NSMutableDictionary new];
    });
    return index;
}

/// Written a moment after the last change, not once per icon.
static void WQMAppIconSaveIndexSoon(void)
{
    static BOOL scheduled;
    @synchronized (WQMAppIconIndex()) {
        if (scheduled) return;
        scheduled = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *snapshot;
        @synchronized (WQMAppIconIndex()) {
            scheduled = NO;
            snapshot = [WQMAppIconIndex() copy];
        }
        [snapshot writeToURL:[WQMAppIconDiskDirectory() URLByAppendingPathComponent:@"index.plist"] atomically:YES];
    });
}

static NSString *WQMAppIconIndexStamp(NSString *bundleIdentifier)
{
    @synchronized (WQMAppIconIndex()) { return WQMAppIconIndex()[bundleIdentifier]; }
}

static void WQMAppIconSetIndexStamp(NSString *bundleIdentifier, NSString *stamp)
{
    @synchronized (WQMAppIconIndex()) {
        if (stamp) WQMAppIconIndex()[bundleIdentifier] = stamp;
        else [WQMAppIconIndex() removeObjectForKey:bundleIdentifier];
    }
    WQMAppIconSaveIndexSoon();
}

/// Keeps the disk cache under its byte limit, oldest icons first, and drops
/// index/origin entries for the files removed. Runs after a store; the
/// directory is bounded, so listing it is cheap.
static void WQMAppIconPruneDiskCache(void)
{
    static BOOL pruning;
    @synchronized (WQMAppIconIndex()) {
        if (pruning) return;
        pruning = YES;
    }
    NSArray<NSURL *> *items = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:WQMAppIconDiskDirectory()
      includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLContentModificationDateKey]
                         options:NSDirectoryEnumerationSkipsHiddenFiles
                           error:nil] ?: @[];
    NSMutableArray<NSURL *> *icons = [NSMutableArray array];
    unsigned long long total = 0;
    for (NSURL *url in items) {
        if (![url.pathExtension isEqualToString:@"png"]) continue;
        NSNumber *size = nil;
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        total += size.unsignedLongLongValue;
        [icons addObject:url];
    }
    if (total > WQMAppIconDiskCacheByteLimit) {
        [icons sortUsingComparator:^NSComparisonResult(NSURL *left, NSURL *right) {
            NSDate *leftDate = nil, *rightDate = nil;
            [left getResourceValue:&leftDate forKey:NSURLContentModificationDateKey error:nil];
            [right getResourceValue:&rightDate forKey:NSURLContentModificationDateKey error:nil];
            return [leftDate ?: NSDate.distantPast compare:rightDate ?: NSDate.distantPast];
        }];
        NSMutableSet<NSString *> *removedPaths = [NSMutableSet set];
        for (NSURL *url in icons) {
            if (total <= WQMAppIconDiskCacheByteLimit) break;
            NSNumber *size = nil;
            [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
            if ([NSFileManager.defaultManager removeItemAtURL:url error:nil]) {
                total -= MIN(total, size.unsignedLongLongValue);
                [removedPaths addObject:url.path];
            }
        }
        if (removedPaths.count) {
            NSMutableSet<NSString *> *known = [NSMutableSet set];
            @synchronized (WQMAppIconIndex()) { [known addObjectsFromArray:WQMAppIconIndex().allKeys]; }
            @synchronized (WQMAppIconOrigins()) { [known addObjectsFromArray:WQMAppIconOrigins().allKeys]; }
            for (NSString *bundleIdentifier in known) {
                NSURL *url = WQMAppIconDiskURL(bundleIdentifier);
                NSURL *legacy = WQMAppIconLegacyDiskURL(bundleIdentifier);
                if ((url && [removedPaths containsObject:url.path]) ||
                    (legacy && [removedPaths containsObject:legacy.path])) {
                    WQMAppIconSetIndexStamp(bundleIdentifier, nil);
                    WQMAppIconSetOrigin(bundleIdentifier, nil);
                    [WQMAppIconMemoryCache() removeObjectForKey:bundleIdentifier];
                }
            }
        }
    }
    @synchronized (WQMAppIconIndex()) { pruning = NO; }
}

static UIImage *WQMAppIconDiskImage(NSString *bundleIdentifier)
{
    NSURL *url = WQMAppIconDiskURL(bundleIdentifier);
    if (!url) return nil;
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) {
        // Stored under the old, colliding name: move it to the new one.
        NSURL *legacy = WQMAppIconLegacyDiskURL(bundleIdentifier);
        if (legacy && ![legacy isEqual:url] &&
            [NSFileManager.defaultManager fileExistsAtPath:legacy.path]) {
            [NSFileManager.defaultManager moveItemAtURL:legacy toURL:url error:nil];
        }
    }
    NSString *stored = WQMAppIconIndexStamp(bundleIdentifier);
    NSString *current = WQMAppIconStamp(bundleIdentifier);
    if (stored && current && ![stored isEqualToString:current]) {
        // The app changed (updated or reinstalled): its icon may have too.
        WQMAppIconRemoveDiskFiles(bundleIdentifier);
        WQMAppIconSetIndexStamp(bundleIdentifier, nil);
        WQMAppIconSetOrigin(bundleIdentifier, nil);
        return nil;
    }
    if (!stored) {
        // Stored before the index existed: the old rule (a week), then it joins the index.
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
        NSDate *modified = attributes[NSFileModificationDate];
        if (!modified || -[modified timeIntervalSinceNow] > WQMAppIconDiskCacheAge) {
            WQMAppIconRemoveDiskFiles(bundleIdentifier);
            WQMAppIconSetOrigin(bundleIdentifier, nil);
            return nil;
        }
    }
    UIImage *image = [UIImage imageWithContentsOfFile:url.path];
    // Checked once when stored: an indexed icon only needs to have loaded.
    BOOL bad = stored ? !WQMAppIconLooksUsable(image)
                      : (!WQMAppIconLooksUsable(image) || WQMAppIconLooksLikeKnownPlaceholder(image) ||
                         WQMAppIconIsKnownGenericPlaceholderImage(image));
    if (bad) {
        WQMAppIconRemoveDiskFiles(bundleIdentifier);
        WQMAppIconSetIndexStamp(bundleIdentifier, nil);
        WQMAppIconSetOrigin(bundleIdentifier, nil);
        return nil;
    }
    if (!stored) WQMAppIconSetIndexStamp(bundleIdentifier, current ?: @"-");
    // A PNG read from disk is decoded the first time it is drawn, on the main thread while
    // a list scrolls. This runs on the icon queue: decode it here instead.
    return [image imageByPreparingForDisplay] ?: image;
}

static void WQMAppIconStoreDiskImage(UIImage *image, NSString *bundleIdentifier,
                                     NSString *origin)
{
    NSURL *url = WQMAppIconDiskURL(bundleIdentifier);
    NSData *data = url ? UIImagePNGRepresentation(image) : nil;
    if (data.length > WQMAppIconRemoteImageByteLimit) data = nil;
    if (data && [data writeToURL:url options:NSDataWritingAtomic error:nil]) {
        WQMAppIconSetIndexStamp(bundleIdentifier, WQMAppIconStamp(bundleIdentifier) ?: @"-");
        if (origin) WQMAppIconSetOrigin(bundleIdentifier, origin);
        NSURL *legacy = WQMAppIconLegacyDiskURL(bundleIdentifier);
        if (legacy && ![legacy isEqual:url]) {
            [NSFileManager.defaultManager removeItemAtURL:legacy error:nil];
        }
        WQMAppIconPruneDiskCache();
    }
}

static BOOL WQMAppIconLooksUsable(UIImage *image)
{
    if (!image.CGImage || image.size.width < 24 || image.size.height < 24) return NO;
    CGFloat ratio = image.size.width / MAX(image.size.height, 1);
    if (ratio < 0.85 || ratio > 1.18) return NO;

    enum { sampleSide = 16 };
    uint8_t pixels[sampleSide * sampleSide * 4] = {0};
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, sampleSide, sampleSide, 8, sampleSide * 4,
                                                  colorSpace,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (!context) return YES;
    CGContextDrawImage(context, CGRectMake(0, 0, sampleSide, sampleSide), image.CGImage);
    CGContextRelease(context);
    NSUInteger minLuma = NSUIntegerMax, maxLuma = 0;
    for (NSUInteger index = 0; index < sampleSide * sampleSide; index++) {
        const uint8_t *rgba = pixels + index * 4;
        NSUInteger luma = (NSUInteger)rgba[0] * 3 + (NSUInteger)rgba[1] * 6 + (NSUInteger)rgba[2];
        minLuma = MIN(minLuma, luma);
        maxLuma = MAX(maxLuma, luma);
    }
    return maxLuma - minLuma > 24;
}

static UIImage *WQMSystemIconForFormat(NSString *bundleIdentifier, int format)
{
    if (!bundleIdentifier.length ||
        ![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        return nil;
    }
    return [UIImage _applicationIconImageForBundleIdentifier:bundleIdentifier
                                                       format:format
                                                        scale:WQMAppIconRenderScale];
}

static NSData *WQMAppIconFingerprint(UIImage *image)
{
    if (!image.CGImage) return nil;
    enum { side = 12 };
    uint8_t pixels[side * side * 4] = {0};
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4,
                                                  colorSpace,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (!context) return nil;
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), image.CGImage);
    CGContextRelease(context);
    return [NSData dataWithBytes:pixels length:sizeof(pixels)];
}

static BOOL WQMAppIconFingerprintLooksLikePlaceholder(UIImage *image, NSData *placeholderFingerprint)
{
    NSData *fingerprint = WQMAppIconFingerprint(image);
    if (!placeholderFingerprint || fingerprint.length != placeholderFingerprint.length) return NO;
    const uint8_t *left = fingerprint.bytes;
    const uint8_t *right = placeholderFingerprint.bytes;
    unsigned long difference = 0;
    for (NSUInteger index = 0; index < fingerprint.length; index++) {
        difference += (unsigned long)labs((long)left[index] - (long)right[index]);
    }
    return difference / fingerprint.length < 8;
}

static NSArray<NSData *> *WQMAppIconPlaceholderFingerprints(void)
{
    static NSArray<NSData *> *fingerprints;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSData *> *items = [NSMutableArray new];
        NSArray<NSString *> *probeIdentifiers = @[
            @"com.mumu.wqmanager.nonexistent-app",
            @"cz.kolbi.wqfiles.no-such-app",
        ];
        for (NSString *probe in probeIdentifiers) {
            for (NSNumber *format in @[@10, @8, @2, @0, @1]) {
                NSData *fingerprint =
                    WQMAppIconFingerprint(WQMSystemIconForFormat(probe, format.intValue));
                if (!fingerprint) continue;
                BOOL duplicate = NO;
                for (NSData *known in items) {
                    if ([known isEqualToData:fingerprint]) {
                        duplicate = YES;
                        break;
                    }
                }
                if (!duplicate) [items addObject:fingerprint];
            }
        }
        fingerprints = [items copy];
    });
    return fingerprints;
}

static BOOL WQMAppIconLooksLikeKnownPlaceholder(UIImage *image)
{
    if (!image) return NO;
    for (NSData *fingerprint in WQMAppIconPlaceholderFingerprints()) {
        if (WQMAppIconFingerprintLooksLikePlaceholder(image, fingerprint)) return YES;
    }
    return NO;
}

#pragma mark - Generic placeholder detection

// iOS 26's iconservicesagent answers disallowed clients with the same gray
// placeholder bitmap for every third-party app.  That bitmap passes the usual
// "looks usable" heuristics, so it is detected by identity instead: a mostly
// gray image whose 16x16 digest collides with another bundle identifier (or
// with the system's own placeholder probe) is not an app icon.

static NSString *WQMAppIconDigestOfImage(UIImage *image)
{
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) return nil;
    enum { side = 16 };
    uint8_t pixels[side * side * 4] = {0};
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4,
                                                  colorSpace,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (!context) return nil;
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), cgImage);
    CGContextRelease(context);
    uint64_t hash = 1469598103934665603ULL;
    for (NSUInteger index = 0; index < sizeof(pixels); index++) {
        hash ^= (uint64_t)pixels[index];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

static BOOL WQMAppIconImageIsMostlyGray(UIImage *image)
{
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) return NO;
    enum { side = 16 };
    uint8_t pixels[side * side * 4] = {0};
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4,
                                                  colorSpace,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (!context) return NO;
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), cgImage);
    CGContextRelease(context);
    NSUInteger colorful = 0;
    for (NSUInteger index = 0; index < side * side; index++) {
        const uint8_t *rgba = pixels + index * 4;
        NSUInteger maximum = MAX(rgba[0], MAX(rgba[1], rgba[2]));
        NSUInteger minimum = MIN(rgba[0], MIN(rgba[1], rgba[2]));
        if (maximum - minimum > 16) colorful++;
    }
    return colorful <= (side * side) / 64;
}

static NSMutableSet<NSString *> *WQMAppIconGenericPlaceholderDigests(void)
{
    static NSMutableSet *digests;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray *stored = [NSUserDefaults.standardUserDefaults
                           arrayForKey:@"WQMAppIconGenericPlaceholderDigests"];
        digests = [NSMutableSet setWithArray:stored ?: @[]];
    });
    return digests;
}

static void WQMAppIconPersistGenericPlaceholderDigests(void)
{
    NSArray<NSString *> *items = WQMAppIconGenericPlaceholderDigests().allObjects;
    if (items.count > 16) items = [items subarrayWithRange:NSMakeRange(0, 16)];
    [NSUserDefaults.standardUserDefaults setObject:items
                                           forKey:@"WQMAppIconGenericPlaceholderDigests"];
}

static NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *WQMAppIconDigestOwners(void)
{
    static NSMutableDictionary *owners;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ owners = [NSMutableDictionary new]; });
    return owners;
}

static NSString *WQMAppIconSystemPlaceholderDigest(void)
{
    static NSString *digest;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIImage *probe = WQMIconServicesIcon(@"com.mumu.wqmanager.placeholder-probe");
        if (probe) digest = WQMAppIconDigestOfImage(probe);
    });
    return digest;
}

static BOOL WQMAppIconIsKnownGenericPlaceholderImage(UIImage *image)
{
    NSString *digest = WQMAppIconDigestOfImage(image);
    if (!digest) return NO;
    // The same lock as the writer below: the set and the owners table change together.
    @synchronized (WQMAppIconDigestOwners()) {
        if ([WQMAppIconGenericPlaceholderDigests() containsObject:digest]) return YES;
    }
    NSString *systemDigest = WQMAppIconSystemPlaceholderDigest();
    return systemDigest != nil && [systemDigest isEqualToString:digest] &&
           WQMAppIconImageIsMostlyGray(image);
}

static BOOL WQMAppIconIsGenericPlaceholder(UIImage *image,
                                           NSString *bundleIdentifier,
                                           NSString **digestOut,
                                           NSArray<NSString *> **conflictsOut)
{
    NSString *digest = WQMAppIconDigestOfImage(image);
    if (!digest || !WQMAppIconImageIsMostlyGray(image)) return NO;
    NSString *systemDigest = WQMAppIconSystemPlaceholderDigest();
    BOOL matchesSystem = systemDigest != nil && [systemDigest isEqualToString:digest];
    NSMutableArray<NSString *> *conflicts = [NSMutableArray array];
    BOOL known = matchesSystem;
    @synchronized (WQMAppIconDigestOwners()) {
        if ([WQMAppIconGenericPlaceholderDigests() containsObject:digest]) {
            known = YES;
        } else {
            NSMutableSet *owners = WQMAppIconDigestOwners()[digest];
            if (!owners) {
                // Bounded: known placeholder digests are kept separately,
                // so forgetting old owners only loses conflict detection
                // for digests not seen since.
                if (WQMAppIconDigestOwners().count >= 256) {
                    [WQMAppIconDigestOwners() removeAllObjects];
                }
                owners = [NSMutableSet set];
                WQMAppIconDigestOwners()[digest] = owners;
            }
            for (NSString *other in owners) {
                if (![other isEqualToString:bundleIdentifier]) [conflicts addObject:other];
            }
            if (conflicts.count) {
                [WQMAppIconGenericPlaceholderDigests() addObject:digest];
                WQMAppIconPersistGenericPlaceholderDigests();
            }
            [owners addObject:bundleIdentifier];
        }
    }
    if (!known && !conflicts.count) return NO;
    if (digestOut) *digestOut = digest;
    if (conflictsOut) *conflictsOut = conflicts;
    return YES;
}

static void WQMAppIconForgetCachedIcon(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [WQMAppIconMemoryCache() removeObjectForKey:bundleIdentifier];
        WQMAppIconRemoveDiskFiles(bundleIdentifier);
        WQMAppIconSetIndexStamp(bundleIdentifier, nil);
        WQMAppIconSetOrigin(bundleIdentifier, nil);
        [NSNotificationCenter.defaultCenter
            postNotificationName:WQMAppIconDidResolveNotification
                          object:nil
                        userInfo:@{WQMAppIconBundleIdentifierKey: bundleIdentifier}];
    });
}

/// Drops the cached icons that came from one source (sourceURL given) or
/// from any remote source (nil: App Store and sources, plus icons stored
/// before origins were recorded). Local icons stay. Lists showing a dropped
/// icon are told, and ask again.
static void WQMAppIconEvictIconsMatchingOrigin(NSString *sourceURL)
{
    NSString *wanted = sourceURL
        ? [WQMAppIconOriginSourcePrefix stringByAppendingString:sourceURL] : nil;
    NSMutableSet<NSString *> *candidates = [NSMutableSet set];
    @synchronized (WQMAppIconOrigins()) {
        [candidates addObjectsFromArray:WQMAppIconOrigins().allKeys];
    }
    if (!sourceURL) {
        // Legacy icons have an index entry but no origin.
        @synchronized (WQMAppIconIndex()) {
            [candidates addObjectsFromArray:WQMAppIconIndex().allKeys];
        }
    }
    NSMutableArray<NSString *> *evicted = [NSMutableArray array];
    for (NSString *bundleIdentifier in candidates) {
        NSString *origin = WQMAppIconOrigin(bundleIdentifier);
        BOOL drop = wanted ? [origin isEqualToString:wanted]
                           : ![origin isEqualToString:WQMAppIconOriginLocal];
        if (!drop) continue;
        [WQMAppIconMemoryCache() removeObjectForKey:bundleIdentifier];
        WQMAppIconRemoveDiskFiles(bundleIdentifier);
        WQMAppIconSetIndexStamp(bundleIdentifier, nil);
        WQMAppIconSetOrigin(bundleIdentifier, nil);
        @synchronized (WQMAppIconFallbackIdentifiers()) {
            [WQMAppIconFallbackIdentifiers() removeObject:bundleIdentifier];
        }
        [evicted addObject:bundleIdentifier];
    }
    if (!evicted.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSString *bundleIdentifier in evicted) {
            [NSNotificationCenter.defaultCenter
                postNotificationName:WQMAppIconDidResolveNotification
                              object:nil
                            userInfo:@{WQMAppIconBundleIdentifierKey: bundleIdentifier}];
        }
    });
}

static void WQMAppIconEvictIconsFromSource(NSString *sourceURL)
{
    if (sourceURL.length) WQMAppIconEvictIconsMatchingOrigin(sourceURL);
}

static void WQMAppIconEvictRemoteIcons(void)
{
    WQMAppIconEvictIconsMatchingOrigin(nil);
}

static UIImage *WQMRealSystemIcon(NSString *bundleIdentifier)
{
    for (NSNumber *format in @[@10, @8, @2, @0, @1]) {
        UIImage *image = WQMSystemIconForFormat(bundleIdentifier, format.intValue);
        if (WQMAppIconLooksUsable(image) &&
            !WQMAppIconLooksLikeKnownPlaceholder(image)) {
            return image;
        }
    }
    return nil;
}

typedef CFTypeRef (*WQMSPCopyIconValueFn)(CFStringRef displayIdentifier);

static WQMSPCopyIconValueFn WQMSPIconDataFunction(void)
{
    static WQMSPCopyIconValueFn function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
                              RTLD_LAZY | RTLD_LOCAL);
        if (handle) function = (WQMSPCopyIconValueFn)dlsym(handle,
            "SBSCopyIconImagePNGDataForDisplayIdentifier");
    });
    return function;
}

static WQMSPCopyIconValueFn WQMSPIconPathFunction(void)
{
    static WQMSPCopyIconValueFn function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
                              RTLD_LAZY | RTLD_LOCAL);
        if (handle) function = (WQMSPCopyIconValueFn)dlsym(handle,
            "SBSCopyIconImagePathForDisplayIdentifier");
    });
    return function;
}

static WQMSPCopyIconValueFn WQMSPBundlePathFunction(void)
{
    static WQMSPCopyIconValueFn function;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
                              RTLD_LAZY | RTLD_LOCAL);
        if (handle) function = (WQMSPCopyIconValueFn)dlsym(handle,
            "SBSCopyBundlePathForDisplayIdentifier");
    });
    return function;
}

static id WQMApplicationProxyForIdentifier(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return nil;
    static Class proxyClass;
    static Class workspaceClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices",
               RTLD_LAZY | RTLD_LOCAL);
        dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
               RTLD_LAZY | RTLD_LOCAL);
        proxyClass = NSClassFromString(@"LSApplicationProxy");
        workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    });
    id proxy = nil;
    @try {
        if ([proxyClass respondsToSelector:NSSelectorFromString(@"applicationProxyForIdentifier:")]) {
            proxy = ((id (*)(id, SEL, id))objc_msgSend)(
                proxyClass,
                NSSelectorFromString(@"applicationProxyForIdentifier:"),
                bundleIdentifier);
        }
        if (!proxy) {
            id workspace = [workspaceClass respondsToSelector:NSSelectorFromString(@"defaultWorkspace")]
                ? ((id (*)(id, SEL))objc_msgSend)(workspaceClass,
                                                  NSSelectorFromString(@"defaultWorkspace"))
                : nil;
            if ([workspace respondsToSelector:NSSelectorFromString(@"applicationProxyForIdentifier:")]) {
                proxy = ((id (*)(id, SEL, id))objc_msgSend)(
                    workspace,
                    NSSelectorFromString(@"applicationProxyForIdentifier:"),
                    bundleIdentifier);
            }
        }
    } @catch (NSException *__unused exception) {
        return nil;
    }
    return proxy;
}

static NSString *WQMApplicationProxyBundlePathWithProxy(id proxy)
{
    if (!proxy) return nil;
    @try {
        NSURL *bundleURL = [proxy respondsToSelector:@selector(valueForKey:)]
            ? [proxy valueForKey:@"bundleURL"] : nil;
        return [bundleURL isKindOfClass:NSURL.class] ? bundleURL.path : nil;
    } @catch (NSException *__unused exception) {
        return nil;
    }
}

/// Which build of the app is installed now; nil when it is not installed (or cannot be told).
static NSString *WQMAppIconStamp(NSString *bundleIdentifier)
{
    id proxy = WQMApplicationProxyForIdentifier(bundleIdentifier);
    NSString *folder = WQMApplicationProxyBundlePathWithProxy(proxy).stringByDeletingLastPathComponent.lastPathComponent;
    if (!folder.length) return nil;
    NSString *(^value)(NSString *) = ^NSString *(NSString *key) {
        @try {
            id text = [proxy valueForKey:key];
            return [text isKindOfClass:NSString.class] ? text : @"";
        } @catch (NSException *__unused exception) {
            return @"";
        }
    };
    return [NSString stringWithFormat:@"%@|%@|%@", value(@"shortVersionString"), value(@"bundleVersion"), folder];
}

static NSString *WQMApplicationProxyBundlePath(NSString *bundleIdentifier)
{
    return WQMApplicationProxyBundlePathWithProxy(
        WQMApplicationProxyForIdentifier(bundleIdentifier));
}

static BOOL WQMApplicationProxyIsSystemApp(id proxy)
{
    if (!proxy) return NO;
    for (NSString *selectorName in @[@"isSystemApplication", @"systemApplication"]) {
        SEL selector = NSSelectorFromString(selectorName);
        if (![proxy respondsToSelector:selector]) continue;
        @try {
            return ((BOOL (*)(id, SEL))objc_msgSend)(proxy, selector);
        } @catch (NSException *__unused exception) {
            return NO;
        }
    }
    return NO;
}

static BOOL WQMAppBundleIsThirdParty(id proxy, NSString *bundlePath)
{
    if (proxy) return !WQMApplicationProxyIsSystemApp(proxy);
    if (!bundlePath.length) return NO;
    return [bundlePath hasPrefix:@"/private/var/containers/Bundle/Application/"] ||
        [bundlePath hasPrefix:@"/var/containers/Bundle/Application/"];
}

/// Private-API signatures are checked by argument type, not only by count
/// and return type: NSInvocation copies as many bytes as the signature
/// declares, so handing it an int where the method now takes a long (or an
/// object, or a struct) reads past the variable and can crash or pass
/// garbage. An unrecognised encoding is not called at all; the caller falls
/// back to the next icon source.
static BOOL WQMInvocationSetInteger(NSInvocation *invocation, NSUInteger index,
                                    long long value)
{
    const char *type = [invocation.methodSignature getArgumentTypeAtIndex:index];
    if (!type) return NO;
    // Skip type qualifiers (const, in, out, ...).
    while (*type && strchr("rnNoORV", *type)) type++;
    switch (*type) {
        case 'c': { signed char v = (signed char)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'C': case 'B': { unsigned char v = (unsigned char)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 's': { short v = (short)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'S': { unsigned short v = (unsigned short)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'i': { int v = (int)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'I': { unsigned int v = (unsigned int)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'l': { long v = (long)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'L': { unsigned long v = (unsigned long)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'q': { long long v = value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'Q': { unsigned long long v = (unsigned long long)value; [invocation setArgument:&v atIndex:index]; return YES; }
        default: return NO;
    }
}

static BOOL WQMInvocationSetFloating(NSInvocation *invocation, NSUInteger index,
                                     double value)
{
    const char *type = [invocation.methodSignature getArgumentTypeAtIndex:index];
    if (!type) return NO;
    while (*type && strchr("rnNoORV", *type)) type++;
    switch (*type) {
        case 'f': { float v = (float)value; [invocation setArgument:&v atIndex:index]; return YES; }
        case 'd': { double v = value; [invocation setArgument:&v atIndex:index]; return YES; }
        default: return NO;
    }
}

static BOOL WQMInvocationSignatureIsUsable(NSMethodSignature *signature,
                                           NSUInteger expectedArguments)
{
    if (!signature || signature.numberOfArguments != expectedArguments) return NO;
    const char *returnType = signature.methodReturnType;
    while (returnType && *returnType && strchr("rnNoORV", *returnType)) returnType++;
    return returnType && returnType[0] == '@';
}

static id WQMApplicationProxyIconData(id proxy, NSString *selectorName,
                                      int variant, BOOL withOptions)
{
    if (!proxy) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![proxy respondsToSelector:selector]) return nil;
    @try {
        NSMethodSignature *signature = [proxy methodSignatureForSelector:selector];
        NSUInteger expectedArguments = withOptions ? 4 : 3;
        if (!WQMInvocationSignatureIsUsable(signature, expectedArguments)) return nil;
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        invocation.target = proxy;
        invocation.selector = selector;
        if (!WQMInvocationSetInteger(invocation, 2, variant)) return nil;
        if (withOptions && !WQMInvocationSetInteger(invocation, 3, 0)) return nil;
        [invocation invoke];
        __unsafe_unretained id result = nil;
        [invocation getReturnValue:&result];
        id strongResult = result;
        return strongResult;
    } @catch (NSException *__unused exception) {
        return nil;
    }
}


static UIImage *WQMApplicationProxyIconImage(id proxy, NSString *selectorName,
                                             int format, BOOL withScale)
{
    if (!proxy) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![proxy respondsToSelector:selector]) return nil;
    @try {
        NSMethodSignature *signature = [proxy methodSignatureForSelector:selector];
        NSUInteger expectedArguments = withScale ? 4 : 3;
        if (!WQMInvocationSignatureIsUsable(signature, expectedArguments)) return nil;
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        invocation.target = proxy;
        invocation.selector = selector;
        if (!WQMInvocationSetInteger(invocation, 2, format)) return nil;
        if (withScale &&
            !WQMInvocationSetFloating(invocation, 3, WQMAppIconRenderScale)) {
            return nil;
        }
        [invocation invoke];
        __unsafe_unretained id result = nil;
        [invocation getReturnValue:&result];
        id strongResult = result;
        return [strongResult isKindOfClass:UIImage.class] ? strongResult : nil;
    } @catch (NSException *__unused exception) {
        return nil;
    }
}

/// The system's own rendering of the icon, from the bitmap at the start of the
/// proxy's icon data, largest variant first. For Apple's Liquid Glass icons this
/// is the finished icon (glyph and glass), which redrawing the layer stack by
/// hand does not reproduce. Only a square bitmap of at least 256 px is taken:
/// for apps the system will not show us (sideloaded, delisted), the same calls
/// answer with a page-shaped 247×320 placeholder or small ones, and those must
/// not replace the letter tile.
static UIImage *WQMApplicationProxyRenderedIcon(id proxy)
{
    if (!proxy) return nil;
    NSArray<NSString *> *selectors = @[
        @"iconDataForVariant:withOptions:",
        @"primaryIconDataForVariant:withOptions:",
        @"iconDataForVariant:",
        @"primaryIconDataForVariant:",
    ];
    for (NSNumber *variant in @[@8, @0, @2, @10]) {
        for (NSString *selectorName in selectors) {
            BOOL withOptions = [selectorName containsString:@"withOptions:"];
            id value = WQMApplicationProxyIconData(proxy, selectorName, variant.intValue, withOptions);
            NSData *data = [value isKindOfClass:NSData.class] ? value : nil;
            if (!data.length) continue;
            CGImageRef rendered = WQMCreateRenderedIconImage(data);
            if (!rendered) continue;
            size_t width = CGImageGetWidth(rendered), height = CGImageGetHeight(rendered);
            UIImage *image = width == height && width >= 256 ? [UIImage imageWithCGImage:rendered] : nil;
            CGImageRelease(rendered);
            if (WQMAppIconLooksUsable(image) && !WQMAppIconLooksLikeKnownPlaceholder(image)) return image;
        }
    }
    return nil;
}

static UIImage *WQMApplicationProxyIcon(id proxy)
{
    if (!proxy) return nil;
    UIImage *rendered = WQMApplicationProxyRenderedIcon(proxy);
    if (rendered) return rendered;
    NSArray<NSString *> *dataSelectors = @[
        @"primaryIconDataForVariant:withOptions:",
        @"iconDataForVariant:withOptions:",
        @"primaryIconDataForVariant:",
        @"iconDataForVariant:",
    ];
    for (NSNumber *variant in @[@10, @2, @0, @1, @8]) {
        for (NSString *selectorName in dataSelectors) {
            BOOL withOptions = [selectorName containsString:@"withOptions:"];
            id value = WQMApplicationProxyIconData(proxy, selectorName, variant.intValue, withOptions);
            NSData *data = [value isKindOfClass:NSData.class] ? value : nil;
            UIImage *image = data.length
                ? [UIImage imageWithData:data]
                : nil;
            BOOL usable = WQMAppIconLooksUsable(image);
            BOOL placeholder = usable && WQMAppIconLooksLikeKnownPlaceholder(image);
            if (usable && !placeholder) {
                return image;
            }
        }
    }

    SEL allSizesSelector = NSSelectorFromString(@"iconsOfAllSizes");
    if ([proxy respondsToSelector:allSizesSelector]) {
        @try {
            id icons = ((id (*)(id, SEL))objc_msgSend)(proxy, allSizesSelector);
            NSArray *values = [icons isKindOfClass:NSDictionary.class]
                ? [(NSDictionary *)icons allValues] : nil;
            values = [values sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
                NSUInteger leftLength = [left isKindOfClass:NSData.class]
                    ? [(NSData *)left length] : 0;
                NSUInteger rightLength = [right isKindOfClass:NSData.class]
                    ? [(NSData *)right length] : 0;
                return leftLength > rightLength ? NSOrderedAscending
                    : (leftLength < rightLength ? NSOrderedDescending : NSOrderedSame);
            }];
            for (id value in values) {
                NSData *data = [value isKindOfClass:NSData.class] ? value : nil;
                UIImage *image = data.length
                    ? [UIImage imageWithData:data]
                    : nil;
                if (WQMAppIconLooksUsable(image) &&
                    !WQMAppIconLooksLikeKnownPlaceholder(image)) {
                    return image;
                }
            }
        } @catch (NSException *__unused exception) {
        }
    }

    for (NSNumber *format in @[@10, @8, @2, @0, @1]) {
        UIImage *image = WQMApplicationProxyIconImage(
            proxy, @"applicationIconImageForFormat:scale:", format.intValue, YES);
        if (WQMAppIconLooksUsable(image) &&
            !WQMAppIconLooksLikeKnownPlaceholder(image)) {
            return image;
        }
        image = WQMApplicationProxyIconImage(
            proxy, @"applicationIconImageForFormat:", format.intValue, NO);
        if (WQMAppIconLooksUsable(image) &&
            !WQMAppIconLooksLikeKnownPlaceholder(image)) {
            return image;
        }
    }
    return nil;
}

static NSString *WQMAppBundlePath(NSString *bundleIdentifier)
{
    NSString *path = WQMApplicationProxyBundlePath(bundleIdentifier);
    if (!path.length) path = wq_bundle_path_for_id(bundleIdentifier);
    if (path.length) return path;
    WQMSPCopyIconValueFn function = WQMSPBundlePathFunction();
    if (!function) return nil;
    NSString *springBoardPath =
        (__bridge_transfer NSString *)function((__bridge CFStringRef)bundleIdentifier);
    return [springBoardPath isKindOfClass:NSString.class] ? springBoardPath : nil;
}

static UIImage *WQMSpringBoardIcon(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return nil;
    CFStringRef identifier = (__bridge CFStringRef)bundleIdentifier;
    WQMSPCopyIconValueFn dataFunction = WQMSPIconDataFunction();
    if (dataFunction) {
        NSData *data = (__bridge_transfer NSData *)dataFunction(identifier);
        UIImage *image = [data isKindOfClass:NSData.class] ? [UIImage imageWithData:data] : nil;
        if (WQMAppIconLooksUsable(image)) return image;
    }
    WQMSPCopyIconValueFn pathFunction = WQMSPIconPathFunction();
    if (pathFunction) {
        NSString *path = (__bridge_transfer NSString *)pathFunction(identifier);
        UIImage *image = [path isKindOfClass:NSString.class]
            ? [UIImage imageWithContentsOfFile:path] : nil;
        if (WQMAppIconLooksUsable(image)) return image;
    }
    return nil;
}

static UIImage *WQMIconServicesIcon(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return nil;
    static Class bundleIconClass;
    static Class descriptorClass;
    static Class requestClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices",
               RTLD_LAZY | RTLD_LOCAL);
        bundleIconClass = NSClassFromString(@"ISBundleIcon");
        descriptorClass = NSClassFromString(@"ISImageDescriptor");
        requestClass = NSClassFromString(@"ISGenerationRequest");
    });
    NSString *bundlePath = WQMAppBundlePath(bundleIdentifier);
    if (!bundlePath.length || !bundleIconClass || !descriptorClass || !requestClass) return nil;

    @try {
        id descriptor = ((id (*)(id, SEL, id))objc_msgSend)(
            descriptorClass,
            NSSelectorFromString(@"imageDescriptorNamed:"),
            @"com.apple.IconServices.ImageDescriptor.HomeScreen");
        [descriptor setValue:@3.0 forKey:@"scale"];
        [descriptor setValue:@YES forKey:@"ignoreCache"];
        id icon = ((id (*)(id, SEL, id))objc_msgSend)(
            ((id (*)(id, SEL))objc_msgSend)(bundleIconClass, @selector(alloc)),
            NSSelectorFromString(@"initWithBundleURL:"),
            [NSURL fileURLWithPath:bundlePath isDirectory:YES]);
        id request = ((id (*)(id, SEL))objc_msgSend)(requestClass, @selector(new));
        ((void (*)(id, SEL, id))objc_msgSend)(
            request, NSSelectorFromString(@"setIcon:"), icon);
        ((void (*)(id, SEL, id))objc_msgSend)(
            request, NSSelectorFromString(@"setImageDescriptor:"), descriptor);
        id generated = ((id (*)(id, SEL, void *))objc_msgSend)(
            request, NSSelectorFromString(@"generateImageReturningRecordIdentifiers:"), NULL);
        if ([generated respondsToSelector:@selector(CGImage)]) {
            CGImageRef cgImage = ((CGImageRef (*)(id, SEL))objc_msgSend)(
                generated, @selector(CGImage));
            UIImage *image = cgImage ? [UIImage imageWithCGImage:cgImage] : nil;
            if (WQMAppIconLooksUsable(image)) return image;
        }
    } @catch (NSException *__unused exception) {
        return nil;
    }
    return nil;
}

static UIImage *WQMCUICatalogIcon(NSString *bundlePath)
{
    NSString *catalogPath = [bundlePath stringByAppendingPathComponent:@"Assets.car"];
    if (![NSFileManager.defaultManager fileExistsAtPath:catalogPath]) return nil;
    dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI",
           RTLD_LAZY | RTLD_LOCAL);
    Class catalogClass = NSClassFromString(@"CUICatalog");
    if (!catalogClass) return nil;

    @try {
        NSError *error = nil;
        id catalog = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
            ((id (*)(id, SEL))objc_msgSend)(catalogClass, @selector(alloc)),
            NSSelectorFromString(@"initWithURL:error:"),
            [NSURL fileURLWithPath:catalogPath],
            &error);
        if (!catalog) return nil;

        NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet new];
        NSString *plistPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
        for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
            NSDictionary *primary = [info[key] isKindOfClass:NSDictionary.class]
                ? info[key][@"CFBundlePrimaryIcon"] : nil;
            if (![primary isKindOfClass:NSDictionary.class]) continue;
            if ([primary[@"CFBundleIconName"] isKindOfClass:NSString.class]) {
                [names addObject:primary[@"CFBundleIconName"]];
            }
            for (id file in [primary[@"CFBundleIconFiles"] isKindOfClass:NSArray.class]
                     ? [primary[@"CFBundleIconFiles"] reverseObjectEnumerator] : @[]) {
                if ([file isKindOfClass:NSString.class]) {
                    [names addObject:[file stringByDeletingPathExtension]];
                }
            }
        }
        [names addObjectsFromArray:@[@"AppIcon", @"AppIcon60x60", @"AppIcon76x76"]];

        NSArray<NSString *> *allNames = ((id (*)(id, SEL))objc_msgSend)(
            catalog, NSSelectorFromString(@"allImageNames"));
        if ([allNames isKindOfClass:NSArray.class]) {
            NSArray<NSString *> *iconNames = [allNames filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *__unused bindings) {
                    return [name localizedCaseInsensitiveContainsString:@"appicon"];
                }]];
            [names addObjectsFromArray:iconNames];
        }

        for (NSString *name in names) {
            for (NSNumber *scale in @[@3, @2, @1]) {
                for (NSNumber *idiom in @[@0, @1]) {
                    id namedImage = ((id (*)(id, SEL, id, CGFloat, NSInteger))objc_msgSend)(
                        catalog,
                        NSSelectorFromString(@"imageWithName:scaleFactor:deviceIdiom:"),
                        name,
                        scale.doubleValue,
                        idiom.integerValue);
                    if (!namedImage) continue;
                    CGImageRef cgImage = ((CGImageRef (*)(id, SEL))objc_msgSend)(
                        namedImage, NSSelectorFromString(@"image"));
                    UIImage *image = cgImage ? [UIImage imageWithCGImage:cgImage] : nil;
                    if (WQMAppIconLooksUsable(image)) return image;
                    cgImage = ((CGImageRef (*)(id, SEL))objc_msgSend)(
                        namedImage, NSSelectorFromString(@"croppedImage"));
                    image = cgImage ? [UIImage imageWithCGImage:cgImage] : nil;
                    if (WQMAppIconLooksUsable(image)) return image;
                }
            }
        }
    } @catch (NSException *__unused exception) {
        return nil;
    }
    return nil;
}

static UIImage *WQMBundleIcon(NSString *bundleIdentifier)
{
    NSString *bundlePath = WQMAppBundlePath(bundleIdentifier);
    if (!bundlePath.length) return nil;

    NSString *plistPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if (![info isKindOfClass:NSDictionary.class] && wq_grant(bundlePath)) {
        info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    }
    if (![info isKindOfClass:NSDictionary.class]) return nil;

    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet new];
    for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary *primary = [info[key] isKindOfClass:NSDictionary.class]
            ? info[key][@"CFBundlePrimaryIcon"] : nil;
        if (![primary isKindOfClass:NSDictionary.class]) continue;
        if ([primary[@"CFBundleIconName"] isKindOfClass:NSString.class]) {
            [names addObject:primary[@"CFBundleIconName"]];
        }
        NSArray *iconFiles = [primary[@"CFBundleIconFiles"] isKindOfClass:NSArray.class]
            ? primary[@"CFBundleIconFiles"] : @[];
        for (id file in iconFiles.reverseObjectEnumerator) {
            if ([file isKindOfClass:NSString.class]) [names addObject:file];
        }
    }
    if ([info[@"CFBundleIconFile"] isKindOfClass:NSString.class]) {
        [names addObject:info[@"CFBundleIconFile"]];
    }
    [names addObjectsFromArray:@[@"AppIcon60x60", @"AppIcon"]];

    for (NSString *name in names) {
        NSString *base = name.stringByDeletingPathExtension;
        if (!base.length) continue;
        for (NSString *suffix in @[@"@3x.png", @"@2x.png", @"@2x~ipad.png", @"~ipad.png", @".png"]) {
            UIImage *image = [UIImage imageWithContentsOfFile:
                              [bundlePath stringByAppendingPathComponent:
                               [base stringByAppendingString:suffix]]];
            if (WQMAppIconLooksUsable(image)) return image;
        }
    }
    return nil;
}

static UIImage *WQMRoundIcon(UIImage *source)
{
    const CGFloat side = 80;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *__unused context) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, side, side)
                                        cornerRadius:side * 0.225] addClip];
        [source drawInRect:CGRectMake(0, 0, side, side)];
    }];
}

/// The appearance the letter tiles were last rendered for. Tiles bake their
/// colours into a bitmap, so a tile rendered in light mode is wrong in dark
/// mode: tiles are cached per appearance, and when the appearance changes
/// the tiles sitting in the memory cache are dropped so lists re-ask and
/// get the other appearance's tile. Updated from the main thread (where
/// lists ask); background rendering uses the last known appearance.
static UIUserInterfaceStyle WQMAppIconFallbackStyle = UIUserInterfaceStyleUnspecified;

static UIUserInterfaceStyle WQMAppIconCurrentFallbackStyle(void)
{
    if (NSThread.isMainThread) {
        UIUserInterfaceStyle style =
            UITraitCollection.currentTraitCollection.userInterfaceStyle;
        if (style == UIUserInterfaceStyleLight || style == UIUserInterfaceStyleDark) {
            if (WQMAppIconFallbackStyle != UIUserInterfaceStyleUnspecified &&
                WQMAppIconFallbackStyle != style) {
                NSArray<NSString *> *tiles;
                @synchronized (WQMAppIconFallbackIdentifiers()) {
                    tiles = WQMAppIconFallbackIdentifiers().allObjects;
                }
                for (NSString *bundleIdentifier in tiles) {
                    [WQMAppIconMemoryCache() removeObjectForKey:bundleIdentifier];
                }
                [WQMAppIconFallbackCache() removeAllObjects];
            }
            WQMAppIconFallbackStyle = style;
        }
    }
    return WQMAppIconFallbackStyle == UIUserInterfaceStyleDark
        ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
}

static UIImage *WQMFallbackIcon(NSString *bundleIdentifier, NSString *displayName)
{
    UIUserInterfaceStyle style = WQMAppIconCurrentFallbackStyle();
    NSString *key = [NSString stringWithFormat:@"%@|%@|%ld", bundleIdentifier ?: @"",
                     displayName ?: @"", (long)style];
    UIImage *cached = [WQMAppIconFallbackCache() objectForKey:key];
    if (cached) return cached;

    NSString *title = displayName.length ? displayName : bundleIdentifier;
    title = [title stringByTrimmingCharactersInSet:
             NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // The first composed character, not the first UTF-16 unit: an emoji or
    // a letter with combining marks must not be cut in half.
    NSString *initial = @"?";
    if (title.length) {
        NSRange first = [title rangeOfComposedCharacterSequenceAtIndex:0];
        if (first.length) initial = [title substringWithRange:first].uppercaseString;
    }
    UITraitCollection *traits =
        [UITraitCollection traitCollectionWithUserInterfaceStyle:style];
    UIColor *fill = [[WQMTheme.surfaceColor resolvedColorWithTraitCollection:traits]
                     colorWithAlphaComponent:0.82];
    UIColor *text = [WQMTheme.textSecondaryColor resolvedColorWithTraitCollection:traits];
    const CGFloat side = 80;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat formatForTraitCollection:traits];
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                               format:format];
    UIImage *tile = [renderer imageWithActions:^(UIGraphicsImageRendererContext *__unused context) {
        [fill setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, side, side)
                                        cornerRadius:side * 0.225] fill];
        NSDictionary *attributes = @{
            NSFontAttributeName: [UIFont systemFontOfSize:32 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: text,
        };
        CGSize size = [initial sizeWithAttributes:attributes];
        [initial drawAtPoint:CGPointMake((side - size.width) / 2,
                                         (side - size.height) / 2)
              withAttributes:attributes];
    }];
    [WQMAppIconFallbackCache() setObject:tile forKey:key
                                    cost:WQMAppIconImageCost(tile)];
    return tile;
}

static UIImage *WQMResolveIcon(NSString *bundleIdentifier)
{
    id proxy = WQMApplicationProxyForIdentifier(bundleIdentifier);
    NSString *bundlePath = WQMApplicationProxyBundlePathWithProxy(proxy);
    if (!bundlePath.length) bundlePath = WQMAppBundlePath(bundleIdentifier);
    BOOL bundlePathBorrowed = bundlePath.length && wq_grant_acquire(bundlePath);
    BOOL thirdParty = WQMAppBundleIsThirdParty(proxy, bundlePath);
    UIImage *raw = WQMApplicationProxyIcon(proxy);
    if (!raw && !thirdParty) raw = WQMRealSystemIcon(bundleIdentifier);
    if (!raw) raw = WQMIconServicesIcon(bundleIdentifier);
    if (!raw) raw = WQMSpringBoardIcon(bundleIdentifier);
    if (!raw && bundlePathBorrowed) raw = WQMCUICatalogIcon(bundlePath);
    if (!raw && bundlePathBorrowed) raw = WQMBundleIcon(bundleIdentifier);
    if (bundlePathBorrowed) wq_grant_release(bundlePath);
    NSArray<NSString *> *parts = [bundleIdentifier componentsSeparatedByString:@"."];
    for (NSInteger count = (NSInteger)parts.count - 1; !raw && count >= 3; count--) {
        NSString *parent = [[parts subarrayWithRange:NSMakeRange(0, (NSUInteger)count)]
                            componentsJoinedByString:@"."];
        id parentProxy = WQMApplicationProxyForIdentifier(parent);
        NSString *parentPath = WQMApplicationProxyBundlePathWithProxy(parentProxy);
        if (!parentPath.length) parentPath = WQMAppBundlePath(parent);
        BOOL parentPathBorrowed = parentPath.length && wq_grant_acquire(parentPath);
        BOOL parentThirdParty = WQMAppBundleIsThirdParty(parentProxy, parentPath);
        raw = WQMApplicationProxyIcon(parentProxy);
        if (!raw && !parentThirdParty) raw = WQMRealSystemIcon(parent);
        if (!raw) raw = WQMIconServicesIcon(parent);
        if (!raw) raw = WQMSpringBoardIcon(parent);
        if (!raw && parentPathBorrowed) raw = WQMCUICatalogIcon(parentPath);
        if (!raw && parentPathBorrowed) raw = WQMBundleIcon(parent);
        if (parentPathBorrowed) wq_grant_release(parentPath);
    }
    NSString *placeholderDigest = nil;
    NSArray<NSString *> *placeholderConflicts = nil;
    if (WQMAppIconIsGenericPlaceholder(raw, bundleIdentifier,
                                       &placeholderDigest, &placeholderConflicts)) {
        for (NSString *other in placeholderConflicts) WQMAppIconForgetCachedIcon(other);
        WQMAppIconForgetCachedIcon(bundleIdentifier);
        raw = nil;
    }
    return raw ? WQMRoundIcon(raw) : nil;
}

#pragma mark - Remote icons

// When the local icon services are blocked (unjailbroken devices without the
// iconservices entitlement), fall back to remote artwork: first the icon
// subscription sources the user added in Settings (AltStore/SideStore source
// JSON, matched by bundle identifier, in list order), then the public App
// Store artwork lookup.


/// Remote lookups in flight, bundle identifier -> the matching generation
/// they started in. Refreshing the sources (or changing them) bumps the
/// generation and clears this, so a lookup that started against the old
/// sources cannot record a miss that would block the fresh ones, and the
/// lists re-asking after the refresh start a new lookup instead of waiting
/// on the stale one.
static NSMutableDictionary<NSString *, NSNumber *> *WQMAppIconRemotePending(void)
{
    static NSMutableDictionary *pending;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ pending = [NSMutableDictionary new]; });
    return pending;
}

static NSUInteger WQMAppIconRemoteGeneration;

static NSUInteger WQMAppIconCurrentRemoteGeneration(void)
{
    @synchronized (WQMAppIconRemotePending()) { return WQMAppIconRemoteGeneration; }
}

static BOOL WQMAppIconRemoteGenerationIsCurrent(NSUInteger generation)
{
    return WQMAppIconCurrentRemoteGeneration() == generation;
}

static NSMutableSet<NSString *> *WQMAppIconFallbackIdentifiers(void)
{
    static NSMutableSet *identifiers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ identifiers = [NSMutableSet new]; });
    return identifiers;
}

// -v3: prefix matching (matchPrefix) arrived after some apps were already
// remembered as misses; those records must not block the new match.
static NSMutableDictionary<NSString *, NSNumber *> *WQMAppIconRemoteMisses(void)
{
    static NSMutableDictionary *misses;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults
                                dictionaryForKey:@"WQMAppIconRemoteMisses-v3"];
        misses = [NSMutableDictionary new];
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        for (id key in stored ?: @{}) {
            id value = stored[key];
            if ([key isKindOfClass:NSString.class] &&
                [value isKindOfClass:NSNumber.class] &&
                now - [value doubleValue] < 24 * 60 * 60) {
                misses[key] = value;
            }
        }
    });
    return misses;
}

/// Expired misses are dropped and the table is capped at the newest
/// entries, so persisting it whole stays small however long the install
/// lives or however many apps come and go.
static void WQMAppIconPruneRemoteMissesLocked(void)
{
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableArray<NSString *> *expired = [NSMutableArray array];
    for (NSString *key in WQMAppIconRemoteMisses()) {
        if (now - WQMAppIconRemoteMisses()[key].doubleValue >= 24 * 60 * 60) {
            [expired addObject:key];
        }
    }
    [WQMAppIconRemoteMisses() removeObjectsForKeys:expired];
    if (WQMAppIconRemoteMisses().count > WQMAppIconRemoteMissLimit) {
        NSArray<NSString *> *byAge = [WQMAppIconRemoteMisses() keysSortedByValueUsingComparator:
            ^NSComparisonResult(NSNumber *left, NSNumber *right) {
                return [left compare:right];
            }];
        NSUInteger excess = WQMAppIconRemoteMisses().count - WQMAppIconRemoteMissLimit;
        [WQMAppIconRemoteMisses() removeObjectsForKeys:
            [byAge subarrayWithRange:NSMakeRange(0, excess)]];
    }
}

static void WQMAppIconPersistRemoteMisses(void)
{
    NSDictionary *snapshot;
    @synchronized (WQMAppIconRemoteMisses()) {
        WQMAppIconPruneRemoteMissesLocked();
        snapshot = [WQMAppIconRemoteMisses() copy];
    }
    [NSUserDefaults.standardUserDefaults setObject:snapshot
                                           forKey:@"WQMAppIconRemoteMisses-v3"];
}

static BOOL WQMAppIconRemoteRecentlyMissed(NSString *bundleIdentifier)
{
    NSNumber *timestamp;
    @synchronized (WQMAppIconRemoteMisses()) {
        timestamp = WQMAppIconRemoteMisses()[bundleIdentifier];
    }
    if (timestamp == nil) return NO;
    return [NSDate date].timeIntervalSince1970 - timestamp.doubleValue < 24 * 60 * 60;
}

static void WQMAppIconRecordRemoteMiss(NSString *bundleIdentifier)
{
    @synchronized (WQMAppIconRemoteMisses()) {
        WQMAppIconRemoteMisses()[bundleIdentifier] =
            @([NSDate date].timeIntervalSince1970);
    }
    WQMAppIconPersistRemoteMisses();
}

static void WQMAppIconClearRemoteMiss(NSString *bundleIdentifier)
{
    @synchronized (WQMAppIconRemoteMisses()) {
        [WQMAppIconRemoteMisses() removeObjectForKey:bundleIdentifier];
    }
    WQMAppIconPersistRemoteMisses();
}

/// When each app's remote lookup last started, this launch only. A transient
/// failure (a source or icon download timing out, a 404) is not a final
/// miss: the letter tile may be retried once this interval has passed, but
/// scrolling a list must not restart the same lookup over and over.
static NSMutableDictionary<NSString *, NSNumber *> *WQMAppIconRemoteAttempts(void)
{
    static NSMutableDictionary *attempts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ attempts = [NSMutableDictionary new]; });
    return attempts;
}

static const NSTimeInterval WQMAppIconRemoteRetryInterval = 60;

static void WQMAppIconRecordRemoteAttempt(NSString *bundleIdentifier)
{
    @synchronized (WQMAppIconRemoteAttempts()) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        WQMAppIconRemoteAttempts()[bundleIdentifier] = @(now);
        if (WQMAppIconRemoteAttempts().count > WQMAppIconRemoteMissLimit) {
            NSMutableArray<NSString *> *stale = [NSMutableArray array];
            for (NSString *key in WQMAppIconRemoteAttempts()) {
                if (now - WQMAppIconRemoteAttempts()[key].doubleValue >=
                    WQMAppIconRemoteRetryInterval) {
                    [stale addObject:key];
                }
            }
            [WQMAppIconRemoteAttempts() removeObjectsForKeys:stale];
        }
        if (WQMAppIconRemoteAttempts().count > WQMAppIconRemoteMissLimit) {
            NSArray<NSString *> *byAge =
                [WQMAppIconRemoteAttempts() keysSortedByValueUsingComparator:
                    ^NSComparisonResult(NSNumber *left, NSNumber *right) {
                        return [left compare:right];
                    }];
            NSUInteger excess =
                WQMAppIconRemoteAttempts().count - WQMAppIconRemoteMissLimit;
            [WQMAppIconRemoteAttempts() removeObjectsForKeys:
                [byAge subarrayWithRange:NSMakeRange(0, excess)]];
        }
    }
}

static BOOL WQMAppIconRemoteRetryDue(NSString *bundleIdentifier)
{
    NSNumber *attempt;
    @synchronized (WQMAppIconRemoteAttempts()) {
        attempt = WQMAppIconRemoteAttempts()[bundleIdentifier];
    }
    if (!attempt) return YES;
    return [NSDate date].timeIntervalSince1970 - attempt.doubleValue >=
        WQMAppIconRemoteRetryInterval;
}

typedef void (^WQMAppIconDownloadCompletion)(NSData *data, NSURLResponse *response,
                                             NSError *error);

/// Downloads with a hard size cap enforced while the bytes arrive, not
/// after: a completion-handler data task has already buffered the whole
/// response before its size can be checked, so a broken or hostile source
/// could hand back an unbounded body. Only http/https URLs are fetched.
@interface WQMAppIconDownloadDelegate : NSObject <NSURLSessionDataDelegate>
- (void)downloadURL:(NSURL *)url
           maxBytes:(NSUInteger)maxBytes
         completion:(WQMAppIconDownloadCompletion)completion;
@end

@implementation WQMAppIconDownloadDelegate {
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *_tasks;
    NSURLSession *_session;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _tasks = [NSMutableDictionary new];
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        // A source JSON can be large and GitHub raw can be slow: 10s made
        // every icon-less app time out on the same file. One download now
        // serves them all, and it gets time to finish.
        configuration.timeoutIntervalForRequest = 30;
        configuration.timeoutIntervalForResource = 60;
        // A refreshed source must be the source as it is now, not a cached
        // copy of how it was when this launch first read it.
        configuration.URLCache = nil;
        configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        configuration.HTTPAdditionalHeaders = @{@"User-Agent": @"WQManager/0.1"};
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 1;
        _session = [NSURLSession sessionWithConfiguration:configuration
                                                 delegate:self
                                            delegateQueue:queue];
    }
    return self;
}

- (void)downloadURL:(NSURL *)url
           maxBytes:(NSUInteger)maxBytes
         completion:(WQMAppIconDownloadCompletion)completion
{
    if (!WQMAppIconURLIsRemote(url)) {
        completion(nil, nil, [NSError errorWithDomain:NSURLErrorDomain
                                                  code:NSURLErrorUnsupportedURL
                                              userInfo:nil]);
        return;
    }
    NSURLSessionDataTask *task = [_session dataTaskWithURL:url];
    @synchronized (_tasks) {
        _tasks[@(task.taskIdentifier)] = [@{
            @"data": [NSMutableData data],
            @"max": @(maxBytes),
            @"completion": [completion copy],
        } mutableCopy];
    }
    [task resume];
}

- (NSMutableDictionary *)stateForTask:(NSURLSessionTask *)task
{
    @synchronized (_tasks) { return _tasks[@(task.taskIdentifier)]; }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    NSMutableDictionary *state = [self stateForTask:dataTask];
    NSUInteger maxBytes = [state[@"max"] unsignedIntegerValue];
    if (response.expectedContentLength > (long long)maxBytes) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    state[@"response"] = response;
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data
{
    NSMutableDictionary *state = [self stateForTask:dataTask];
    NSMutableData *buffer = state[@"data"];
    if (!buffer) return;
    if (buffer.length + data.length > [state[@"max"] unsignedIntegerValue]) {
        [dataTask cancel];
        return;
    }
    [buffer appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error
{
    NSMutableDictionary *state;
    @synchronized (_tasks) {
        state = _tasks[@(task.taskIdentifier)];
        [_tasks removeObjectForKey:@(task.taskIdentifier)];
    }
    WQMAppIconDownloadCompletion completion = state[@"completion"];
    if (!completion) return;
    NSData *data = error ? nil : state[@"data"];
    NSURLResponse *response = state[@"response"] ?: task.response;
    // Off the delegate queue: parsing a source or applying an icon there
    // would stall every other download's incoming bytes behind it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        completion(data, response, error);
    });
}

@end

static void WQMAppIconDownloadData(NSURL *url, NSUInteger maxBytes,
                                   WQMAppIconDownloadCompletion completion)
{
    static WQMAppIconDownloadDelegate *delegate;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ delegate = [WQMAppIconDownloadDelegate new]; });
    [delegate downloadURL:url maxBytes:maxBytes completion:completion];
}

static BOOL WQMAppIconApplyRemoteImage(UIImage *image, NSString *bundleIdentifier,
                                       NSString *origin)
{
    if (!WQMAppIconLooksUsable(image) ||
        WQMAppIconLooksLikeKnownPlaceholder(image) ||
        WQMAppIconIsKnownGenericPlaceholderImage(image)) return NO;
    // A remote image far larger than any icon is refused before it is
    // redrawn, however small its encoded form was.
    CGFloat pixelsWide = image.size.width * MAX(image.scale, 1);
    CGFloat pixelsHigh = image.size.height * MAX(image.scale, 1);
    if (pixelsWide > 2048 || pixelsHigh > 2048) return NO;
    UIImage *rounded = WQMRoundIcon(image);
    WQMAppIconStoreDiskImage(rounded, bundleIdentifier, origin);
    if (origin) WQMAppIconSetOrigin(bundleIdentifier, origin);
    @synchronized (WQMAppIconFallbackIdentifiers()) {
        [WQMAppIconFallbackIdentifiers() removeObject:bundleIdentifier];
    }
    WQMAppIconSetMemoryImage(rounded, bundleIdentifier);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:WQMAppIconDidResolveNotification
                          object:nil
                        userInfo:@{WQMAppIconBundleIdentifierKey: bundleIdentifier}];
    });
    return YES;
}

/// Downloads one remote icon. Calls back YES only when a usable image was
/// applied (and cached); a 404, a timeout or a refused placeholder calls
/// back NO so the caller can fall through to the next source of icons
/// instead of settling on the letter tile.
static void WQMAppIconDownloadRemoteImage(NSString *artwork, NSString *bundleIdentifier,
                                          NSString *origin, NSUInteger generation,
                                          void (^completion)(BOOL applied))
{
    NSURL *url = [NSURL URLWithString:artwork];
    if (!WQMAppIconURLIsRemote(url)) { completion(NO); return; }
    WQMAppIconDownloadData(url, WQMAppIconRemoteImageByteLimit,
        ^(NSData *imageData, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = (!error && status >= 200 && status < 300 && imageData.length)
            ? [UIImage imageWithData:imageData] : nil;
        BOOL applied = NO;
        if (image) {
            // Check and apply under the generation lock: clearing the cache
            // or refreshing the sources bumps the generation under the same
            // lock, so a download that started before that cannot write its
            // icon back afterwards.
            @synchronized (WQMAppIconRemotePending()) {
                if (generation == WQMAppIconRemoteGeneration) {
                    applied = WQMAppIconApplyRemoteImage(image, bundleIdentifier, origin);
                }
            }
        }
        if (applied) WQMAppIconClearRemoteMiss(bundleIdentifier);
        completion(applied);
    });
}

static NSString *const WQMAppIconSourceURLsKey = @"WQMAppIconSourceURLs";

static NSArray<NSString *> *WQMAppIconSourceURLs(void)
{
    NSArray *stored = [NSUserDefaults.standardUserDefaults arrayForKey:WQMAppIconSourceURLsKey];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (id value in stored ?: @[]) {
        if ([value isKindOfClass:NSString.class] && [value length]) [urls addObject:value];
    }
    return urls;
}

/// Source JSON parsed once per URL per launch: bundleIdentifier -> iconURL.
static NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *
WQMAppIconSourceMaps(void)
{
    static NSMutableDictionary *maps;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ maps = [NSMutableDictionary new]; });
    return maps;
}

/// Bumped whenever the sources are refreshed or changed, so a source
/// download that started before that cannot cache its older map over the
/// fresh one when it lands.
static NSUInteger WQMAppIconSourceGeneration;

/// Callers waiting on a source download already in flight, by source URL.
/// Every icon-less app used to download the same source file at once, so
/// they all timed out together and none matched; now the first caller
/// downloads and the rest wait for that one result.
typedef void (^WQMAppIconSourceCompletion)(NSDictionary<NSString *, NSString *> *map,
                                           BOOL fetched);

static NSMutableDictionary<NSString *, NSMutableArray<WQMAppIconSourceCompletion> *> *
WQMAppIconSourceWaiters(void)
{
    static NSMutableDictionary *waiters;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ waiters = [NSMutableDictionary new]; });
    return waiters;
}

/// Downloads and parses one source, without touching the cached maps.
/// `fetched` is YES only when the source was actually read and parsed: a
/// failed fetch is not "this app is not in the source".
static void WQMAppIconDownloadSourceMap(NSString *sourceURL,
                                        void (^completion)(NSDictionary<NSString *, NSString *> *map,
                                                           BOOL fetched))
{
    NSURL *url = [NSURL URLWithString:sourceURL];
    if (!WQMAppIconURLIsRemote(url)) { completion(@{}, NO); return; }
    WQMAppIconDownloadData(url, WQMAppIconSourceByteLimit,
        ^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = (!error && status >= 200 && status < 300 && data.length)
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *apps = [json isKindOfClass:NSDictionary.class] ? json[@"apps"] : nil;
        if (![apps isKindOfClass:NSArray.class]) { completion(@{}, NO); return; }
        NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
        for (id item in apps) {
            if (map.count >= WQMAppIconSourceEntryLimit) break;
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *bundleID = item[@"bundleIdentifier"];
            NSString *matchName = item[@"matchName"];
            NSString *matchPrefix = item[@"matchPrefix"];
            NSString *iconURL = item[@"iconURL"];
            if (![iconURL isKindOfClass:NSString.class] || !iconURL.length ||
                iconURL.length > 2048 ||
                !WQMAppIconURLIsRemote([NSURL URLWithString:iconURL])) continue;
            if ([bundleID isKindOfClass:NSString.class] && bundleID.length &&
                bundleID.length <= 512 &&
                !map[bundleID]) {
                map[bundleID] = iconURL;
            }
            // An entry may instead match by app name ("matchName"), for an
            // app whose bundle identifier is not fixed (some apps are re-signed
            // under a random identifier). Only entries that say so match by
            // name; everything else still matches by bundle identifier.
            if ([matchName isKindOfClass:NSString.class] && matchName.length &&
                matchName.length <= 512) {
                NSString *key = [@"\x01name:" stringByAppendingString:matchName.lowercaseString];
                if (!map[key]) map[key] = iconURL;
            }
            // An entry may match a bundle-identifier prefix ("matchPrefix"),
            // for a family whose identifiers carry a variable suffix (web
            // push bundles). Only entries that say so match by prefix.
            if ([matchPrefix isKindOfClass:NSString.class] && matchPrefix.length &&
                matchPrefix.length <= 512) {
                NSString *key = [@"\x01prefix:" stringByAppendingString:matchPrefix];
                if (!map[key]) map[key] = iconURL;
            }
        }
        // A parsed source is cached even when it lists no icons: it was
        // read, and downloading it again for every app helps no one.
        completion([map copy], YES);
    });
}

/// Fetches (or reuses) one source's map. A failed fetch is not cached, so
/// it can be retried.
static void WQMAppIconFetchSourceMap(NSString *sourceURL,
                                     void (^completion)(NSDictionary<NSString *, NSString *> *map,
                                                        BOOL fetched))
{
    NSUInteger generation;
    @synchronized (WQMAppIconSourceMaps()) {
        NSDictionary *cached = WQMAppIconSourceMaps()[sourceURL];
        if (cached) { completion(cached, YES); return; }
        NSMutableArray *waiting = WQMAppIconSourceWaiters()[sourceURL];
        if (waiting) {
            [waiting addObject:[completion copy]];
            return;
        }
        WQMAppIconSourceWaiters()[sourceURL] = [NSMutableArray arrayWithObject:[completion copy]];
        generation = WQMAppIconSourceGeneration;
    }
    WQMAppIconDownloadSourceMap(sourceURL,
        ^(NSDictionary<NSString *, NSString *> *map, BOOL fetched) {
        NSArray *waiting;
        @synchronized (WQMAppIconSourceMaps()) {
            // Not if the source was removed, changed or refreshed while
            // this was downloading: its map is the older one.
            if (fetched && generation == WQMAppIconSourceGeneration &&
                [WQMAppIconSourceURLs() containsObject:sourceURL]) {
                WQMAppIconSourceMaps()[sourceURL] = map;
            }
            waiting = [WQMAppIconSourceWaiters()[sourceURL] copy];
            [WQMAppIconSourceWaiters() removeObjectForKey:sourceURL];
        }
        for (WQMAppIconSourceCompletion waiter in waiting) {
            waiter(map, fetched);
        }
    });
}

/// The sources were replaced (refreshed, added to or removed from): apps
/// that missed before may match now. Drop remembered misses and retry
/// attempts, invalidate lookups still running against the old sources, and
/// drop the in-memory letter tiles (real icons stay) — with the tile
/// cached, a list had no reason to ask again. Then tell the lists to
/// re-ask; every icon view hears it and re-requests its own app.
static void WQMAppIconResetRemoteMatching(void)
{
    @synchronized (WQMAppIconRemotePending()) {
        WQMAppIconRemoteGeneration++;
        [WQMAppIconRemotePending() removeAllObjects];
    }
    @synchronized (WQMAppIconRemoteMisses()) {
        [WQMAppIconRemoteMisses() removeAllObjects];
    }
    WQMAppIconPersistRemoteMisses();
    @synchronized (WQMAppIconRemoteAttempts()) {
        [WQMAppIconRemoteAttempts() removeAllObjects];
    }
    NSArray<NSString *> *letterTiles;
    @synchronized (WQMAppIconFallbackIdentifiers()) {
        letterTiles = [WQMAppIconFallbackIdentifiers() allObjects];
        [WQMAppIconFallbackIdentifiers() removeAllObjects];
    }
    for (NSString *bundleIdentifier in letterTiles) {
        [WQMAppIconMemoryCache() removeObjectForKey:bundleIdentifier];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:WQMAppIconSourcesDidChangeNotification object:nil];
    });
}

typedef void (^WQMAppIconRefreshCompletion)(BOOL success);

/// Re-downloads every source, all-or-nothing. Only when every source read
/// cleanly do the fresh maps replace the old ones and matching reset; any
/// failure leaves the old maps, misses, letter tiles and real icons
/// exactly as they were. Concurrent refreshes share the one download.
static void WQMAppIconRefreshSources(BOOL evictCachedIcons, WQMAppIconRefreshCompletion completion)
{
    static BOOL refreshing;
    static NSMutableArray<WQMAppIconRefreshCompletion> *waiters;
    NSArray<NSString *> *sources = WQMAppIconSourceURLs();
    if (!sources.count) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        }
        return;
    }
    @synchronized (WQMAppIconService.class) {
        if (refreshing) {
            if (completion) [waiters addObject:[completion copy]];
            return;
        }
        refreshing = YES;
        waiters = [NSMutableArray array];
        if (completion) [waiters addObject:[completion copy]];
    }
    NSUInteger generation;
    @synchronized (WQMAppIconSourceMaps()) {
        generation = ++WQMAppIconSourceGeneration;
    }
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *fresh =
        [NSMutableDictionary dictionary];
    __block NSUInteger remaining = sources.count;
    __block BOOL allFetched = YES;
    for (NSString *sourceURL in sources) {
        WQMAppIconDownloadSourceMap(sourceURL,
            ^(NSDictionary<NSString *, NSString *> *map, BOOL fetched) {
            BOOL done = NO;
            BOOL success = NO;
            NSArray<WQMAppIconRefreshCompletion> *callbacks = nil;
            @synchronized (WQMAppIconSourceMaps()) {
                if (fetched) fresh[sourceURL] = map;
                else allFetched = NO;
                if (--remaining > 0) return;
                done = YES;
                // The list itself changed under us (a source added or
                // removed, which already reset matching): do not put
                // these maps back over that.
                success = allFetched && generation == WQMAppIconSourceGeneration &&
                    [sources isEqualToArray:WQMAppIconSourceURLs()];
                if (success) {
                    [WQMAppIconSourceMaps() removeAllObjects];
                    [WQMAppIconSourceMaps() addEntriesFromDictionary:fresh];
                }
            }
            if (!done) return;
            @synchronized (WQMAppIconService.class) {
                refreshing = NO;
                callbacks = [waiters copy];
                waiters = nil;
            }
            if (success) {
                // Manual refresh: remote cached icons may be stale (URL
                // changed, entry removed, same URL new image, old truncated
                // match). Local system/bundle icons are not stale because a
                // source changed, so only remote icons are dropped.
                if (evictCachedIcons) WQMAppIconEvictRemoteIcons();
                WQMAppIconResetRemoteMatching();
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                for (WQMAppIconRefreshCompletion callback in callbacks) callback(success);
            });
        });
    }
}

/// Exact bundle identifier, then name, then bundle-identifier prefix
/// (matchPrefix covers a signing Team suffix appended after the
/// original identifier, SideStore included).
static NSString *WQMAppIconSourceIconURL(NSDictionary<NSString *, NSString *> *map,
                                         NSString *bundleIdentifier,
                                         NSString *displayName)
{
    NSString *iconURL = map[bundleIdentifier];
    if (iconURL.length) return iconURL;
    if (displayName.length) {
        NSString *key = [@"\x01name:" stringByAppendingString:displayName.lowercaseString];
        NSString *iconURL = map[key];
        if (iconURL.length) return iconURL;
    }
    for (NSString *key in map) {
        if ([key hasPrefix:@"\x01prefix:"] &&
            [bundleIdentifier hasPrefix:[key substringFromIndex:8]]) {
            return map[key];
        }
    }
    return nil;
}

/// Walks the user's sources in list order; the first match wins. Calls back
/// with nil when no source has this app; `definitive` is then YES only when
/// every source was actually read, so a transient download failure does
/// not turn into a remembered miss.
static void WQMAppIconLookupSourceIcon(NSString *bundleIdentifier, NSString *displayName,
                                       NSUInteger index,
                                       BOOL allFetched,
                                       void (^completion)(NSString *iconURL,
                                                          NSString *sourceURL,
                                                          BOOL definitive))
{
    NSArray<NSString *> *sources = WQMAppIconSourceURLs();
    if (index >= sources.count) { completion(nil, nil, allFetched); return; }
    NSString *sourceURL = sources[index];
    WQMAppIconFetchSourceMap(sourceURL,
        ^(NSDictionary<NSString *, NSString *> *map, BOOL fetched) {
        NSString *iconURL = WQMAppIconSourceIconURL(map, bundleIdentifier, displayName);
        if (iconURL.length) { completion(iconURL, sourceURL, YES); return; }
        WQMAppIconLookupSourceIcon(bundleIdentifier, displayName, index + 1,
                                   allFetched && fetched, completion);
    });
}

static void WQMAppIconLookupArtwork(NSString *bundleIdentifier, NSString *country,
                                    void (^completion)(NSString *artwork, BOOL definitive))
{
    NSURLComponents *components =
        [NSURLComponents componentsWithString:@"https://itunes.apple.com/lookup"];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithObjects:
        [NSURLQueryItem queryItemWithName:@"bundleId" value:bundleIdentifier],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"1"], nil];
    if (country.length) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"country" value:country]];
    }
    components.queryItems = items;
    WQMAppIconDownloadData(components.URL, WQMAppIconLookupByteLimit,
        ^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        BOOL definitive = NO;
        NSString *artwork = nil;
        if (data.length) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:NSDictionary.class]) {
                definitive = status == 200;
                NSArray *results = json[@"results"];
                if ([results isKindOfClass:NSArray.class] && results.count) {
                    NSDictionary *item = results.firstObject;
                    if ([item isKindOfClass:NSDictionary.class]) {
                        for (NSString *key in @[@"artworkUrl512", @"artworkUrl100", @"artworkUrl60"]) {
                            NSString *value = item[key];
                            if ([value isKindOfClass:NSString.class] && value.length) {
                                artwork = value;
                                break;
                            }
                        }
                    }
                }
            }
        }
        completion(artwork, definitive);
    });
}

static void WQMAppIconPostResolved(NSString *bundleIdentifier)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:WQMAppIconDidResolveNotification
                          object:nil
                        userInfo:@{WQMAppIconBundleIdentifierKey: bundleIdentifier}];
    });
}

/// The App Store lookup ended without an image: lists waiting on it settle on the letter tile.
static void WQMAppIconFinishRemote(NSString *bundleIdentifier, NSUInteger generation)
{
    BOOL current = NO;
    @synchronized (WQMAppIconRemotePending()) {
        current = generation == WQMAppIconRemoteGeneration;
        if ([WQMAppIconRemotePending()[bundleIdentifier] unsignedIntegerValue] == generation) {
            [WQMAppIconRemotePending() removeObjectForKey:bundleIdentifier];
        }
    }
    // A stale lookup finishing must not settle a list that is already
    // waiting on the fresh lookup the refresh started.
    if (!current) return;
    WQMAppIconPostResolved(bundleIdentifier);
    // A transient failure leaves the letter tile retryable once the retry
    // interval passes, but a list already showing that tile has no reason
    // to ask again on its own. Wake it then: the resolved notice makes the
    // icon view re-ask, and the retry check inside decides.
    BOOL letterTile;
    @synchronized (WQMAppIconFallbackIdentifiers()) {
        letterTile = [WQMAppIconFallbackIdentifiers() containsObject:bundleIdentifier];
    }
    if (!letterTile || WQMAppIconRemoteRecentlyMissed(bundleIdentifier)) return;
    static NSMutableSet<NSString *> *scheduled;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ scheduled = [NSMutableSet new]; });
    @synchronized (scheduled) {
        if ([scheduled containsObject:bundleIdentifier]) return;
        if (scheduled.count >= WQMAppIconRemoteMissLimit) return;
        [scheduled addObject:bundleIdentifier];
    }
    NSNumber *attempt;
    @synchronized (WQMAppIconRemoteAttempts()) {
        attempt = WQMAppIconRemoteAttempts()[bundleIdentifier];
    }
    NSTimeInterval delay = WQMAppIconRemoteRetryInterval + 0.1;
    if (attempt) {
        delay = MAX(0.1, attempt.doubleValue + WQMAppIconRemoteRetryInterval + 0.1 -
                    [NSDate date].timeIntervalSince1970);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @synchronized (scheduled) { [scheduled removeObject:bundleIdentifier]; }
        if (WQMAppIconRemoteGenerationIsCurrent(generation)) {
            WQMAppIconPostResolved(bundleIdentifier);
        }
    });
}

/// The App Store artwork lookup. `sourceDefinitive` says the subscription
/// sources were all read and none had this app: only then is an App Store
/// miss remembered, so a source that merely failed to download is retried
/// instead of the letter tile becoming final.
static void WQMAppIconRunAppStoreLookup(NSString *bundleIdentifier, NSString *country,
                                        NSInteger attempt, BOOL sourceDefinitive,
                                        NSUInteger generation)
{
    if (!WQMAppIconRemoteGenerationIsCurrent(generation)) {
        WQMAppIconFinishRemote(bundleIdentifier, generation);
        return;
    }
    WQMAppIconLookupArtwork(bundleIdentifier, country, ^(NSString *artwork, BOOL definitive) {
        if (!WQMAppIconRemoteGenerationIsCurrent(generation)) {
            WQMAppIconFinishRemote(bundleIdentifier, generation);
            return;
        }
        if (artwork.length) {
            WQMAppIconDownloadRemoteImage(artwork, bundleIdentifier,
                                          WQMAppIconOriginAppStore, generation,
                                          ^(BOOL applied) {
                // A dead artwork link is a transient failure, not a miss.
                WQMAppIconFinishRemote(bundleIdentifier, generation);
            });
            return;
        }
        if (!definitive && attempt < 1) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                WQMAppIconRunAppStoreLookup(bundleIdentifier, country, attempt + 1,
                                            sourceDefinitive, generation);
            });
            return;
        }
        if (country.length == 0) {
            WQMAppIconRunAppStoreLookup(bundleIdentifier, @"cn", 0, sourceDefinitive,
                                        generation);
            return;
        }
        if (definitive && sourceDefinitive) {
            WQMAppIconRecordRemoteMiss(bundleIdentifier);
        } else {
        }
        WQMAppIconFinishRemote(bundleIdentifier, generation);
    });
}

/// Remote order, after the system/local icon came up empty: the user's
/// icon subscription sources first (first match wins), then the App Store,
/// then the letter tile. A source icon that fails to download (a dead
/// link, a 404) falls through to the App Store instead of ending here.
static void WQMAppIconRunRemoteLookup(NSString *bundleIdentifier, NSString *displayName,
                                      NSUInteger generation)
{
    if (!WQMAppIconRemoteGenerationIsCurrent(generation)) {
        WQMAppIconFinishRemote(bundleIdentifier, generation);
        return;
    }
    if (!WQMAppIconSourceURLs().count) {
        WQMAppIconRunAppStoreLookup(bundleIdentifier, nil, 0, YES, generation);
        return;
    }
    WQMAppIconLookupSourceIcon(bundleIdentifier, displayName, 0, YES,
        ^(NSString *iconURL, NSString *sourceURL, BOOL definitive) {
        if (!WQMAppIconRemoteGenerationIsCurrent(generation)) {
            WQMAppIconFinishRemote(bundleIdentifier, generation);
            return;
        }
        if (!iconURL.length) {
            WQMAppIconRunAppStoreLookup(bundleIdentifier, nil, 0, definitive, generation);
            return;
        }
        WQMAppIconDownloadRemoteImage(iconURL, bundleIdentifier,
                                      [WQMAppIconOriginSourcePrefix
                                       stringByAppendingString:sourceURL ?: @""],
                                      generation,
                                      ^(BOOL applied) {
            if (applied) {
                WQMAppIconFinishRemote(bundleIdentifier, generation);
            } else {
                // Not definitive: the source has this app, its icon link
                // just failed this time.
                WQMAppIconRunAppStoreLookup(bundleIdentifier, nil, 0, NO, generation);
            }
        });
    });
}

static void WQMAppIconFetchRemoteIcon(NSString *bundleIdentifier, NSString *displayName)
{
    if (!bundleIdentifier.length) return;
    // A remembered miss already covers the sources as they were when it
    // was recorded; refreshing, adding or removing a source clears it.
    if (WQMAppIconRemoteRecentlyMissed(bundleIdentifier)) return;
    if (!WQMAppIconRemoteRetryDue(bundleIdentifier)) return;
    NSUInteger generation;
    @synchronized (WQMAppIconRemotePending()) {
        if (WQMAppIconRemotePending()[bundleIdentifier]) return;
        generation = WQMAppIconRemoteGeneration;
        WQMAppIconRemotePending()[bundleIdentifier] = @(generation);
    }
    WQMAppIconRecordRemoteAttempt(bundleIdentifier);
    static NSTimeInterval lastStart;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSTimeInterval delay = 0;
    @synchronized (WQMAppIconService.class) {
        // Stagger starts a little, but cap the accumulated delay: with a
        // screenful of icon-less apps the last one used to wait tens of
        // seconds before its lookup even began.
        delay = MIN(2.0, MAX(0, 0.25 - (now - lastStart)));
        lastStart = now + delay;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMAppIconRunRemoteLookup(bundleIdentifier, displayName, generation);
    });
}

@implementation WQMAppIconService

+ (UIImage *)iconForBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    if (!bundleIdentifier.length) return WQMFallbackIcon(@"", displayName);
    // Drops letter tiles rendered for the other appearance, if it changed.
    (void)WQMAppIconCurrentFallbackStyle();
    UIImage *cached = [WQMAppIconMemoryCache() objectForKey:bundleIdentifier];
    return cached ?: WQMFallbackIcon(bundleIdentifier, displayName);
}

+ (void)requestIconForBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    if (!bundleIdentifier.length) return;
    UIImage *cached = [WQMAppIconMemoryCache() objectForKey:bundleIdentifier];
    if (cached) {
        BOOL fallback = NO;
        @synchronized (WQMAppIconFallbackIdentifiers()) {
            fallback = [WQMAppIconFallbackIdentifiers() containsObject:bundleIdentifier];
        }
        if (!fallback) return;
        // The letter tile is showing. Only re-check the disk / remote when
        // a retry could actually start: a lookup already running, a
        // remembered miss, or the retry interval still running would make
        // this a wasted disk read on every row display.
        BOOL remotePending = NO;
        @synchronized (WQMAppIconRemotePending()) {
            remotePending = WQMAppIconRemotePending()[bundleIdentifier] != nil;
        }
        if (remotePending || WQMAppIconRemoteRecentlyMissed(bundleIdentifier) ||
            !WQMAppIconRemoteRetryDue(bundleIdentifier)) {
            return;
        }
        NSUInteger generation;
        @synchronized (WQMAppIconPendingIdentifiers()) {
            if (WQMAppIconPendingIdentifiers()[bundleIdentifier]) return;
            generation = WQMAppIconGeneration;
            WQMAppIconPendingIdentifiers()[bundleIdentifier] = @(generation);
        }
        NSBlockOperation *operation = [NSBlockOperation new];
        __weak NSBlockOperation *weakOperation = operation;
        [operation addExecutionBlock:^{
            BOOL current = NO;
            @synchronized (WQMAppIconPendingIdentifiers()) {
                current = !weakOperation.cancelled &&
                          generation == WQMAppIconGeneration;
                if (!current &&
                    [WQMAppIconPendingIdentifiers()[bundleIdentifier]
                        unsignedIntegerValue] == generation) {
                    [WQMAppIconPendingIdentifiers() removeObjectForKey:bundleIdentifier];
                }
            }
            if (!current) return;
            UIImage *disk = WQMAppIconDiskImage(bundleIdentifier);
            BOOL applied = NO;
            @synchronized (WQMAppIconPendingIdentifiers()) {
                // Re-read the generation at completion: a cancel or clear
                // during the disk read must not let this write back.
                if (!weakOperation.cancelled && generation == WQMAppIconGeneration) {
                    if (disk) {
                        @synchronized (WQMAppIconFallbackIdentifiers()) {
                            [WQMAppIconFallbackIdentifiers() removeObject:bundleIdentifier];
                        }
                        WQMAppIconSetMemoryImage(disk, bundleIdentifier);
                        applied = YES;
                    }
                }
                if ([WQMAppIconPendingIdentifiers()[bundleIdentifier]
                        unsignedIntegerValue] == generation) {
                    [WQMAppIconPendingIdentifiers() removeObjectForKey:bundleIdentifier];
                }
            }
            if (applied) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [NSNotificationCenter.defaultCenter
                        postNotificationName:WQMAppIconDidResolveNotification
                                      object:nil
                                    userInfo:@{WQMAppIconBundleIdentifierKey: bundleIdentifier}];
                });
            } else if (!weakOperation.cancelled &&
                       generation == WQMAppIconGeneration) {
                // Misses and the retry interval are checked inside.
                WQMAppIconFetchRemoteIcon(bundleIdentifier, displayName);
            }
        }];
        [WQMAppIconWorkQueue() addOperation:operation];
        return;
    }
    if (NSThread.isMainThread) WQMAppIconRenderScale = WQMAppIconCurrentScreenScale();
    NSUInteger generation;
    @synchronized (WQMAppIconPendingIdentifiers()) {
        if (WQMAppIconPendingIdentifiers()[bundleIdentifier]) return;
        generation = WQMAppIconGeneration;
        WQMAppIconPendingIdentifiers()[bundleIdentifier] = @(generation);
    }
    // An icon a screen waits for goes ahead of the background warm-up.
    NSBlockOperation *operation = [NSBlockOperation new];
    operation.queuePriority = NSOperationQueuePriorityVeryHigh;
    __weak NSBlockOperation *weakOperation = operation;
    [operation addExecutionBlock:^{
        BOOL current = NO;
        @synchronized (WQMAppIconPendingIdentifiers()) {
            current = !weakOperation.cancelled && generation == WQMAppIconGeneration;
            if (!current &&
                [WQMAppIconPendingIdentifiers()[bundleIdentifier]
                    unsignedIntegerValue] == generation) {
                [WQMAppIconPendingIdentifiers() removeObjectForKey:bundleIdentifier];
            }
        }
        if (!current) return;

        UIImage *diskIcon = WQMAppIconDiskImage(bundleIdentifier);
        UIImage *resolved = diskIcon ?: WQMResolveIcon(bundleIdentifier);
        BOOL actualIcon = resolved != nil;
        UIImage *icon = resolved ?: WQMFallbackIcon(bundleIdentifier, displayName);
        BOOL applied = NO;
        @synchronized (WQMAppIconPendingIdentifiers()) {
            // The generation is re-read here, at completion, not compared
            // against a copy taken before resolving: a cancel or clear that
            // landed while resolving is seen, and this stale lookup writes
            // neither the caches nor the disk, and removes only its own
            // pending entry, never a newer lookup's.
            if (!weakOperation.cancelled && generation == WQMAppIconGeneration) {
                applied = YES;
                if (actualIcon) {
                    // A disk hit is already stored: do not re-encode and
                    // rewrite it on every cold list.
                    if (!diskIcon) {
                        WQMAppIconStoreDiskImage(icon, bundleIdentifier,
                                                 WQMAppIconOriginLocal);
                        WQMAppIconSetOrigin(bundleIdentifier, WQMAppIconOriginLocal);
                    }
                    @synchronized (WQMAppIconFallbackIdentifiers()) {
                        [WQMAppIconFallbackIdentifiers() removeObject:bundleIdentifier];
                    }
                    WQMAppIconSetMemoryImage(icon, bundleIdentifier);
                } else if (![WQMAppIconMemoryCache() objectForKey:bundleIdentifier]) {
                    // A remote image may have landed while we were resolving;
                    // do not replace a real icon with the letter fallback,
                    // nor mark it as one.
                    @synchronized (WQMAppIconFallbackIdentifiers()) {
                        if (WQMAppIconFallbackIdentifiers().count < 1024) {
                            [WQMAppIconFallbackIdentifiers() addObject:bundleIdentifier];
                        }
                    }
                    WQMAppIconSetMemoryImage(icon, bundleIdentifier);
                }
            }
            if ([WQMAppIconPendingIdentifiers()[bundleIdentifier]
                    unsignedIntegerValue] == generation) {
                [WQMAppIconPendingIdentifiers() removeObjectForKey:bundleIdentifier];
            }
        }
        if (!applied) return;
        if (!actualIcon) WQMAppIconFetchRemoteIcon(bundleIdentifier, displayName);
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:WQMAppIconDidResolveNotification
                                                              object:nil
                                                            userInfo:@{WQMAppIconBundleIdentifierKey:
                                                                           bundleIdentifier}];
        });
    }];
    [WQMAppIconWorkQueue() addOperation:operation];
}

+ (void)prewarmIconsForBundleIdentifiers:(NSArray<NSString *> *)bundleIdentifiers
{
    for (NSString *bundleIdentifier in bundleIdentifiers) {
        if (!bundleIdentifier.length || [WQMAppIconMemoryCache() objectForKey:bundleIdentifier]) continue;
        NSUInteger generation;
        @synchronized (WQMAppIconWarmingIdentifiers()) {
            if (WQMAppIconWarmingIdentifiers()[bundleIdentifier]) continue;
            @synchronized (WQMAppIconPendingIdentifiers()) {
                generation = WQMAppIconGeneration;
            }
            WQMAppIconWarmingIdentifiers()[bundleIdentifier] = @(generation);
        }
        NSBlockOperation *operation = [NSBlockOperation new];
        __weak NSBlockOperation *weakOperation = operation;
        [operation addExecutionBlock:^{
            if (weakOperation.cancelled) return;
            @synchronized (WQMAppIconPendingIdentifiers()) {
                if (generation != WQMAppIconGeneration) return;
            }
            // Disk only: the memory cache stays for what is on screen.
            NSURL *url = WQMAppIconDiskURL(bundleIdentifier);
            NSURL *legacy = WQMAppIconLegacyDiskURL(bundleIdentifier);
            NSString *stored = WQMAppIconIndexStamp(bundleIdentifier);
            NSString *current = WQMAppIconStamp(bundleIdentifier);
            BOOL onDisk = (url && [NSFileManager.defaultManager fileExistsAtPath:url.path]) ||
                          (legacy && [NSFileManager.defaultManager fileExistsAtPath:legacy.path]);
            BOOL ready = onDisk && stored && (!current || [stored isEqualToString:current]);
            BOOL pending;
            @synchronized (WQMAppIconPendingIdentifiers()) {
                pending = WQMAppIconPendingIdentifiers()[bundleIdentifier] != nil;
            }
            if (!ready && !pending && ![WQMAppIconMemoryCache() objectForKey:bundleIdentifier]) {
                UIImage *resolved = WQMResolveIcon(bundleIdentifier);
                if (resolved) {
                    @synchronized (WQMAppIconPendingIdentifiers()) {
                        // A clear/cancel during resolving bumped the
                        // generation: the old icon must not be written back
                        // into the just-cleared cache.
                        if (!weakOperation.cancelled &&
                            generation == WQMAppIconGeneration) {
                            WQMAppIconStoreDiskImage(resolved, bundleIdentifier,
                                                     WQMAppIconOriginLocal);
                            WQMAppIconSetOrigin(bundleIdentifier, WQMAppIconOriginLocal);
                        }
                    }
                }
            }
        }];
        // The warming mark is dropped when the operation finishes, including
        // when it was cancelled before it ever ran (its block then does not
        // run at all, which used to leave the mark behind for good). Only
        // this operation's own mark is removed.
        operation.completionBlock = ^{
            @synchronized (WQMAppIconWarmingIdentifiers()) {
                if ([WQMAppIconWarmingIdentifiers()[bundleIdentifier]
                        unsignedIntegerValue] == generation) {
                    [WQMAppIconWarmingIdentifiers() removeObjectForKey:bundleIdentifier];
                }
            }
        };
        operation.queuePriority = NSOperationQueuePriorityVeryLow;
        operation.qualityOfService = NSQualityOfServiceUtility;
        [WQMAppIconWorkQueue() addOperation:operation];
    }
}

+ (WQMAppIconState)iconStateForBundleIdentifier:(NSString *)bundleIdentifier
{
    if (!bundleIdentifier.length) return WQMAppIconStateUnavailable;
    BOOL cached = [WQMAppIconMemoryCache() objectForKey:bundleIdentifier] != nil;
    BOOL fallback = NO;
    @synchronized (WQMAppIconFallbackIdentifiers()) {
        fallback = [WQMAppIconFallbackIdentifiers() containsObject:bundleIdentifier];
    }
    if (cached && !fallback) return WQMAppIconStateReady;
    if (!cached) return WQMAppIconStateLoading;
    // Only the letter tile so far. It is final only for a remembered
    // definitive miss (or remote icons off); a transient failure becomes
    // Loading again once the retry interval passes, so showing the row
    // asks again instead of the tile being permanent.
    if (WQMAppIconRemoteRecentlyMissed(bundleIdentifier)) {
        return WQMAppIconStateUnavailable;
    }
    BOOL remotePending = NO;
    @synchronized (WQMAppIconRemotePending()) {
        remotePending = WQMAppIconRemotePending()[bundleIdentifier] != nil;
    }
    if (remotePending) return WQMAppIconStateLoading;
    return WQMAppIconRemoteRetryDue(bundleIdentifier)
        ? WQMAppIconStateLoading : WQMAppIconStateUnavailable;
}

+ (void)cancelPendingRequests
{
    @synchronized (WQMAppIconPendingIdentifiers()) {
        WQMAppIconGeneration++;
        [WQMAppIconPendingIdentifiers() removeAllObjects];
    }
    @synchronized (WQMAppIconWarmingIdentifiers()) {
        [WQMAppIconWarmingIdentifiers() removeAllObjects];
    }
    [WQMAppIconWorkQueue() cancelAllOperations];
}

+ (NSArray<NSString *> *)iconSourceURLs
{
    return WQMAppIconSourceURLs();
}

+ (void)setIconSourceURLs:(NSArray<NSString *> *)urls
{
    NSArray<NSString *> *previous = WQMAppIconSourceURLs();
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (id value in urls ?: @[]) {
        if ([value isKindOfClass:NSString.class] && [value length] &&
            WQMAppIconURLIsRemote([NSURL URLWithString:value]) &&
            ![kept containsObject:value]) {
            [kept addObject:value];
            if (kept.count >= WQMAppIconSourceCountLimit) break;
        }
    }
    [NSUserDefaults.standardUserDefaults setObject:kept
                                            forKey:WQMAppIconSourceURLsKey];
    @synchronized (WQMAppIconSourceMaps()) {
        WQMAppIconSourceGeneration++;
        [WQMAppIconSourceMaps() removeAllObjects];
    }
    // Icons that came from a removed source go with it, instead of staying
    // cached until the next refresh or clear.
    for (NSString *sourceURL in previous) {
        if (![kept containsObject:sourceURL]) {
            WQMAppIconEvictIconsFromSource(sourceURL);
        }
    }
    WQMAppIconResetRemoteMatching();
}

+ (void)refreshIconSourcesManuallyWithCompletion:(void (^)(BOOL success))completion
{
    WQMAppIconRefreshSources(YES, completion);
}

+ (void)refreshIconSourcesOnLaunch
{
    static BOOL started;
    @synchronized (WQMAppIconService.class) {
        if (started) return;
        started = YES;
    }
    // 启动刷新图标源一次（成功才失效远程图标，照手动刷新；本地图标保留）。
    WQMAppIconRefreshSources(YES, nil);
}

+ (void)clearCache
{
    [self cancelPendingRequests];
    // Remote lookups in flight belong to the old cache too: bump their
    // generation so a download landing after the clear cannot write its
    // icon back into the emptied cache.
    @synchronized (WQMAppIconRemotePending()) {
        WQMAppIconRemoteGeneration++;
        [WQMAppIconRemotePending() removeAllObjects];
    }
    [WQMAppIconMemoryCache() removeAllObjects];
    [WQMAppIconFallbackCache() removeAllObjects];
    NSArray<NSURL *> *items = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:WQMAppIconDiskDirectory()
      includingPropertiesForKeys:nil
                         options:NSDirectoryEnumerationSkipsHiddenFiles
                           error:nil] ?: @[];
    for (NSURL *url in items) {
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    }
    @synchronized (WQMAppIconIndex()) { [WQMAppIconIndex() removeAllObjects]; }
    @synchronized (WQMAppIconOrigins()) { [WQMAppIconOrigins() removeAllObjects]; }
    @synchronized (WQMAppIconFallbackIdentifiers()) {
        [WQMAppIconFallbackIdentifiers() removeAllObjects];
    }
    @synchronized (WQMAppIconRemoteAttempts()) {
        [WQMAppIconRemoteAttempts() removeAllObjects];
    }
    // The 24-hour miss records go too: otherwise an app that missed before
    // the clear stays a letter tile for a day even though its (possibly
    // stale) icon was just thrown away, and a source added since cannot
    // match it. Then tell the lists to ask again.
    @synchronized (WQMAppIconRemoteMisses()) {
        [WQMAppIconRemoteMisses() removeAllObjects];
    }
    WQMAppIconPersistRemoteMisses();
    // Parsed icon-source maps and placeholder digests are caches
    // too: drop them so the next lookup re-downloads the source
    // index and re-derives placeholders. Source URLs themselves
    // are a user setting and stay.
    @synchronized (WQMAppIconSourceMaps()) {
        WQMAppIconSourceGeneration++;
        [WQMAppIconSourceMaps() removeAllObjects];
    }
    @synchronized (WQMAppIconDigestOwners()) {
        [WQMAppIconDigestOwners() removeAllObjects];
    }
    @synchronized (WQMAppIconGenericPlaceholderDigests()) {
        [WQMAppIconGenericPlaceholderDigests() removeAllObjects];
    }
    [NSUserDefaults.standardUserDefaults
        removeObjectForKey:@"WQMAppIconGenericPlaceholderDigests"];
    // Rewrite the emptied tables, so a delayed save queued before the clear
    // cannot resurrect entries for files that are gone.
    WQMAppIconSaveIndexSoon();
    WQMAppIconSaveOriginsSoon();
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:WQMAppIconSourcesDidChangeNotification object:nil];
    });
}

@end
