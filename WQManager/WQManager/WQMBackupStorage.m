#import "WQMBackupStorage.h"
#include <TargetConditionals.h>
#include <stdio.h>
#include <sys/stat.h>

/// Put in every library WQManager creates, so a folder of the same name made
/// by the user in the Files app is never taken for one.
static NSString *const kWQMLibraryMarker = @".wqmanager-library";
static NSString *gWQMStorageHome;

static BOOL WQMIsDirectory(NSString *path)
{
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode);
}

static BOOL WQMIsLibrary(NSString *path)
{
    return WQMIsDirectory(path) &&
        [NSFileManager.defaultManager fileExistsAtPath:[path stringByAppendingPathComponent:kWQMLibraryMarker]];
}

/// A relative path that stays inside its folder.
static BOOL WQMRelativeValid(NSString *relative)
{
    if (!relative.length || [relative hasPrefix:@"/"]) return NO;
    for (NSString *component in relative.pathComponents) {
        if ([component isEqualToString:@".."] || [component isEqualToString:@"."]) return NO;
    }
    return [relative rangeOfString:@"\0"].location == NSNotFound;
}

static NSString *WQMStandardized(NSString *path)
{
    NSString *standard = path.stringByStandardizingPath;
    // NSHomeDirectory() and URLs disagree about /private on iOS.
    if ([standard hasPrefix:@"/private/var/"]) standard = [standard substringFromIndex:@"/private".length];
    return standard;
}

@implementation WQMBackupStorage

+ (void)setHomeForTesting:(NSString *)home
{
    gWQMStorageHome = [home copy];
}

+ (NSString *)home
{
    if (gWQMStorageHome.length) return gWQMStorageHome;
#if !TARGET_OS_IPHONE || TARGET_OS_SIMULATOR
    // For tests run on a Mac or in the simulator; an app on a device keeps to its own home
    // whatever environment it is launched with.
    NSString *environment = NSProcessInfo.processInfo.environment[@"WQM_STORAGE_HOME"];
    if (environment.length) return environment;
#endif
    return NSHomeDirectory();
}

+ (NSString *)documentsPath
{
    return [self.home stringByAppendingPathComponent:@"Documents"];
}

+ (NSString *)supportRoot
{
    return [[self.home stringByAppendingPathComponent:@"Library/Application Support"]
            stringByAppendingPathComponent:@"WQManager"];
}

+ (NSString *)recoveryPath { return [self.supportRoot stringByAppendingPathComponent:@"RestoreRecovery"]; }
+ (NSString *)stagingPath { return [self.supportRoot stringByAppendingPathComponent:@"Staging"]; }
+ (NSString *)registryPath { return [self.supportRoot stringByAppendingPathComponent:@"BackupRegistry.plist"]; }
+ (NSString *)trashPath { return [self.supportRoot stringByAppendingPathComponent:@"Trash"]; }
+ (NSString *)legacyLibraryPath { return [self.documentsPath stringByAppendingPathComponent:@"AppBackups"]; }
+ (NSString *)legacyRecoveryPath { return [self.documentsPath stringByAppendingPathComponent:@"RestoreRecovery"]; }

+ (NSString *)libraryPath
{
    return [self.supportRoot stringByAppendingPathComponent:@"Backups"];
}

+ (NSArray<NSString *> *)protectedRoots
{
    return @[self.supportRoot, [self.documentsPath stringByAppendingPathComponent:@"WQManager Backups"], self.legacyLibraryPath, self.legacyRecoveryPath];
}

/// Creates `path` if missing, in protection class C (until first unlock), which new
/// files inside inherit; files cloned in keep their own. Not class B: creating
/// each file there costs about 40 ms on a device, and backups pause when the
/// phone locks anyway. Folders made B by an earlier
/// 0.7.1 build are set back to C here.
+ (BOOL)ensureDirectory:(NSString *)path excluded:(BOOL)excluded
{
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!WQMIsDirectory(path) &&
        ![manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return NO;
    }
    [manager setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} ofItemAtPath:path error:NULL];
    if (excluded) {
        [[NSURL fileURLWithPath:path isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    }
    return YES;
}

+ (void)prepareDirectories
{
    @synchronized (self) {
        NSString *library = self.libraryPath;
        if ([self ensureDirectory:library excluded:YES]) {
            NSString *marker = [library stringByAppendingPathComponent:kWQMLibraryMarker];
            if (![NSFileManager.defaultManager fileExistsAtPath:marker]) {
                [NSData.data writeToFile:marker options:NSDataWritingAtomic error:NULL];
            }
        }
        for (NSString *path in @[self.recoveryPath, self.stagingPath, self.trashPath]) {
            [self ensureDirectory:path excluded:YES];
        }
    }
}

+ (NSArray<NSArray<NSString *> *> *)storedPrefixes
{
    return @[@[@"backups:", self.libraryPath], @[@"backups:", [self.documentsPath stringByAppendingPathComponent:@"WQManager Backups"]],
             @[@"recovery:", self.recoveryPath], @[@"staging:", self.stagingPath], @[@"trash:", self.trashPath]];
}

+ (NSString *)storedPathForPath:(NSString *)path
{
    if (![path hasPrefix:@"/"]) return path ?: @"";
    NSString *standard = WQMStandardized(path);
    for (NSArray<NSString *> *pair in self.storedPrefixes) {
        NSString *root = [WQMStandardized(pair[1]) stringByAppendingString:@"/"];
        if (![standard hasPrefix:root]) continue;
        NSString *relative = [standard substringFromIndex:root.length];
        if (WQMRelativeValid(relative)) return [pair[0] stringByAppendingString:relative];
    }
    return path;
}

+ (NSString *)resolvedPathForStoredPath:(NSString *)stored
{
    if (!stored.length) return @"";
    NSDictionary<NSString *, NSString *> *roots = @{
        @"backups:": self.libraryPath, @"recovery:": self.recoveryPath,
        @"staging:": self.stagingPath, @"trash:": self.trashPath,
    };
    for (NSString *prefix in roots) {
        if (![stored hasPrefix:prefix]) continue;
        NSString *relative = [stored substringFromIndex:prefix.length];
        return WQMRelativeValid(relative) ? [roots[prefix] stringByAppendingPathComponent:relative] : @"";
    }
    if (![stored hasPrefix:@"/"]) return stored;
    // Absolute paths from 0.7.0, or from before the container moved.
    NSArray<NSArray<NSString *> *> *legacy = @[
        @[@"/Documents/AppBackups/", self.libraryPath],
        @[@"/Documents/WQManager Backups/", self.libraryPath],
        @[@"/Library/Application Support/WQManager/Backups/", self.libraryPath],
        @[@"/Documents/RestoreRecovery/", self.recoveryPath],
        @[@"/Library/Application Support/WQManager/RestoreRecovery/", self.recoveryPath],
        @[@"/Library/Application Support/WQManager/Staging/", self.stagingPath],
        @[@"/Library/Application Support/WQManager/Trash/", self.trashPath],
        @[@"/SpaceLensTrash/", self.trashPath],
    ];
    for (NSArray<NSString *> *pair in legacy) {
        NSRange range = [stored rangeOfString:pair[0] options:NSBackwardsSearch];
        if (range.location == NSNotFound) continue;
        NSString *relative = [stored substringFromIndex:NSMaxRange(range)];
        if (WQMRelativeValid(relative)) return [pair[1] stringByAppendingPathComponent:relative];
    }
    return stored;
}

@end
