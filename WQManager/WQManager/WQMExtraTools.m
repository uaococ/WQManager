//
//  WQMExtraTools.m
//  WQManager
//
//  See WQMExtraTools.h. ZIP handling follows WQFiles' WQArchive approach
//  (local headers + central directory, store/deflate via zlib).
//

#import "WQMExtraTools.h"
#import "WQAccess.h"
#import "WQMAlertPresenter.h"
#import "WQMCardListCell.h"
#import "WQLaunchServices.h"
#import "WQMAppModel.h"
#import "WQMFilePreviewViewController.h"
#import "WQMFileAccessMark.h"
#import "WQMLanguageManager.h"
#import "WQMCacheService.h"
#import "WQMOperationStore.h"
#import "WQMSafetyPolicy.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import <dlfcn.h>
#import <sys/stat.h>
#include <unistd.h>
#import <zlib.h>

static NSString *const kWQMFavoritesKey = @"WQMFavoritePaths";
static NSString *const kWQMTokensKey = @"WQMSandboxTokens";
static NSString *const kWQMTokenRootsKey = @"WQMSandboxTokenRoots";

static void WQMShowMessage(UIViewController *presenter, NSString *title, NSString *body)
{
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:body
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

static NSString *WQMUniquePath(NSString *path)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:path]) return path;
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *base = path.lastPathComponent.stringByDeletingPathExtension;
    NSString *ext = path.pathExtension;
    for (NSUInteger i = 2; i < 1000; i++) {
        NSString *name = ext.length
            ? [NSString stringWithFormat:@"%@ %lu.%@", base, (unsigned long)i, ext]
            : [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)i];
        NSString *candidate = [dir stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:candidate]) return candidate;
    }
    return path;
}

#pragma mark - Sandbox token

typedef int64_t (*WQMConsumeTokenFn)(const char *token);
typedef int64_t (*WQMReleaseTokenFn)(int64_t handle);

/// Handles from successful consumes, released on clear.
static NSMutableArray<NSNumber *> *gWQMTokenHandles;
static BOOL gWQMTokenPermissionResidual;

static BOOL WQMConsumeToken(NSString *token)
{
    if (!token.length) return NO;
    static WQMConsumeTokenFn consume;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        consume = (WQMConsumeTokenFn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume");
    });
    if (!consume) return NO;
    int64_t handle = consume(token.UTF8String);
    if (handle < 0) return NO;
    @synchronized ([WQMExtraTools class]) {
        if (!gWQMTokenHandles) gWQMTokenHandles = [NSMutableArray new];
        [gWQMTokenHandles addObject:@(handle)];
    }
    return YES;
}

static void WQMReleaseTokenHandles(void)
{
    static WQMReleaseTokenFn releaseFn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        releaseFn = (WQMReleaseTokenFn)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
    });
    NSArray<NSNumber *> *handles;
    @synchronized ([WQMExtraTools class]) {
        handles = [gWQMTokenHandles copy] ?: @[];
        [gWQMTokenHandles removeAllObjects];
    }
    gWQMTokenPermissionResidual = NO;
    for (NSNumber *handle in handles) {
        if (!releaseFn || releaseFn(handle.longLongValue) < 0) {
            gWQMTokenPermissionResidual = YES;
        }
    }
}

/// Actual path a token covers: last ;-separated segment (Facet logic).
static NSString *WQMTokenExtractPath(NSString *token)
{
    NSString *last = [token componentsSeparatedByString:@";"].lastObject;
    NSString *path = [last stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [path hasPrefix:@"/"] ? path : nil;
}

static NSString *WQMTokenNormalizePath(NSString *path)
{
    NSString *p = path;
    while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
}

/// Covered roots, cached in memory: every grant asks, and the answer only
/// changes on import, launch re-consume or clear.
static NSArray<NSString *> *gWQMTokenRoots;
static BOOL gWQMTokenRootsLoaded;

static void WQMSetTokenRoots(NSArray<NSString *> *roots)
{
    @synchronized ([WQMExtraTools class]) {
        gWQMTokenRoots = [roots copy];
        gWQMTokenRootsLoaded = YES;
    }
    if (roots.count) {
        [NSUserDefaults.standardUserDefaults setObject:roots forKey:kWQMTokenRootsKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQMTokenRootsKey];
    }
}

static NSArray<NSString *> *WQMTokenRoots(void)
{
    @synchronized ([WQMExtraTools class]) {
        if (!gWQMTokenRootsLoaded) {
            gWQMTokenRoots = [[NSUserDefaults.standardUserDefaults
                stringArrayForKey:kWQMTokenRootsKey] copy];
            gWQMTokenRootsLoaded = YES;
        }
        return gWQMTokenRoots;
    }
}

BOOL wqm_token_covers_path(NSString *path)
{
    if (!path.length) return NO;
    NSArray<NSString *> *roots = WQMTokenRoots();
    if (!roots.count) return NO;
    NSString *normalized = path.stringByStandardizingPath;
    if ([normalized hasPrefix:@"/var/"]) {
        normalized = [@"/private" stringByAppendingString:normalized];
    }
    for (NSString *root in roots) {
        if ([normalized isEqualToString:root] ||
            [normalized hasPrefix:[root stringByAppendingString:@"/"]]) return YES;
    }
    return NO;
}

@implementation WQMExtraTools

#pragma mark Favorites

+ (NSArray<NSString *> *)favoritePaths
{
    return [NSUserDefaults.standardUserDefaults stringArrayForKey:kWQMFavoritesKey] ?: @[];
}

+ (BOOL)isFavoritePath:(NSString *)path
{
    return path.length && [[self favoritePaths] containsObject:path];
}

+ (BOOL)toggleFavoritePath:(NSString *)path
{
    if (!path.length) return NO;
    NSMutableArray<NSString *> *paths = [[self favoritePaths] mutableCopy];
    BOOL nowFavorite;
    if ([paths containsObject:path]) {
        [paths removeObject:path];
        nowFavorite = NO;
    } else {
        [paths insertObject:path atIndex:0];
        nowFavorite = YES;
    }
    [NSUserDefaults.standardUserDefaults setObject:paths forKey:kWQMFavoritesKey];
    return nowFavorite;
}

+ (void)removeFavoritePath:(NSString *)path
{
    NSMutableArray<NSString *> *paths = [[self favoritePaths] mutableCopy];
    [paths removeObject:path];
    [NSUserDefaults.standardUserDefaults setObject:paths forKey:kWQMFavoritesKey];
}

#pragma mark Sandbox token

+ (void)consumeSavedTokens
{
    // Re-check from scratch: drop handles from any earlier consume so
    // the result below is this call's real outcome, not a leftover.
    WQMReleaseTokenHandles();
    NSArray<NSString *> *tokens = [NSUserDefaults.standardUserDefaults
        stringArrayForKey:kWQMTokensKey];
    NSMutableSet<NSString *> *roots = [NSMutableSet set];
    for (NSString *token in tokens) {
        if (WQMConsumeToken(token)) {
            NSString *path = WQMTokenExtractPath(token);
            if (path) [roots addObject:WQMTokenNormalizePath(path)];
        }
    }
    // Nothing consumed (no token, or every saved one is dead): no covered
    // roots, so grants fall back to worse_query and the page lets the
    // user paste again instead of showing stale coverage.
    WQMSetTokenRoots([roots.allObjects sortedArrayUsingSelector:@selector(compare:)]);
}

+ (NSUInteger)savedTokenCount
{
    return [NSUserDefaults.standardUserDefaults stringArrayForKey:kWQMTokensKey].count;
}

+ (NSUInteger)importTokensFromPasteboard
{
    NSString *text = UIPasteboard.generalPasteboard.string;
    if (!text.length) return 0;
    NSMutableArray<NSString *> *saved = [[NSUserDefaults.standardUserDefaults
        stringArrayForKey:kWQMTokensKey] mutableCopy] ?: [NSMutableArray new];
    NSUInteger ok = 0;
    NSMutableSet<NSString *> *roots = [NSMutableSet setWithArray:WQMTokenRoots() ?: @[]];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:
                            NSCharacterSet.newlineCharacterSet]) {
        NSString *token = [line stringByTrimmingCharactersInSet:
                           NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!token.length) continue;
        if (WQMConsumeToken(token)) {
            ok++;
            NSString *path = WQMTokenExtractPath(token);
            if (path) [roots addObject:WQMTokenNormalizePath(path)];
            if (![saved containsObject:token]) [saved addObject:token];
        }
    }
    if (ok) {
        [NSUserDefaults.standardUserDefaults setObject:saved forKey:kWQMTokensKey];
        WQMSetTokenRoots([roots.allObjects sortedArrayUsingSelector:@selector(compare:)]);
    }
    return ok;
}

+ (void)clearSavedTokens
{
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQMTokensKey];
    WQMReleaseTokenHandles();
    WQMSetTokenRoots(@[]);
}

+ (BOOL)tokenPermissionResidual
{
    return gWQMTokenPermissionResidual;
}

+ (NSArray<NSString *> *)tokenCoveredRoots
{
    return WQMTokenRoots() ?: @[];
}

#pragma mark File writing

+ (nullable NSData *)readDataAtPath:(NSString *)path maxBytes:(NSUInteger)maxBytes
{
    BOOL borrowed = wq_grant_acquire(path.stringByDeletingLastPathComponent);
    NSData *data = wq_read(path, maxBytes, NULL);
    if (borrowed) wq_grant_release(path.stringByDeletingLastPathComponent);
    return data;
}

+ (BOOL)isReadOnlyPath:(NSString *)path
{
    if (!path.length) return YES;
    if ([WQMSafetyPolicy isProtectedSystemPath:path] || wq_is_backup_storage_path(path)) return YES;
    NSString *directory = path.stringByDeletingLastPathComponent;
    BOOL borrowed = wq_grant_acquire(directory);
    BOOL readOnly = WQMPathIsReadOnly(path);
    if (borrowed) wq_grant_release(directory);
    return readOnly;
}

+ (BOOL)writeData:(NSData *)data toPath:(NSString *)path error:(NSString **)error
{
    if ([WQMSafetyPolicy isProtectedSystemPath:path] || wq_is_backup_storage_path(path)) {
        if (error) *error = WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。");
        return NO;
    }
    NSString *directory = path.stringByDeletingLastPathComponent;
    BOOL borrowed = wq_grant_acquire(directory);
    NSError *writeError = nil;
    BOOL ok = [data writeToFile:path options:NSDataWritingAtomic error:&writeError];
    if (!ok) ok = [data writeToFile:path options:0 error:&writeError];
    if (borrowed) wq_grant_release(directory);
    if (!ok && error) *error = writeError.localizedDescription;
    return ok;
}

#pragma mark Clear app cache

+ (void)confirmClearCacheForApp:(WQMAppModel *)app
                      presenter:(UIViewController *)presenter
                     completion:(void (^)(BOOL))completion
{
    NSString *name = app.displayName.length ? app.displayName : app.bundleIdentifier;
    __weak UIViewController *weakPresenter = presenter;
    WQMCacheService *service = [WQMCacheService new];
    [service scanApp:app cancellation:[WQScanCancellation new]
          completion:^(WQMCleanItem *item, NSString *reason) {
        if (!item || !item.eligible) {
            WQMShowMessage(weakPresenter,
                WQML(@"CLEAR_APP_CACHE", @"清空缓存"),
                reason ?: WQML(@"CLEAN_LIMITED_REASON", @"访问、路径或缓存大小不完整"));
            if (completion) completion(NO);
            return;
        }
        if (item.bytes == 0) {
            [WQMAlertPresenter showToast:WQML(@"CLEAR_APP_CACHE_EMPTY", @"没有可清理的缓存")];
            if (completion) completion(NO);
            return;
        }
        NSString *size = WQMFormatBytes(item.bytes);
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:[NSString stringWithFormat:
                WQML(@"CLEAR_APP_CACHE_TITLE", @"清空 %@ 的缓存？"), name ?: @""]
                             message:[NSString stringWithFormat:
                WQML(@"CLEAR_APP_CACHE_MESSAGE",
                    @"将删除 Library/Caches 和 tmp 里的缓存与临时文件（约 %@），登录信息和数据保留。App 第一次打开时可能要重新加载内容。此操作不能撤销。"), size]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                                  style:UIAlertActionStyleCancel
                                                handler:^(__unused UIAlertAction *action) {
            if (completion) completion(NO);
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAR_APP_CACHE", @"清空缓存")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) {
            [service cleanItems:@[item] cancellation:[WQScanCancellation new] progress:nil step:nil
                     completion:^(unsigned long long freed, NSUInteger cleaned, NSUInteger failed, BOOL cancelled) {
                if (cleaned && !failed) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    [WQMAlertPresenter showToast:WQML(@"CLEAR_APP_CACHE_DONE", @"已清空缓存")];
                } else {
                    WQMShowMessage(weakPresenter,
                        WQML(@"CLEAR_APP_CACHE_FAILED", @"清空缓存未完全完成"),
                        WQML(@"CLEAR_APP_CACHE_FAILED_BODY",
                             @"App 可能正在运行。请在多任务界面关闭它后重试。"));
                }
                if (completion) completion(cleaned && !failed);
            }];
        }]];
        [weakPresenter presentViewController:alert animated:YES completion:nil];
    }];
}

#pragma mark Clear app data

+ (void)confirmClearDataForApp:(WQMAppModel *)app
                     presenter:(UIViewController *)presenter
                    completion:(void (^)(BOOL))completion
{
    NSString *name = app.displayName.length ? app.displayName : app.bundleIdentifier;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:
            WQML(@"CLEAR_APP_DATA_TITLE", @"清空 %@ 的数据？"), name ?: @""]
                         message:WQML(@"CLEAR_APP_DATA_MESSAGE",
            @"将删除 Documents、Library 和 tmp 里的全部内容，App 本身保留，像刚装一样。钥匙串里的登录信息不在删除范围内。此操作不能撤销。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        if (completion) completion(NO);
    }]];
    __weak UIViewController *weakPresenter = presenter;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAR_APP_DATA", @"清空数据")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        NSString *container = app.containerPath;
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindClearData
                                                         bundleIdentifier:app.bundleIdentifier];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL borrowed = wq_grant_acquire(container);
            BOOL ok = YES;
            for (NSString *relative in @[@"Documents", @"Library", @"tmp"]) {
                NSString *dir = [container stringByAppendingPathComponent:relative];
                unsigned long long freed = 0;
                if (!wq_purge_contents(dir, &freed)) {
                    struct stat st;
                    if (wq_stat(dir, &st)) ok = NO;
                }
            }
            if (borrowed) wq_grant_release(container);
            operation.status = ok ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            [WQMOperationStore updateRecord:operation];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ok) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    [WQMAlertPresenter showToast:WQML(@"CLEAR_APP_DATA_DONE", @"已清空数据")];
                } else {
                    WQMShowMessage(weakPresenter,
                        WQML(@"CLEAR_APP_DATA_FAILED", @"清空数据未完全完成"),
                        WQML(@"CLEAR_APP_DATA_FAILED_BODY",
                             @"有些文件没能删除，可能 App 正在运行。关掉它再试一次。"));
                }
                if (completion) completion(ok);
            });
        });
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - ZIP

static void WQMZipWrite16(NSMutableData *data, uint16_t value)
{
    uint8_t bytes[2] = {(uint8_t)value, (uint8_t)(value >> 8)};
    [data appendBytes:bytes length:2];
}

static void WQMZipWrite32(NSMutableData *data, uint32_t value)
{
    uint8_t bytes[4] = {(uint8_t)value, (uint8_t)(value >> 8),
                        (uint8_t)(value >> 16), (uint8_t)(value >> 24)};
    [data appendBytes:bytes length:4];
}

static uint16_t WQMZipRead16(const uint8_t *bytes)
{
    return (uint16_t)(bytes[0] | (bytes[1] << 8));
}

static uint32_t WQMZipRead32(const uint8_t *bytes)
{
    return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
           ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

/// Raw deflate (no zlib wrapper), the form ZIP entries carry.
static NSData *WQMDeflate(NSData *data)
{
    if (!data.length) return [NSData data];
    z_stream stream = {0};
    if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8,
                     Z_DEFAULT_STRATEGY) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:deflateBound(&stream, data.length)];
    stream.next_in = (Bytef *)data.bytes;
    stream.avail_in = (uInt)data.length;
    stream.next_out = out.mutableBytes;
    stream.avail_out = (uInt)out.length;
    int result = deflate(&stream, Z_FINISH);
    NSUInteger produced = stream.total_out;
    deflateEnd(&stream);
    if (result != Z_STREAM_END) return nil;
    out.length = produced;
    return out;
}

static NSData *WQMInflate(NSData *data, NSUInteger expectedLength)
{
    z_stream stream = {0};
    if (inflateInit2(&stream, -15) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:expectedLength];
    stream.next_in = (Bytef *)data.bytes;
    stream.avail_in = (uInt)data.length;
    stream.next_out = out.mutableBytes;
    stream.avail_out = (uInt)out.length;
    int result = inflate(&stream, Z_FINISH);
    NSUInteger produced = stream.total_out;
    inflateEnd(&stream);
    if (result != Z_STREAM_END && result != Z_OK) return nil;
    out.length = produced;
    return out;
}

@interface WQMExtraTools (ZIPPrivate)
+ (nullable NSString *)writeZipForPaths:(NSArray<NSString *> *)paths
                            inDirectory:(NSString *)directory
                                failure:(NSString *_Nullable *_Nullable)failure;
+ (BOOL)extractZip:(NSString *)path toDirectory:(NSString *)directory
           failure:(NSString *_Nullable *_Nullable)failure;
@end

@implementation WQMExtraTools (ZIP)

+ (BOOL)isZipPath:(NSString *)path
{
    return [path.pathExtension.lowercaseString isEqualToString:@"zip"];
}

+ (void)compressPaths:(NSArray<NSString *> *)paths
            presenter:(UIViewController *)presenter
              refresh:(void (^)(void))refresh
{
    if (!paths.count) return;
    NSString *directory = paths.firstObject.stringByDeletingLastPathComponent;
    if ([WQMSafetyPolicy isProtectedSystemPath:directory] ||
        wq_is_backup_storage_path(directory)) {
        WQMShowMessage(presenter, WQML(@"ZIP_COMPRESS_FAILED", @"压缩失败"),
                       WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。"));
        return;
    }
    __weak UIViewController *weakPresenter = presenter;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *borrowed = [NSMutableArray new];
        if (wq_grant_acquire(directory)) [borrowed addObject:directory];
        for (NSString *path in paths) {
            if (wq_grant_acquire(path)) [borrowed addObject:path];
        }
        NSString *failure = nil;
        NSString *zipPath = [self writeZipForPaths:paths inDirectory:directory
                                           failure:&failure];
        for (NSString *path in borrowed) wq_grant_release(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (refresh) refresh();
            if (zipPath) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"ZIP_COMPRESSED", @"已压缩")];
            } else {
                WQMShowMessage(weakPresenter, WQML(@"ZIP_COMPRESS_FAILED", @"压缩失败"),
                               failure ?: WQML(@"ZIP_COMPRESS_FAILED_BODY",
                                               @"有些文件没能读出来。"));
            }
        });
    });
}

+ (nullable NSString *)writeZipForPaths:(NSArray<NSString *> *)paths
                            inDirectory:(NSString *)directory
                                failure:(NSString **)failure
{
    NSFileManager *fm = NSFileManager.defaultManager;
    // Collect entries: archive name -> file path (nil path = folder entry).
    NSMutableArray<NSArray *> *entries = [NSMutableArray new];
    for (NSString *path in paths) {
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) {
            if (failure) *failure = path.lastPathComponent;
            return nil;
        }
        if (!isDirectory) {
            [entries addObject:@[path.lastPathComponent, path]];
            continue;
        }
        [entries addObject:@[[path.lastPathComponent stringByAppendingString:@"/"],
                             NSNull.null]];
        NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
        for (NSString *relative in enumerator) {
            NSString *full = [path stringByAppendingPathComponent:relative];
            BOOL childIsDirectory = NO;
            [fm fileExistsAtPath:full isDirectory:&childIsDirectory];
            NSString *name = [path.lastPathComponent
                stringByAppendingPathComponent:relative];
            if (childIsDirectory) name = [name stringByAppendingString:@"/"];
            [entries addObject:@[name, childIsDirectory ? (id)NSNull.null : (id)full]];
        }
    }

    NSMutableData *zip = [NSMutableData new];
    NSMutableData *central = [NSMutableData new];
    for (NSArray *entry in entries) {
        NSString *name = entry[0];
        NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
        NSData *raw = [entry[1] isKindOfClass:NSString.class]
            ? [NSData dataWithContentsOfFile:entry[1]] : nil;
        if ([entry[1] isKindOfClass:NSString.class] && !raw) {
            if (failure) *failure = name;
            return nil;
        }
        NSData *stored = raw.length ? WQMDeflate(raw) : nil;
        BOOL deflated = stored && stored.length < raw.length;
        NSData *payload = deflated ? stored : (raw ?: [NSData data]);
        uint32_t crc = (uint32_t)crc32(0, raw.bytes, (uInt)raw.length);
        uint32_t offset = (uint32_t)zip.length;
        uint16_t method = deflated ? 8 : 0;

        WQMZipWrite32(zip, 0x04034b50);
        WQMZipWrite16(zip, 20);
        WQMZipWrite16(zip, 0x0800); // UTF-8 names
        WQMZipWrite16(zip, method);
        WQMZipWrite16(zip, 0); WQMZipWrite16(zip, 0x21); // time, date 1980-01-01
        WQMZipWrite32(zip, crc);
        WQMZipWrite32(zip, (uint32_t)payload.length);
        WQMZipWrite32(zip, (uint32_t)raw.length);
        WQMZipWrite16(zip, (uint16_t)nameData.length);
        WQMZipWrite16(zip, 0);
        [zip appendData:nameData];
        [zip appendData:payload];

        WQMZipWrite32(central, 0x02014b50);
        WQMZipWrite16(central, 20); WQMZipWrite16(central, 20);
        WQMZipWrite16(central, 0x0800);
        WQMZipWrite16(central, method);
        WQMZipWrite16(central, 0); WQMZipWrite16(central, 0x21);
        WQMZipWrite32(central, crc);
        WQMZipWrite32(central, (uint32_t)payload.length);
        WQMZipWrite32(central, (uint32_t)raw.length);
        WQMZipWrite16(central, (uint16_t)nameData.length);
        WQMZipWrite16(central, 0); WQMZipWrite16(central, 0);
        WQMZipWrite16(central, 0); WQMZipWrite16(central, 0);
        WQMZipWrite32(central, 0);
        WQMZipWrite32(central, offset);
        [central appendData:nameData];
    }
    uint32_t centralOffset = (uint32_t)zip.length;
    [zip appendData:central];
    WQMZipWrite32(zip, 0x06054b50);
    WQMZipWrite16(zip, 0); WQMZipWrite16(zip, 0);
    WQMZipWrite16(zip, (uint16_t)entries.count);
    WQMZipWrite16(zip, (uint16_t)entries.count);
    WQMZipWrite32(zip, (uint32_t)central.length);
    WQMZipWrite32(zip, centralOffset);
    WQMZipWrite16(zip, 0);

    NSString *base = paths.count == 1
        ? paths.firstObject.lastPathComponent.stringByDeletingPathExtension
        : WQML(@"ZIP_ARCHIVE_NAME", @"归档");
    NSString *zipPath = WQMUniquePath([directory stringByAppendingPathComponent:
                                       [base stringByAppendingPathExtension:@"zip"]]);
    if (![zip writeToFile:zipPath atomically:NO]) {
        if (failure) *failure = zipPath.lastPathComponent;
        return nil;
    }
    return zipPath;
}

+ (void)extractZipAtPath:(NSString *)path
               presenter:(UIViewController *)presenter
                 refresh:(void (^)(void))refresh
{
    NSString *directory = path.stringByDeletingLastPathComponent;
    if ([WQMSafetyPolicy isProtectedSystemPath:directory] ||
        wq_is_backup_storage_path(directory)) {
        WQMShowMessage(presenter, WQML(@"ZIP_EXTRACT_FAILED", @"解压失败"),
                       WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。"));
        return;
    }
    __weak UIViewController *weakPresenter = presenter;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(directory);
        NSString *failure = nil;
        BOOL ok = [self extractZip:path toDirectory:directory failure:&failure];
        if (borrowed) wq_grant_release(directory);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (refresh) refresh();
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"ZIP_EXTRACTED", @"已解压")];
            } else {
                WQMShowMessage(weakPresenter, WQML(@"ZIP_EXTRACT_FAILED", @"解压失败"),
                               failure ?: WQML(@"ZIP_EXTRACT_FAILED_BODY",
                                               @"这个 ZIP 文件读不出来，或格式不受支持。"));
            }
        });
    });
}

+ (BOOL)extractZip:(NSString *)path toDirectory:(NSString *)directory
           failure:(NSString **)failure
{
    NSData *zip = [NSData dataWithContentsOfFile:path];
    const uint8_t *bytes = zip.bytes;
    NSUInteger length = zip.length;
    if (length < 22) return NO;
    // End of central directory: scan back over a possible comment.
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)length - 22; i >= 0 && i >= (NSInteger)length - 22 - 65536; i--) {
        if (WQMZipRead32(bytes + i) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) return NO;
    uint16_t count = WQMZipRead16(bytes + eocd + 10);
    uint32_t centralOffset = WQMZipRead32(bytes + eocd + 16);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUInteger cursor = centralOffset;
    for (uint16_t index = 0; index < count; index++) {
        if (cursor + 46 > length || WQMZipRead32(bytes + cursor) != 0x02014b50) return NO;
        uint16_t method = WQMZipRead16(bytes + cursor + 10);
        uint32_t compressedSize = WQMZipRead32(bytes + cursor + 20);
        uint32_t rawSize = WQMZipRead32(bytes + cursor + 24);
        uint16_t nameLength = WQMZipRead16(bytes + cursor + 28);
        uint16_t extraLength = WQMZipRead16(bytes + cursor + 30);
        uint16_t commentLength = WQMZipRead16(bytes + cursor + 32);
        uint32_t localOffset = WQMZipRead32(bytes + cursor + 42);
        if (cursor + 46 + nameLength > length) return NO;
        NSString *name = [[NSString alloc]
            initWithBytes:bytes + cursor + 46 length:nameLength
                 encoding:NSUTF8StringEncoding];
        cursor += 46 + nameLength + extraLength + commentLength;
        if (!name.length || [name hasPrefix:@"/"] ||
            [name.pathComponents containsObject:@".."]) continue;
        NSString *destination = [directory stringByAppendingPathComponent:name];
        if ([name hasSuffix:@"/"]) {
            [fm createDirectoryAtPath:destination withIntermediateDirectories:YES
                           attributes:nil error:nil];
            continue;
        }
        if (localOffset + 30 > length ||
            WQMZipRead32(bytes + localOffset) != 0x04034b50) return NO;
        uint16_t localNameLength = WQMZipRead16(bytes + localOffset + 26);
        uint16_t localExtraLength = WQMZipRead16(bytes + localOffset + 28);
        NSUInteger dataOffset = localOffset + 30 + localNameLength + localExtraLength;
        if (dataOffset + compressedSize > length) return NO;
        NSData *payload = [zip subdataWithRange:NSMakeRange(dataOffset, compressedSize)];
        NSData *raw = nil;
        if (method == 0) raw = payload;
        else if (method == 8) raw = WQMInflate(payload, rawSize);
        if (!raw) {
            if (failure) *failure = name;
            return NO;
        }
        [fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent
      withIntermediateDirectories:YES attributes:nil error:nil];
        destination = WQMUniquePath(destination);
        if (![raw writeToFile:destination atomically:NO]) {
            if (failure) *failure = name;
            return NO;
        }
    }
    return YES;
}

@end

#pragma mark - Favorites list

@implementation WQMFavoritesViewController {
    NSArray<NSString *> *_paths;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"FAVORITE_PATHS", @"常用路径");
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = UIColor.clearColor;
    WQMCardListTableConfigure(self.tableView);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 74;
    self.tableView.contentInset = UIEdgeInsetsMake(12, 0, 12, 0);
    [self.tableView registerClass:WQMCardListCell.class forCellReuseIdentifier:@"favorite"];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _paths = [WQMExtraTools favoritePaths];
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX((NSInteger)_paths.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMCardListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"favorite"
                                                            forIndexPath:indexPath];
    // The card leaves its own margin on every side; no chevron.
    // Corner radius matches the file list cards (16, not the shared 30).
    cell.cardView.layer.cornerRadius = 16;
    [cell setAccessorySymbol:nil];
    cell.subtitleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    if (!_paths.count) {
        [cell configureTitle:WQML(@"FAVORITE_PATHS_EMPTY", @"还没有常用路径")
                    subtitle:WQML(@"FAVORITE_PATHS_EMPTY_DETAIL",
                        @"在文件列表的路径行点星标，或长按文件收藏。")
                       image:[UIImage systemImageNamed:@"star"]];
        cell.titleLabel.hidden = NO;
        cell.iconView.tintColor = WQMTheme.textSecondaryColor;
        return cell;
    }
    NSString *path = _paths[(NSUInteger)indexPath.row];
    BOOL isDirectory = NO;
    [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDirectory];
    // Only the full path shows; no large title line above it.
    [cell configureTitle:nil subtitle:path
                   image:[UIImage systemImageNamed:isDirectory ? @"folder.fill" : @"doc.fill"]];
    cell.titleLabel.hidden = YES;
    cell.iconView.tintColor = isDirectory ? UIColor.systemBlueColor
                                           : WQMTheme.textSecondaryColor;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_paths.count) return;
    NSString *path = _paths[(NSUInteger)indexPath.row];
    BOOL isDirectory = NO;
    BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:path
                                                     isDirectory:&isDirectory];
    if (!exists) {
        // The container may just not be granted yet; browsing asks for it.
        WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
            initWithPath:path title:path.lastPathComponent];
        [self.navigationController pushViewController:lens animated:YES];
        return;
    }
    if (isDirectory) {
        WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
            initWithPath:path title:path.lastPathComponent];
        [self.navigationController pushViewController:lens animated:YES];
    } else {
        WQMFilePreviewViewController *preview = [[WQMFilePreviewViewController alloc]
            initWithFilePath:path name:path.lastPathComponent];
        [self.navigationController pushViewController:preview animated:YES];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_paths.count) return nil;
    NSString *path = _paths[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive title:nil
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        completion(YES);
        [WQMExtraTools removeFavoritePath:path];
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_paths = [WQMExtraTools favoritePaths];
        [self.tableView reloadData];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"FAVORITE_REMOVED", @"已取消收藏")];
    }];
    remove.image = [UIImage systemImageNamed:@"star.slash"];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}

@end

#pragma mark - Text editor

@implementation WQMTextEditorViewController {
    NSString *_path;
    UITextView *_textView;
    UILabel *_readOnlyLabel;
    NSStringEncoding _encoding;
}

- (instancetype)initWithPath:(NSString *)path
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _path = [path copy];
        self.title = path.lastPathComponent;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.canvasColor;
    _textView = [UITextView new];
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    _textView.editable = NO; // until the file is known writable
    _textView.backgroundColor = WQMTheme.canvasColor;
    _textView.textColor = WQMTheme.textPrimaryColor;
    _textView.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    _textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    _textView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:_textView];
    [NSLayoutConstraint activateConstraints:@[
        [_textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_textView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
    ]];
    _readOnlyLabel = [UILabel new];
    _readOnlyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _readOnlyLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    _readOnlyLabel.textColor = WQMTheme.textSecondaryColor;
    _readOnlyLabel.textAlignment = NSTextAlignmentCenter;
    _readOnlyLabel.text = WQML(@"FILE_READ_ONLY", @"只读");
    _readOnlyLabel.hidden = YES;
    [self.view addSubview:_readOnlyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_readOnlyLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:6],
        [_readOnlyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];

    NSString *path = _path;
    __weak typeof(self) weakCheck = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL readOnly = [WQMExtraTools isReadOnlyPath:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakCheck) self = weakCheck;
            if (!self) return;
            if (readOnly) {
                self->_readOnlyLabel.hidden = NO;
                return;
            }
            self->_textView.editable = YES;
            self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
                initWithTitle:WQML(@"EDITOR_SAVE", @"保存") style:UIBarButtonItemStyleDone
                       target:self action:@selector(saveTapped)];
        });
    });
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = [WQMExtraTools readDataAtPath:path maxBytes:2 * 1024 * 1024];
        NSStringEncoding encoding = NSUTF8StringEncoding;
        NSString *text = data ? [[NSString alloc] initWithData:data
                                                      encoding:NSUTF8StringEncoding] : nil;
        if (!text && data) {
            text = [NSString stringWithContentsOfFile:path usedEncoding:&encoding error:nil];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_encoding = encoding;
            self->_textView.text = text ?: @"";
            if (!text) {
                WQMShowMessage(self, WQML(@"EDITOR_LOAD_FAILED", @"读不出这个文件"),
                               WQML(@"EDITOR_LOAD_FAILED_BODY",
                                    @"文件太大，或不是文本编码。"));
            }
        });
    });
}

- (void)saveTapped
{
    [self.view endEditing:YES];
    NSData *data = [_textView.text dataUsingEncoding:_encoding ?: NSUTF8StringEncoding];
    NSString *path = _path;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *failure = nil;
        BOOL ok = [WQMExtraTools writeData:data toPath:path error:&failure];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"EDITOR_SAVED", @"已保存")];
            } else {
                WQMShowMessage(weakSelf, WQML(@"EDITOR_SAVE_FAILED", @"保存失败"),
                               failure ?: @"");
            }
        });
    });
}

@end

#pragma mark - Plist editor

@interface WQMPlistEditorViewController ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) id root;
@property (nonatomic, strong) id node;
@property (nonatomic) NSPropertyListFormat format;
@property (nonatomic, copy) void (^saveHandler)(void);
@property (nonatomic) BOOL readOnly;
- (instancetype)initWithPath:(NSString *)path root:(id)root node:(id)node
                      format:(NSPropertyListFormat)format
                 saveHandler:(void (^)(void))saveHandler title:(NSString *)title
                    readOnly:(BOOL)readOnly;
@end

static id WQMMutablePlistCopy(id object)
{
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *copy = [NSMutableDictionary new];
        for (id key in (NSDictionary *)object)
            copy[key] = WQMMutablePlistCopy(((NSDictionary *)object)[key]);
        return copy;
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *copy = [NSMutableArray new];
        for (id item in (NSArray *)object) [copy addObject:WQMMutablePlistCopy(item)];
        return copy;
    }
    return object;
}

@implementation WQMPlistEditorViewController

- (instancetype)initWithPath:(NSString *)path
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _path = [path copy];
        _readOnly = YES; // until the file is known writable
        self.title = path.lastPathComponent;
    }
    return self;
}

- (instancetype)initWithPath:(NSString *)path root:(id)root node:(id)node
                      format:(NSPropertyListFormat)format
                 saveHandler:(void (^)(void))saveHandler title:(NSString *)title
                    readOnly:(BOOL)readOnly
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _path = [path copy];
        _root = root;
        _node = node;
        _format = format;
        _saveHandler = [saveHandler copy];
        _readOnly = readOnly;
        self.title = title;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.tableView.contentInset = UIEdgeInsetsMake(12, 0, 12, 0);
    if (_node) {
        // Child page: save entry only when the file is writable. The
        // root check may not have landed before drilling in, so check
        // here too rather than trust the copied flag.
        NSString *checkPath = _path;
        __weak typeof(self) weakCheck = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL readOnly = [WQMExtraTools isReadOnlyPath:checkPath];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakCheck) self = weakCheck;
                if (!self) return;
                self->_readOnly = readOnly;
                if (!readOnly) {
                    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
                        initWithTitle:WQML(@"EDITOR_SAVE", @"保存") style:UIBarButtonItemStyleDone
                               target:self action:@selector(saveTapped)];
                }
            });
        });
        return;
    }
    // Root page: no save entry until the file is known writable; a
    // read-only plist shows 只读 in the header instead.
    {
        NSString *checkPath = _path;
        __weak typeof(self) weakCheck = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL readOnly = [WQMExtraTools isReadOnlyPath:checkPath];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakCheck) self = weakCheck;
                if (!self) return;
                self->_readOnly = readOnly;
                if (readOnly) {
                    UILabel *label = [UILabel new];
                    label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
                    label.textColor = WQMTheme.textSecondaryColor;
                    label.textAlignment = NSTextAlignmentCenter;
                    label.text = WQML(@"FILE_READ_ONLY", @"只读");
                    label.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 28);
                    self.tableView.tableHeaderView = label;
                } else {
                    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
                        initWithTitle:WQML(@"EDITOR_SAVE", @"保存") style:UIBarButtonItemStyleDone
                               target:self action:@selector(saveTapped)];
                }
            });
        });
    }
    NSString *path = _path;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = [WQMExtraTools readDataAtPath:path maxBytes:16 * 1024 * 1024];
        NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
        id plist = data ? [NSPropertyListSerialization
            propertyListWithData:data options:0 format:&format error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (!plist) {
                WQMShowMessage(self, WQML(@"EDITOR_LOAD_FAILED", @"读不出这个文件"),
                               WQML(@"PLIST_LOAD_FAILED_BODY", @"这不是能解析的 plist。"));
                return;
            }
            self->_format = format;
            self->_root = WQMMutablePlistCopy(plist);
            self->_node = self->_root;
            [self.tableView reloadData];
        });
    });
}

- (NSArray *)keys
{
    if ([_node isKindOfClass:NSDictionary.class])
        return [[_node allKeys] sortedArrayUsingSelector:@selector(compare:)];
    if ([_node isKindOfClass:NSArray.class]) {
        NSMutableArray *indexes = [NSMutableArray new];
        for (NSUInteger i = 0; i < [(NSArray *)_node count]; i++)
            [indexes addObject:@(i)];
        return indexes;
    }
    return @[];
}

- (id)valueForKey:(id)key
{
    if ([_node isKindOfClass:NSDictionary.class]) return _node[key];
    if ([_node isKindOfClass:NSArray.class])
        return _node[[(NSNumber *)key unsignedIntegerValue]];
    return nil;
}

- (void)setValue:(id)value forKey:(id)key
{
    if ([_node isKindOfClass:NSMutableDictionary.class]) _node[key] = value;
    else if ([_node isKindOfClass:NSMutableArray.class])
        _node[[(NSNumber *)key unsignedIntegerValue]] = value;
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)[self keys].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"plist"] ?:
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:@"plist"];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = WQMTheme.surfaceColor;
    cell.contentView.layer.cornerRadius = 20;
    cell.contentView.layer.cornerCurve = kCACornerCurveContinuous;
    cell.contentView.layer.masksToBounds = YES;
    id key = [self keys][(NSUInteger)indexPath.row];
    id value = [self valueForKey:key];
    cell.textLabel.text = [key description];
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    cell.textLabel.numberOfLines = 0;
    NSString *detail;
    if ([value isKindOfClass:NSDictionary.class])
        detail = [NSString stringWithFormat:@"{%lu}", (unsigned long)[value count]];
    else if ([value isKindOfClass:NSArray.class])
        detail = [NSString stringWithFormat:@"[%lu]", (unsigned long)[value count]];
    else if ([value isKindOfClass:NSData.class])
        detail = [NSString stringWithFormat:@"<%@>", WQMFormatBytes([value length])];
    else
        detail = [value description];
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:12.5
                                                             weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
    cell.detailTextLabel.numberOfLines = 0;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    id key = [self keys][(NSUInteger)indexPath.row];
    id value = [self valueForKey:key];
    if ([value isKindOfClass:NSDictionary.class] ||
        [value isKindOfClass:NSArray.class]) {
        __weak typeof(self) weakSelf = self;
        WQMPlistEditorViewController *child = [[WQMPlistEditorViewController alloc]
            initWithPath:_path root:_root node:value format:_format
             saveHandler:^{ [weakSelf saveTapped]; } title:[key description]
                readOnly:_readOnly];
        [self.navigationController pushViewController:child animated:YES];
        return;
    }
    if (_readOnly || [value isKindOfClass:NSData.class] || [value isKindOfClass:NSDate.class]) {
        WQMShowMessage(self, [key description], [value description]);
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[key description] message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [value description];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"EDITOR_SAVE", @"保存")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        id edited = text;
        if ([value isKindOfClass:NSNumber.class]) {
            const char *type = [(NSNumber *)value objCType];
            if (type && (type[0] == 'c' || type[0] == 'B')) {
                edited = @([text.lowercaseString isEqualToString:@"true"] ||
                           [text isEqualToString:@"1"] ||
                           [text.lowercaseString isEqualToString:@"yes"]);
            } else if ([text containsString:@"."]) {
                edited = @(text.doubleValue);
            } else {
                edited = @(text.longLongValue);
            }
        }
        [weakSelf setValue:edited forKey:key];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)saveTapped
{
    if (_saveHandler && _node != _root) {
        // Child page: the root page owns the write.
        void (^handler)(void) = _saveHandler;
        if (handler) handler();
        return;
    }
    id root = _root;
    NSString *path = _path;
    NSPropertyListFormat format = _format;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
                                                                  format:format
                                                                 options:0
                                                                   error:&error];
        NSString *failure = error.localizedDescription;
        BOOL ok = data && [WQMExtraTools writeData:data toPath:path error:&failure];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"EDITOR_SAVED", @"已保存")];
            } else {
                WQMShowMessage(weakSelf, WQML(@"EDITOR_SAVE_FAILED", @"保存失败"),
                               failure ?: @"");
            }
        });
    });
}

@end
