#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQAppsSupport.h"
#import "WQMBackupSelection.h"
#import "WQAccessSafety.h"
#import "WQMBackupStorage.h"

NSNotificationName const WQMBackupStoreDidChangeNotification = @"WQMBackupStoreDidChangeNotification";

static NSString *const kWQMBackupManifestName = @"manifest.plist";
static NSString *const kWQMBackupVerificationDirectoryName = @".verification";
static NSString *const kWQMBackupVerifiedAtKey = @"VerifiedAt";
static NSString *const kWQMBackupVerificationFailedAtKey = @"FailedAt";
static NSString *gWQMBackupRootForTesting;

static NSArray<NSString *> *WQMCanonicalParts(NSArray<NSString *> *parts)
{
    NSSet *allowed = [NSSet setWithObjects:@"Documents", @"Library", @"tmp", nil];
    NSMutableSet *seen = [NSMutableSet set];
    for (id part in parts) {
        if (![part isKindOfClass:NSString.class] || ![allowed containsObject:part]) return @[];
        [seen addObject:part];
    }
    NSMutableArray *ordered = [NSMutableArray new];
    for (NSString *name in @[@"Documents", @"Library", @"tmp"]) {
        if ([seen containsObject:name]) [ordered addObject:name];
    }
    return ordered;
}

@implementation WQMBackupRecord

+ (nullable instancetype)recordAtPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error
{
    NSString *manifestPath = [path stringByAppendingPathComponent:kWQMBackupManifestName];
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:manifestPath];
    if (![manifest isKindOfClass:NSDictionary.class]) {
        if (error) *error = WQML(@"BACKUP_ERROR_MANIFEST_MISSING", @"备份清单不存在或格式错误");
        return nil;
    }
    WQMBackupRecord *record = [self recordFromManifest:manifest path:path checkPayload:YES error:error];
    if (!record) return nil;
    NSString *fingerprint = WQAppsSupportFileFingerprint(manifestPath);
    if (!fingerprint) {
        if (error) *error = WQML(@"BACKUP_ERROR_MANIFEST_UNREADABLE", @"备份清单无法读取");
        return nil;
    }
    record.manifestFingerprint = fingerprint;
    record.origin = [WQMBackupRegistry originForPath:path
                                         fingerprint:[WQMBackupRegistry contentDigestOfFingerprint:fingerprint]];
    return record;
}

+ (nullable instancetype)recordFromManifest:(NSDictionary *)manifest path:(NSString *)path
                               checkPayload:(BOOL)checkPayload error:(NSString *_Nullable *_Nullable)error
{
    if (![manifest isKindOfClass:NSDictionary.class]) {
        if (error) *error = WQML(@"BACKUP_ERROR_MANIFEST_MISSING", @"备份清单不存在或格式错误");
        return nil;
    }
    if (!WQAppsSupportIsBool(manifest[@"Complete"]) || ![manifest[@"Complete"] boolValue]) {
        if (error) *error = WQML(@"BACKUP_ERROR_INCOMPLETE", @"备份未标记为完整");
        return nil;
    }
    NSNumber *format = manifest[@"Format"];
    if (!WQAppsSupportIsInteger(format) || (format.unsignedIntegerValue != 2 && format.unsignedIntegerValue != 3)) {
        if (error) *error = WQML(@"BACKUP_ERROR_UNSUPPORTED_FORMAT", @"不支持的备份格式");
        return nil;
    }
    NSString *bundleID = manifest[@"BundleID"];
    if (!WQAppsSupportBundleIDValid(bundleID)) {
        if (error) *error = WQML(@"BACKUP_ERROR_INVALID_BUNDLE_ID", @"备份中的 Bundle ID 无效");
        return nil;
    }
    NSDate *created = manifest[@"Created"];
    NSArray *parts = manifest[@"Parts"];
    NSDictionary *hashes = manifest[@"PartHashes"];
    if (![created isKindOfClass:NSDate.class] || ![parts isKindOfClass:NSArray.class] ||
        ![hashes isKindOfClass:NSDictionary.class]) {
        if (error) *error = WQML(@"BACKUP_ERROR_MANIFEST_FIELDS", @"备份清单字段缺失");
        return nil;
    }
    BOOL custom = format.unsignedIntegerValue == 3;
    NSString *scopeCode = [manifest[@"ScopeCode"] isKindOfClass:NSString.class] ? manifest[@"ScopeCode"] :
        ([parts containsObject:@"tmp"] ? @"full" : @"quick");
    NSArray *requested = custom ? [WQMBackupSelection canonicalPaths:manifest[@"RequestedParts"]] :
        [scopeCode isEqual:@"full"] ? @[@"Documents", @"Library", @"tmp"] :
        [scopeCode isEqual:@"quick"] ? @[@"Documents", @"Library"] : @[];
    NSArray<NSString *> *canonical = custom ? (parts.count ? [WQMBackupSelection canonicalPaths:parts] : @[]) : WQMCanonicalParts(parts);
    if (!requested || !canonical || (custom && (![manifest[@"ScopeCode"] isEqual:@"custom"] ||
        ![requested isEqualToArray:manifest[@"RequestedParts"]] || ![canonical isEqualToArray:parts] ||
        ![[NSSet setWithArray:parts] isSubsetOfSet:[NSSet setWithArray:requested]])) ||
        canonical.count != parts.count ||
        ![[NSSet setWithArray:hashes.allKeys] isEqualToSet:[NSSet setWithArray:canonical]]) {
        if (error) *error = WQML(@"BACKUP_ERROR_INVALID_PARTS", @"备份目录或哈希列表无效");
        return nil;
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    if (checkPayload && ![WQMBackupSelection validatePayloadAtPath:path parts:canonical]) {
        if (error) *error = WQML(@"BACKUP_ERROR_UNREGISTERED_CONTENT", @"备份目录包含未登记内容");
        return nil;
    }

    for (NSString *part in canonical) {
        NSString *partPath = [path stringByAppendingPathComponent:part];
        BOOL isDirectory = NO;
        if (checkPayload && (![fm fileExistsAtPath:partPath isDirectory:&isDirectory] || !isDirectory)) {
            if (error) *error = [NSString stringWithFormat:
                                 WQML(@"BACKUP_ERROR_MISSING_PART", @"备份缺少 %@ 目录"), part];
            return nil;
        }
        id hash = hashes[part];
        if (![hash isKindOfClass:NSString.class] || [hash length] == 0) {
            if (error) *error = [NSString stringWithFormat:
                                 WQML(@"BACKUP_ERROR_MISSING_HASH", @"%@ 缺少内容哈希"), part];
            return nil;
        }
    }

    WQMBackupRecord *record = [WQMBackupRecord new];
    record.path = path;
    record.bundleIdentifier = bundleID;
    record.displayName = [manifest[@"DisplayName"] isKindOfClass:NSString.class]
        ? manifest[@"DisplayName"] : bundleID;
    record.scopeCode = [manifest[@"ScopeCode"] isKindOfClass:NSString.class]
        ? manifest[@"ScopeCode"] : ([canonical containsObject:@"tmp"] ? @"full" : @"quick");
    if ([record.scopeCode isEqualToString:@"quick"]) {
        record.scopeName = WQML(@"QUICK_BACKUP", @"快速备份");
    } else if ([record.scopeCode isEqualToString:@"full"]) {
        record.scopeName = WQML(@"FULL_BACKUP", @"完整备份");
    } else if ([record.scopeCode isEqualToString:@"custom"]) {
        record.scopeName = WQML(@"CUSTOM_BACKUP", @"自定义备份");
    } else {
        record.scopeName = [manifest[@"Scope"] isKindOfClass:NSString.class]
            ? manifest[@"Scope"] : WQML(@"CUSTOM_BACKUP", @"自定义备份");
    }
    record.formatVersion = format.unsignedIntegerValue;
    record.requestedParts = requested;
    record.note = [manifest[@"Note"] isKindOfClass:NSString.class] ? manifest[@"Note"] : @"";
    record.protectedBackup = WQAppsSupportIsBool(manifest[@"Protected"]) && [manifest[@"Protected"] boolValue];
    record.reason = [manifest[@"Reason"] isKindOfClass:NSString.class]
        ? manifest[@"Reason"] : @"";
    NSMutableArray<NSString *> *excluded = [NSMutableArray new];
    for (id item in [manifest[@"ExcludedPaths"] isKindOfClass:NSArray.class] ? manifest[@"ExcludedPaths"] : @[]) {
        if ([item isKindOfClass:NSString.class]) [excluded addObject:item];
    }
    record.excludedPaths = excluded;
    record.safetyFor = [manifest[@"SafetyFor"] isKindOfClass:NSString.class] && [manifest[@"SafetyFor"] length]
        ? manifest[@"SafetyFor"] : nil;
    record.sourceDevice = [manifest[@"SourceDevice"] isKindOfClass:NSNumber.class] ? [manifest[@"SourceDevice"] longLongValue] : 0;
    record.sourceInode = [manifest[@"SourceInode"] isKindOfClass:NSNumber.class]
        ? [manifest[@"SourceInode"] unsignedLongLongValue] : 0;
    record.parts = canonical;
    record.partHashes = hashes;
    record.systemVersion = [manifest[@"SystemVersion"] isKindOfClass:NSString.class]
        ? manifest[@"SystemVersion"] : WQML(@"UNKNOWN_SYSTEM", @"未知系统");
    record.createdAt = created;
    NSNumber *totalBytes = manifest[@"TotalBytes"];
    record.totalBytes = [totalBytes isKindOfClass:NSNumber.class] ? totalBytes.unsignedLongLongValue : 0;
    return record;
}

+ (instancetype)unsupportedRecordAtPath:(NSString *)path
{
    if (![WQMBackupStore isUnsupportedBackupAtPath:path]) return nil;
    NSString *fingerprint = [WQMBackupStore unsupportedFingerprintAtPath:path];
    WQMBackupRecord *record = [WQMBackupRecord new];
    record.path = path;
    record.unsupportedFormat = YES;
    record.manifestFingerprint = fingerprint;
    record.reason = @"";
    record.note = @"";
    record.requestedParts = @[];
    record.excludedPaths = @[];
    record.parts = @[];
    record.partHashes = @{};
    record.systemVersion = @"";
    record.formatVersion = 2;
    WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
    record.origin = [WQMBackupRegistry originForPath:path fingerprint:fingerprint];
    if (entry && record.origin != WQMBackupOriginUnverified) {
        record.bundleIdentifier = entry.bundleIdentifier;
        record.displayName = entry.displayName.length ? entry.displayName : entry.bundleIdentifier;
        record.scopeCode = entry.scopeCode;
        record.scopeName = entry.scopeName;
        record.requestedParts = entry.requestedParts;
        record.createdAt = entry.createdAt;
        record.totalBytes = entry.totalBytes;
        record.note = entry.note;
        record.protectedBackup = entry.protectedBackup;
        return record;
    }
    // Not registered, or changed since: nothing more is known about it.
    record.bundleIdentifier = @"";
    record.displayName = WQML(@"BACKUP_UNSUPPORTED_PLACEHOLDER", @"不支持的旧备份");
    record.scopeCode = @"";
    record.scopeName = WQML(@"BACKUP_UNSUPPORTED_FORMAT", @"不支持的旧格式");
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    record.createdAt = attributes.fileModificationDate ?: NSDate.distantPast;
    record.totalBytes = WQMAppsSupportTreeSize(path);
    return record;
}

@end

@implementation WQMBackupGroup

- (unsigned long long)totalBytes
{
    unsigned long long total = 0;
    for (WQMBackupRecord *record in self.backups) total += record.totalBytes;
    return total;
}

- (NSDate *)latestAt
{
    return self.backups.firstObject.createdAt ?: NSDate.distantPast;
}

@end

@implementation WQMBackupStore

+ (NSString *)backupRoot
{
    if (gWQMBackupRootForTesting.length) return gWQMBackupRootForTesting;
    return WQMBackupStorage.libraryPath;
}

+ (void)setBackupRootForTesting:(NSString *)root
{
    gWQMBackupRootForTesting = [root copy];
}

+ (BOOL)isUnsupportedBackupAtPath:(NSString *)path
{
    NSDictionary *header = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"header.plist"]];
    return [header isKindOfClass:NSDictionary.class] && [header[@"Container"] isEqual:@1];
}

+ (NSString *)unsupportedFingerprintAtPath:(NSString *)path
{
    NSMutableData *both = [[NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"header.plist"]] mutableCopy];
    NSData *summary = [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"summary.enc"]];
    if (!both || !summary) return nil;
    [both appendData:summary];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(both.bytes, (CC_LONG)both.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

+ (BOOL)removeBackupAtPath:(NSString *)path error:(NSError **)error
{
    [WQMBackupStorage prepareDirectories];
    NSString *discarded = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                           [@".deleting-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (rename(path.fileSystemRepresentation, discarded.fileSystemRepresentation) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }
    int folder = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (folder >= 0) { (void)fsync(folder); close(folder); }
    [WQMBackupRegistry removeEntryForPath:path];
    [NSFileManager.defaultManager removeItemAtPath:discarded error:NULL];
    return YES;
}

+ (BOOL)registerBackup:(WQMBackupRecord *)record origin:(WQMBackupOrigin)origin safetyFor:(NSString *)safetyFor
{
    NSString *fingerprint = record.unsupportedFormat ? record.manifestFingerprint
                                             : [WQMBackupRegistry contentDigestOfFingerprint:record.manifestFingerprint];
    if (!fingerprint.length) return NO;
    WQMBackupRegistryEntry *entry = [WQMBackupRegistryEntry new];
    entry.relativePath = record.path;
    entry.origin = origin;
    entry.safetyFor = safetyFor;
    entry.fingerprint = fingerprint;
    entry.unsupportedFormat = record.unsupportedFormat;
    entry.bundleIdentifier = record.bundleIdentifier ?: @"";
    entry.displayName = record.displayName ?: @"";
    entry.scopeCode = record.scopeCode ?: @"";
    entry.scopeName = record.scopeName ?: @"";
    entry.requestedParts = record.requestedParts ?: @[];
    entry.createdAt = record.createdAt ?: NSDate.date;
    entry.totalBytes = record.totalBytes;
    entry.note = record.note ?: @"";
    entry.protectedBackup = record.protectedBackup;
    record.origin = origin;
    return [WQMBackupRegistry registerEntry:entry];
}

+ (void)adoptLegacyBackups:(NSArray<NSString *> *)relativePaths
{
    NSString *root = self.backupRoot;
    for (NSString *relative in relativePaths) {
        NSString *path = [root stringByAppendingPathComponent:relative];
        if ([WQMBackupRegistry entryForPath:path]) continue;
        WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
        if (record) [self registerBackup:record origin:WQMBackupOriginLegacy safetyFor:nil];
    }
}

+ (BOOL)updateBackup:(WQMBackupRecord *)backup note:(NSString *)note
          protected:(BOOL)protectedBackup error:(NSError **)error
{
    @synchronized(self) {
        if (backup.unsupportedFormat) {
            if (error) *error = [NSError errorWithDomain:@"WQMBackupStore" code:5 userInfo:@{
                NSLocalizedDescriptionKey: WQML(@"BACKUP_UNSUPPORTED_DETAIL", @"旧格式备份已不支持，无法恢复，只能删除。") }];
            return NO;
        }
        NSString *root = self.backupRoot.stringByStandardizingPath;
        NSString *path = backup.path.stringByStandardizingPath;
        NSString *relative = [path hasPrefix:[root stringByAppendingString:@"/"]]
            ? [path substringFromIndex:root.length + 1] : @"";
        int fd = relative.pathComponents.count == 2 ? WQOpenDirectoryNoLinks(path) : -1;
        WQMBackupRecord *fresh = fd >= 0 ? [WQMBackupRecord recordAtPath:path error:nil] : nil;
        if (fd >= 0) close(fd);
        if (!fresh || ![fresh.manifestFingerprint isEqual:backup.manifestFingerprint] || note.length > 300) {
            if (error) *error = [NSError errorWithDomain:@"WQMBackupStore" code:1 userInfo:@{
                NSLocalizedDescriptionKey: WQML(@"BACKUP_METADATA_CHANGED", @"备份已变化或备注超过 300 字，请刷新后重试。") }];
            return NO;
        }
        NSString *manifestPath = [path stringByAppendingPathComponent:kWQMBackupManifestName];
        NSMutableDictionary *manifest = [[NSDictionary dictionaryWithContentsOfFile:manifestPath] mutableCopy];
        manifest[@"Note"] = note ?: @"";
        manifest[@"Protected"] = @(protectedBackup);
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:manifest format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        int directory = WQOpenDirectoryNoLinks(path);
        int parent = WQOpenDirectoryNoLinks(path.stringByDeletingLastPathComponent);
        NSString *temporary = [NSString stringWithFormat:@".metadata-%@.plist", NSUUID.UUID.UUIDString];
        int output = parent >= 0 ? openat(parent, temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600) : -1;
        BOOL written = directory >= 0 && output >= 0 && WQWriteBytes(output, data) && fsync(output) == 0;
        if (output >= 0 && close(output) != 0) written = NO;
        WQMBackupRecord *current = written ? [WQMBackupRecord recordAtPath:path error:nil] : nil;
        written = written && [current.manifestFingerprint isEqual:backup.manifestFingerprint];
        if (written) written = renameat(parent, temporary.fileSystemRepresentation, directory, kWQMBackupManifestName.fileSystemRepresentation) == 0;
        if (written) written = WQSyncDirectory(directory) && WQSyncDirectory(parent);
        if (parent >= 0) { if (output >= 0) unlinkat(parent, temporary.fileSystemRepresentation, 0); close(parent); }
        if (directory >= 0) close(directory);
        if (!written) {
            if (error) *error = [NSError errorWithDomain:@"WQMBackupStore" code:2 userInfo:@{
                NSLocalizedDescriptionKey: WQML(@"BACKUP_METADATA_WRITE_FAILED", @"备份信息写入失败，请刷新后核对。") }];
            return NO;
        }
        // A registered backup stays registered with its new manifest; an unverified one
        // does not become verified by being edited.
        WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
        WQMBackupRecord *saved = [WQMBackupRecord recordAtPath:path error:nil];
        if (entry && saved &&
            [entry.fingerprint isEqualToString:[WQMBackupRegistry contentDigestOfFingerprint:backup.manifestFingerprint] ?: @""]) {
            entry.fingerprint = [WQMBackupRegistry contentDigestOfFingerprint:saved.manifestFingerprint] ?: @"";
            entry.note = note ?: @"";
            entry.protectedBackup = protectedBackup;
            [WQMBackupRegistry registerEntry:entry];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        return YES;
    }
}

+ (NSArray<WQMBackupRecord *> *)allBackups
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = self.backupRoot;
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray<WQMBackupRecord *> *records = [NSMutableArray new];
    NSArray<NSString *> *bundleDirectories = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    for (NSString *bundleDirectory in bundleDirectories) {
        if ([bundleDirectory hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleDirectory]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleDirectory];
        NSArray<NSString *> *backupDirectories = [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[];
        for (NSString *backupDirectory in backupDirectories) {
            if ([backupDirectory hasPrefix:@"."]) continue;
            NSString *path = [bundlePath stringByAppendingPathComponent:backupDirectory];
            WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
            if (record) [records addObject:record];
        }
    }
    // Old-format backups, listed only so they can be deleted.
    NSString *legacy = [root stringByAppendingPathComponent:@"_encrypted"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:legacy error:nil] ?: @[]) {
        if ([name hasPrefix:@"."]) continue;
        WQMBackupRecord *record = [WQMBackupRecord unsupportedRecordAtPath:[legacy stringByAppendingPathComponent:name]];
        if (record) [records addObject:record];
    }
    [records sortUsingComparator:^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
        return [b.createdAt compare:a.createdAt];
    }];
    return records;
}


/// 校验时间是「这台设备上这份备份」的本地状态，不属于备份内容：写进备份目录会被
/// WQMBackupSelection 判成未登记内容，导出时也会误导接收方。因此放在同构的隐藏
/// 元数据树里，路径由 backupRoot 下的两级相对路径唯一决定。
+ (nullable NSString *)wqm_verificationPathForBackupPath:(NSString *)path
{
    NSString *root = self.backupRoot.stringByStandardizingPath;
    NSString *standardized = path.stringByStandardizingPath;
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![standardized hasPrefix:prefix]) return nil;
    NSString *relative = [standardized substringFromIndex:prefix.length];
    NSArray<NSString *> *components = relative.pathComponents;
    if (components.count != 2) return nil;
    NSString *directory = [[root stringByAppendingPathComponent:kWQMBackupVerificationDirectoryName]
                           stringByAppendingPathComponent:components[0]];
    return [directory stringByAppendingPathComponent:
            [components[1] stringByAppendingPathExtension:@"plist"]];
}

+ (nullable NSDate *)contentVerifiedAtForPath:(NSString *)path
{
    NSString *verificationPath = [self wqm_verificationPathForBackupPath:path];
    if (!verificationPath) return nil;
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:verificationPath];
    if (![plist isKindOfClass:NSDictionary.class]) return nil;
    if ([plist[kWQMBackupVerificationFailedAtKey] isKindOfClass:NSDate.class]) return nil;
    id value = plist[kWQMBackupVerifiedAtKey];
    // 只信 NSDate：手工改过的 plist 可能存字符串或数字，按「未校验」处理。
    return [value isKindOfClass:NSDate.class] ? value : nil;
}

+ (BOOL)recordContentVerifiedForPath:(NSString *)path error:(NSError **)error
{
    return [self wqm_recordContentVerificationForPath:path passed:YES error:error];
}

+ (nullable NSDate *)contentVerificationFailedAtForPath:(NSString *)path
{
    NSString *verificationPath = [self wqm_verificationPathForBackupPath:path];
    if (!verificationPath) return nil;
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:verificationPath];
    id value = plist[kWQMBackupVerificationFailedAtKey];
    return [value isKindOfClass:NSDate.class] ? value : nil;
}

+ (BOOL)recordContentVerificationFailedForPath:(NSString *)path error:(NSError **)error
{
    return [self wqm_recordContentVerificationForPath:path passed:NO error:error];
}

+ (BOOL)wqm_recordContentVerificationForPath:(NSString *)path passed:(BOOL)passed error:(NSError **)error
{
    @synchronized (self) {
        NSString *verificationPath = [self wqm_verificationPathForBackupPath:path];
        if (!verificationPath) {
            if (error) *error = [NSError errorWithDomain:@"WQMBackupStore" code:3 userInfo:@{
                NSLocalizedDescriptionKey: WQML(@"BACKUP_VERIFY_PATH_INVALID", @"不是有效的备份目录，无法记录校验时间。") }];
            return NO;
        }
        BOOL isDirectory = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDirectory] || !isDirectory) {
            if (error) *error = [NSError errorWithDomain:@"WQMBackupStore" code:4 userInfo:@{
                NSLocalizedDescriptionKey: WQML(@"BACKUP_VERIFY_PATH_MISSING", @"备份目录已不存在，无法记录校验时间。") }];
            return NO;
        }
        NSString *directory = verificationPath.stringByDeletingLastPathComponent;
        if (![NSFileManager.defaultManager createDirectoryAtPath:directory
                                     withIntermediateDirectories:YES attributes:nil error:error]) {
            return NO;
        }
        NSMutableDictionary *state = [[NSDictionary dictionaryWithContentsOfFile:verificationPath] mutableCopy]
            ?: [NSMutableDictionary new];
        if (passed) {
            state[kWQMBackupVerifiedAtKey] = NSDate.date;
            [state removeObjectForKey:kWQMBackupVerificationFailedAtKey];
        } else {
            state[kWQMBackupVerificationFailedAtKey] = NSDate.date;
        }
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:state
                                                                format:NSPropertyListBinaryFormat_v1_0
                                                               options:0 error:error];
        if (!data) return NO;
        if (![data writeToFile:verificationPath options:NSDataWritingAtomic error:error]) return NO;
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        return YES;
    }
}

+ (NSArray<NSDictionary<NSString *, id> *> *)anomalousBackups
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = self.backupRoot;
    NSArray<NSString *> *bundleDirectories = [fm contentsOfDirectoryAtPath:root error:nil];
    if (!bundleDirectories) return @[];
    NSMutableArray<NSDictionary<NSString *, id> *> *anomalies = [NSMutableArray new];
    for (NSString *bundleDirectory in bundleDirectories) {
        if ([bundleDirectory hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleDirectory]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleDirectory];
        NSArray<NSString *> *backupDirectories = [fm contentsOfDirectoryAtPath:bundlePath error:nil];
        if (!backupDirectories) continue;
        for (NSString *backupDirectory in backupDirectories) {
            if ([backupDirectory hasPrefix:@"."]) continue;
            NSString *path = [bundlePath stringByAppendingPathComponent:backupDirectory];
            BOOL isDirectory = NO;
            if (![fm fileExistsAtPath:path isDirectory:&isDirectory] || !isDirectory) continue;
            NSString *reason = nil;
            if ([WQMBackupRecord recordAtPath:path error:&reason] != nil) continue;
            [anomalies addObject:@{
                @"path": path,
                @"name": backupDirectory,
                @"reason": reason.length ? reason : WQML(@"BACKUP_ERROR_UNREADABLE", @"备份无法读取"),
            }];
        }
    }
    [anomalies sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return anomalies;
}


+ (NSArray<WQMBackupGroup *> *)groupsForRecords:(NSArray<WQMBackupRecord *> *)records
{
    NSMutableDictionary<NSString *, NSMutableArray<WQMBackupRecord *> *> *grouped = [NSMutableDictionary new];
    NSMutableArray<NSString *> *order = [NSMutableArray new];
    for (WQMBackupRecord *record in records) {
        NSString *key = record.bundleIdentifier.length ? record.bundleIdentifier : record.displayName ?: @"";
        NSMutableArray *bucket = grouped[key];
        if (!bucket) {
            bucket = [NSMutableArray new];
            grouped[key] = bucket;
            [order addObject:key];
        }
        [bucket addObject:record];
    }

    NSMutableArray<WQMBackupGroup *> *groups = [NSMutableArray arrayWithCapacity:order.count];
    for (NSString *key in order) {
        NSArray<WQMBackupRecord *> *bucket = grouped[key];
        NSArray<WQMBackupRecord *> *sorted = [bucket sortedArrayUsingComparator:
            ^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
                return [b.createdAt compare:a.createdAt];
            }];
        WQMBackupGroup *group = [WQMBackupGroup new];
        group.bundleIdentifier = key;
        WQMBackupRecord *newest = sorted.firstObject;
        group.displayName = newest.displayName.length ? newest.displayName : key;
        group.backups = sorted;
        [groups addObject:group];
    }
    [groups sortUsingComparator:^NSComparisonResult(WQMBackupGroup *a, WQMBackupGroup *b) {
        return [b.latestAt compare:a.latestAt];
    }];
    return groups;
}

@end
