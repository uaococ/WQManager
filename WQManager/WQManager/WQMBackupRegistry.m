#import "WQMBackupRegistry.h"
#import "WQMBackupStorage.h"
#include <fcntl.h>
#include <unistd.h>

static NSMutableDictionary<NSString *, WQMBackupRegistryEntry *> *gWQMRegistry;
static BOOL gWQMRegistryDamaged;
static BOOL gWQMRegistryFromPrevious;
static BOOL gWQMRegistryUnsaved;

@implementation WQMBackupRegistryEntry

- (instancetype)init
{
    self = [super init];
    _fingerprint = @"";
    _bundleIdentifier = @"";
    _displayName = @"";
    _scopeCode = @"";
    _scopeName = @"";
    _requestedParts = @[];
    _note = @"";
    _createdAt = NSDate.distantPast;
    return self;
}

- (NSDictionary *)dictionary
{
    NSMutableDictionary *row = [@{@"Origin": @(self.origin), @"Fingerprint": self.fingerprint ?: @"",
                                  @"BundleID": self.bundleIdentifier ?: @"",
                                  @"DisplayName": self.displayName ?: @"", @"ScopeCode": self.scopeCode ?: @"",
                                  @"ScopeName": self.scopeName ?: @"", @"RequestedParts": self.requestedParts ?: @[],
                                  @"Created": self.createdAt ?: NSDate.distantPast,
                                  @"Bytes": @(self.totalBytes), @"Note": self.note ?: @"",
                                  @"Protected": @(self.protectedBackup)} mutableCopy];
    if (self.safetyFor.length) row[@"SafetyFor"] = self.safetyFor;
    return row;
}

+ (instancetype)entryWithKey:(NSString *)key dictionary:(NSDictionary *)row
{
    if (![row isKindOfClass:NSDictionary.class]) return nil;
    WQMBackupRegistryEntry *entry = [WQMBackupRegistryEntry new];
    entry.relativePath = key;
    entry.origin = [row[@"Origin"] integerValue];
    if (entry.origin < WQMBackupOriginUnverified || entry.origin > WQMBackupOriginImported) return nil;
    NSString *(^string)(NSString *) = ^NSString *(NSString *name) {
        return [row[name] isKindOfClass:NSString.class] ? row[name] : @"";
    };
    entry.safetyFor = [row[@"SafetyFor"] isKindOfClass:NSString.class] ? row[@"SafetyFor"] : nil;
    entry.fingerprint = string(@"Fingerprint");
    entry.bundleIdentifier = string(@"BundleID");
    entry.displayName = string(@"DisplayName");
    entry.scopeCode = string(@"ScopeCode");
    entry.scopeName = string(@"ScopeName");
    NSArray *parts = row[@"RequestedParts"];
    entry.requestedParts = @[];
    if ([parts isKindOfClass:NSArray.class]) {
        NSMutableArray *valid = [NSMutableArray new];
        for (id part in parts) if ([part isKindOfClass:NSString.class]) [valid addObject:part];
        entry.requestedParts = valid;
    }
    entry.createdAt = [row[@"Created"] isKindOfClass:NSDate.class] ? row[@"Created"] : NSDate.distantPast;
    entry.totalBytes = [row[@"Bytes"] unsignedLongLongValue];
    entry.note = string(@"Note");
    entry.protectedBackup = [row[@"Protected"] boolValue];
    return entry;
}

@end

@implementation WQMBackupRegistry


+ (NSString *)path
{
    return WQMBackupStorage.registryPath;
}

+ (NSString *)previousPath
{
    return [[self.path stringByDeletingPathExtension] stringByAppendingString:@".previous.plist"];
}

/// The key of a backup: its stored path ("backups:bundle/name") so the registry follows
/// the library wherever it is; any other path as it is.
+ (NSString *)keyForPath:(NSString *)path
{
    NSString *stored = [WQMBackupStorage storedPathForPath:path.stringByStandardizingPath];
    return [stored hasPrefix:@"backups:"] ? [stored substringFromIndex:@"backups:".length] : stored;
}

+ (NSMutableDictionary *)readFile:(NSString *)path
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    NSDictionary *rows = [plist isKindOfClass:NSDictionary.class] ? plist[@"Entries"] : nil;
    if (![rows isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *entries = [NSMutableDictionary new];
    for (NSString *key in rows) {
        WQMBackupRegistryEntry *entry = [WQMBackupRegistryEntry entryWithKey:key dictionary:rows[key]];
        if (entry) entries[key] = entry;
    }
    return entries;
}

/// Loads once: the current version, else the previous one, else nothing (damaged when
/// a registry existed but neither version could be read).
+ (NSMutableDictionary<NSString *, WQMBackupRegistryEntry *> *)entries
{
    if (gWQMRegistry) return gWQMRegistry;
    NSFileManager *manager = NSFileManager.defaultManager;
    gWQMRegistry = [self readFile:self.path];
    if (!gWQMRegistry) {
        gWQMRegistry = [self readFile:self.previousPath];
        gWQMRegistryFromPrevious = gWQMRegistry != nil;
    }
    gWQMRegistryDamaged = !gWQMRegistry && ([manager fileExistsAtPath:self.path] || [manager fileExistsAtPath:self.previousPath]);
    if (!gWQMRegistry) gWQMRegistry = [NSMutableDictionary new];
    return gWQMRegistry;
}

+ (BOOL)incomplete
{
    @synchronized (self) {
        [self entries];
        return gWQMRegistryDamaged || gWQMRegistryFromPrevious;
    }
}

+ (BOOL)saved
{
    @synchronized (self) {
        return !gWQMRegistryUnsaved;
    }
}

/// Current version → previous; new version written beside, flushed, renamed in.
+ (BOOL)save
{
    BOOL saved = [self write];
    gWQMRegistryUnsaved = !saved;
    return saved;
}

+ (BOOL)write
{
    // A registry that existed but could not be read (current and
    // previous) is never overwritten with the partial in-memory view:
    // that would turn one unreadable file into every registration lost.
    // Fail closed; the damaged file stays for recovery.
    if (gWQMRegistryDamaged) return NO;
    NSMutableDictionary *rows = [NSMutableDictionary new];
    for (NSString *key in gWQMRegistry) rows[key] = gWQMRegistry[key].dictionary;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"Version": @1, @"Entries": rows}
                                                              format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!data) return NO;
    NSString *path = self.path;
    NSString *directory = path.stringByDeletingLastPathComponent;
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *temporary = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@".registry-%@.tmp", NSUUID.UUID.UUIDString]];
    int fd = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    BOOL written = fd >= 0 && write(fd, data.bytes, data.length) == (ssize_t)data.length &&
        (fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0);   // past the drive's cache too
    if (fd >= 0) close(fd);
    if (!written) { unlink(temporary.fileSystemRepresentation); return NO; }
    // Keep the last good version: a copy, so the current one stays in place until the rename.
    if ([self readFile:path]) {
        NSString *previousTemporary = [temporary stringByAppendingString:@".previous"];
        if ([NSFileManager.defaultManager copyItemAtPath:path toPath:previousTemporary error:NULL]) {
            rename(previousTemporary.fileSystemRepresentation, self.previousPath.fileSystemRepresentation);
        }
    }
    if (rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        unlink(temporary.fileSystemRepresentation);
        return NO;
    }
    [[NSURL fileURLWithPath:path] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    [[NSURL fileURLWithPath:self.previousPath] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    int folder = open(directory.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (folder >= 0) { (void)fsync(folder); close(folder); }
    return YES;
}

+ (WQMBackupRegistryEntry *)entryForPath:(NSString *)path
{
    @synchronized (self) {
        return self.entries[[self keyForPath:path]];
    }
}

+ (BOOL)registerEntry:(WQMBackupRegistryEntry *)entry
{
    if (!entry.relativePath.length) return NO;
    @synchronized (self) {
        NSString *key = [entry.relativePath hasPrefix:@"/"] ? [self keyForPath:entry.relativePath] : entry.relativePath;
        entry.relativePath = key;
        WQMBackupRegistryEntry *previous = self.entries[key];
        // Callers sometimes mutate the registered entry in place before
        // re-registering it; snapshot it so a failed save can put the
        // old values back, not just the old object.
        NSDictionary *previousRow = previous == entry ? previous.dictionary : nil;
        self.entries[key] = entry;
        if ([self save]) return YES;
        // Memory must not claim what disk does not have: a later save
        // would otherwise persist a change that was reported failed,
        // and origin checks would trust an unsaved registration.
        if (previousRow) {
            WQMBackupRegistryEntry *restored =
                [WQMBackupRegistryEntry entryWithKey:key dictionary:previousRow];
            if (restored) self.entries[key] = restored;
            else [self.entries removeObjectForKey:key];
        } else if (previous) {
            self.entries[key] = previous;
        } else {
            [self.entries removeObjectForKey:key];
        }
        return NO;
    }
}

+ (void)removeEntryForPath:(NSString *)path
{
    @synchronized (self) {
        NSString *key = [self keyForPath:path];
        WQMBackupRegistryEntry *previous = self.entries[key];
        if (!previous) return;
        [self.entries removeObjectForKey:key];
        if (![self save]) self.entries[key] = previous;
    }
}

+ (WQMBackupOrigin)originForPath:(NSString *)path fingerprint:(NSString *)fingerprint
{
    WQMBackupRegistryEntry *entry = [self entryForPath:path];
    if (!entry || !fingerprint.length || ![entry.fingerprint isEqualToString:fingerprint]) return WQMBackupOriginUnverified;
    return entry.origin;
}


+ (NSString *)contentDigestOfFingerprint:(NSString *)fingerprint
{
    NSString *digest = [fingerprint componentsSeparatedByString:@":"].lastObject;
    return digest.length == 64 ? digest : nil;
}

@end
