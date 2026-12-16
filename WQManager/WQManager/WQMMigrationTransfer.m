#import "WQMMigrationTransfer.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMMigrationArchive.h"
#import "WQMLanguageManager.h"
#import "WQAppsSupport.h"
#import <TargetConditionals.h>
#import <arpa/inet.h>

static BOOL WQMMigrationLocalHost(NSString *host)
{
    if (host.length >= 2 && [host hasPrefix:@"["] && [host hasSuffix:@"]"]) {
        host = [host substringWithRange:NSMakeRange(1, host.length - 2)];
    }
    struct in_addr ipv4 = {0};
    if (inet_pton(AF_INET, host.UTF8String, &ipv4) == 1) {
        uint32_t address = ntohl(ipv4.s_addr);
#if DEBUG && (TARGET_OS_SIMULATOR || TARGET_OS_OSX)
        if (address == INADDR_LOOPBACK && [NSProcessInfo.processInfo.environment[@"WQM_UI_WIFI_LOOPBACK"] boolValue]) return YES;
#endif
        return (address & 0xff000000) == 0x0a000000 || (address & 0xfff00000) == 0xac100000 ||
            (address & 0xffff0000) == 0xc0a80000 || (address & 0xffff0000) == 0xa9fe0000;
    }
    struct in6_addr ipv6 = {0};
    return inet_pton(AF_INET6, host.UTF8String, &ipv6) == 1 && (ipv6.s6_addr[0] & 0xfe) == 0xfc;
}

@implementation WQMMigrationCode

+ (NSString *)codeWithDownloadURL:(NSURL *)url digest:(NSString *)digest
{
    if (!url || !digest.length) return nil;
    NSURLComponents *components = [NSURLComponents new];
    components.scheme = @"wqmanager";
    components.host = @"receive";
    components.queryItems = @[[NSURLQueryItem queryItemWithName:@"url" value:url.absoluteString],
                              [NSURLQueryItem queryItemWithName:@"sha256" value:digest]];
    return [self parse:components.string] ? components.string : nil;
}

+ (instancetype)parse:(NSString *)code
{
    return [self parse:code legacy:NO];
}

+ (BOOL)isLegacyCode:(NSString *)code
{
    return [self parse:code legacy:YES] != nil;
}

+ (instancetype)parse:(NSString *)code legacy:(BOOL)legacy
{
    if (!code.length || code.length > 700) return nil;
    NSURLComponents *input = [NSURLComponents componentsWithString:
        [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    if (![input.scheme isEqualToString:@"wqmanager"] || ![input.host isEqualToString:@"receive"] ||
        input.path.length || input.user || input.password || input.port || input.fragment ||
        input.queryItems.count != (legacy ? 3 : 2)) return nil;
    NSString *downloadLink = nil;
    NSString *digest = nil;
    BOOL hasKey = NO;
    for (NSURLQueryItem *item in input.queryItems) {
        if ([item.name isEqualToString:@"url"]) downloadLink = item.value;
        if ([item.name isEqualToString:@"sha256"]) digest = item.value;
        if ([item.name isEqualToString:@"key"]) hasKey = item.value.length > 0;
    }
    if (hasKey != legacy) return nil;
    NSCharacterSet *notHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    if (!downloadLink.length || digest.length != 64 || [digest rangeOfCharacterFromSet:notHex].location != NSNotFound) return nil;
    NSURLComponents *download = [NSURLComponents componentsWithString:downloadLink];
    if (![download.scheme isEqualToString:@"http"] || !download.host.length || download.user || download.password ||
        download.query || download.fragment || download.port.integerValue < 1024 || download.port.integerValue > 65535 ||
        !WQMMigrationLocalHost(download.host)) return nil;
    NSString *path = download.percentEncodedPath;
    if (![path hasPrefix:@"/"] || path.length != 37) return nil;
    NSUUID *token = [[NSUUID alloc] initWithUUIDString:[path substringFromIndex:1]];
    if (!token || ![path isEqualToString:[@"/" stringByAppendingString:token.UUIDString.lowercaseString]]) return nil;
    WQMMigrationCode *result = [self new];
    result->_URL = download.URL;
    result->_digest = digest;
    return result;
}

@end

static NSError *WQMMigrationNetworkError(NSString *message)
{
    return [NSError errorWithDomain:@"WQMMigrationTransfer" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

@interface WQMMigrationTransfer () <NSURLSessionDownloadDelegate>
@end

@implementation WQMMigrationTransfer {
    WQMMigrationCode *_code;
    NSURLSession *_session;
    NSURLSessionDownloadTask *_task;
    NSProgress *_cancellation;
    NSURL *_folder;
    int64_t _limit;
    BOOL _verifying;
    BOOL _importing;
    void (^_progress)(int64_t, int64_t);
    void (^_verificationStarted)(void);
    void (^_importStarted)(void);
    void (^_completion)(WQMBackupRecord *, NSError *);
}

- (void)receiveCode:(WQMMigrationCode *)code
           progress:(void (^)(int64_t, int64_t))progress
          verifying:(void (^)(void))verifying
          importing:(void (^)(void))importing
         completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    if (_completion) return;
    _code = code;
    _progress = [progress copy];
    _verificationStarted = [verifying copy];
    _importStarted = [importing copy];
    _completion = [completion copy];
    _cancellation = [NSProgress discreteProgressWithTotalUnitCount:1];

    uint64_t freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
    _limit = freeBytes > WQM_MIN_FREE_SPACE ? (int64_t)((freeBytes - WQM_MIN_FREE_SPACE) / 2) : 0;
    if (!_limit) {
        [self finish:nil error:WQMMigrationNetworkError(WQML(@"MIGRATION_SPACE_ERROR", @"空间不足，设备需要同时容纳下载文件和解包后的备份。"))];
        return;
    }
    _folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"WQMImport-Migration-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:_folder withIntermediateDirectories:NO
                    attributes:@{NSFilePosixPermissions:@0700} error:&error]) {
        _folder = nil;
        [self finish:nil error:error];
        return;
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.allowsCellularAccess = NO;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.timeoutIntervalForRequest = 25;
    config.timeoutIntervalForResource = 15 * 60;
    _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    _task = [_session downloadTaskWithURL:code.URL];
    [_task resume];
}

- (void)cancel
{
    if (!_completion || _importing) return;
    [_cancellation cancel];
    if (!_verifying) [self finish:nil error:nil];
}

- (void)finish:(WQMBackupRecord *)backup error:(NSError *)error
{
    void (^completion)(WQMBackupRecord *, NSError *) = _completion;
    _completion = nil;
    [_session invalidateAndCancel];
    _session = nil;
    _task = nil;
    if (_folder) [NSFileManager.defaultManager removeItemAtURL:_folder error:nil];
    _folder = nil;
    _verifying = _importing = NO;
    _progress = nil;
    _verificationStarted = nil;
    _importStarted = nil;
    if (completion) completion(backup, error);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler
{
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)written totalBytesExpectedToWrite:(int64_t)total
{
    if (task != _task) return;
    if (written > _limit || total > _limit) {
        [self finish:nil error:WQMMigrationNetworkError(WQML(@"MIGRATION_SPACE_ERROR", @"空间不足，设备需要同时容纳下载文件和解包后的备份。"))];
        return;
    }
    if (_progress) _progress(written, total);
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didFinishDownloadingToURL:(NSURL *)location
{
    if (task != _task) return;
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    int64_t total = response.expectedContentLength;
    if (![response isKindOfClass:NSHTTPURLResponse.class] || response.statusCode != 200 ||
        total <= 0 || total != task.countOfBytesReceived || total > _limit) {
        [self finish:nil error:WQMMigrationNetworkError(WQML(@"MIGRATION_RESPONSE_ERROR", @"备份下载不完整。请确认发送设备的分享仍在运行，然后重试。"))];
        return;
    }
    NSURL *file = [_folder URLByAppendingPathComponent:@"Received.wqmtransfer"];
    NSURL *package = [_folder URLByAppendingPathComponent:@"Backup.wqbackup" isDirectory:YES];
    NSError *error = nil;
    if (![NSFileManager.defaultManager moveItemAtURL:location toURL:file error:&error]) {
        [self finish:nil error:error];
        return;
    }
    _verifying = YES;
    if (_verificationStarted) _verificationStarted();
    NSString *digest = _code.digest;
    NSProgress *cancellation = _cancellation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *verifyError = nil;
        BOOL ok = [WQMMigrationArchive unpackFile:file expectedDigest:digest toNewDirectory:package
                                    cancellation:cancellation error:&verifyError];
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (cancellation.cancelled || !ok) {
                [self finish:nil error:cancellation.cancelled ? nil : verifyError];
                return;
            }
            self->_importing = YES;
            if (self->_importStarted) self->_importStarted();
            [[WQMBackupArchiveService new] importStagedMigrationAtURL:package
                completion:^(WQMBackupRecord *backup, NSError *importError) {
                    [self finish:backup error:importError];
                }];
        });
    });
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    if (task != _task || _verifying) return;
    [self finish:nil error:WQMMigrationNetworkError(WQML(@"MIGRATION_RESPONSE_ERROR", @"备份下载不完整。请确认发送设备的分享仍在运行，然后重试。"))];
}

@end
