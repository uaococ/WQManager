#import "WQMAccessDiagnostics.h"
#import "WQAccessSafety.h"
#import <TargetConditionals.h>
#import <sys/sysctl.h>

#if TARGET_OS_IOS
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);
#endif

@implementation WQMAccessDiagnostics
+ (NSDictionary *)environmentWithProtectedDataAvailable:(BOOL)available
{
    NSMutableDictionary *environment = [NSMutableDictionary new];
    for (NSString *key in @[@"kern.osversion", @"hw.machine"]) {
        char value[256] = {0}; size_t length = sizeof(value);
        if (sysctlbyname(key.UTF8String, value, &length, NULL, 0) == 0)
            environment[[key isEqual:@"kern.osversion"] ? @"OSBuild" : @"Hardware"] = [NSString stringWithUTF8String:value] ?: @"unknown";
    }
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    environment[@"OSVersion"] = [NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion];
#if TARGET_OS_SIMULATOR
    // sysctl in Simulator describes the host kernel, not the iOS runtime build.
    NSString *runtimeRoot = NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"];
    NSDictionary *runtime = runtimeRoot.length ? [NSDictionary dictionaryWithContentsOfFile:
        [runtimeRoot stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"]] : nil;
    environment[@"OSBuild"] = [runtime[@"ProductBuildVersion"] isKindOfClass:NSString.class]
        ? runtime[@"ProductBuildVersion"] : @"unknown";
    environment[@"Hardware"] = NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"simulator";
#endif
    environment[@"Simulator"] = @(TARGET_OS_SIMULATOR);
    environment[@"SyntheticTarget"] = @NO;
    environment[@"ProtectedDataAvailable"] = @(available);
    environment[@"EmbeddedProfilePresent"] = @([NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"] != nil);
    NSUInteger groupCount = 0; BOOL usableGroup = NO, development = NO, signingReadable = NO;
    NSMutableArray<NSString *> *groupIdentifiers = [NSMutableArray array];
#if TARGET_OS_IOS
    SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (task) {
        CFErrorRef error = NULL;
        id groups = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), &error));
        signingReadable = error == NULL;
        if (error) CFRelease(error);
        if ([groups isKindOfClass:NSArray.class]) {
            for (id group in groups) if ([group isKindOfClass:NSString.class]) {
                groupCount++;
                if ([group length]) [groupIdentifiers addObject:group];
                NSURL *url = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
                if (url) {
                    int fd = WQOpenDirectoryNoLinks(url.path);
                    if (fd >= 0) { usableGroup = YES; close(fd); }
                }
            }
        }
        id debug = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("get-task-allow"), NULL));
        development = [debug isKindOfClass:NSNumber.class] && [debug boolValue];
        CFRelease(task);
    }
#endif
    environment[@"AppGroupEntitlementCount"] = @(groupCount);
    environment[@"AppGroupIdentifiers"] = groupIdentifiers;
    environment[@"SigningEntitlementsReadable"] = @(signingReadable);
    environment[@"UsableAppGroup"] = @(usableGroup);
    environment[@"DevelopmentEntitlement"] = @(development);
    return environment;
}
@end
