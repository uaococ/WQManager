//  WQMGestaltViewController.m
//  Gestalt 功能 ObjC 重写：暂存开关 -> 应用 diff 预览 -> 确认注销 ->
//  原位写 MobileGestalt.plist -> 读回校验 -> 注销。逻辑照 uaococ/Gestalt。
#import "WQMGestaltViewController.h"
#import "MGImageReader.h"
#import "WQAccess.h"
#import "WQMTheme.h"
#import <CommonCrypto/CommonDigest.h>
#import <WebKit/WebKit.h>
#import <fcntl.h>
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import <unistd.h>

static NSString *const kMGPath = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist";
static NSString *const kMGVaultPath = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/.gestalt_factory_vault.plist";
static NSString *const kMGVaultSHAPath = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/.gestalt_factory_vault.sha256";
static NSString *const kKeyRegionCode = @"h63QSdBCiT/z0WU6rdQv6Q";
static NSString *const kKeyRegionInfo = @"zHeENZu+wbg7PUprwNwBWg";
static NSString *const kKeyRegionSysconfig = @"yK+xavymRGZ3xWc1tb8XDg";
static NSString *const kKeyRegModel = @"97JDvERpVwO+GHtthIh7hA";
static NSString *const kKeyArtwork = @"oPeik/9e8lQWMszEjbPzng";
static NSString *const kKeyProdType = @"h9jDsbgj7xIVeIQ8S3/X3Q";
static NSString *const kKeyGreenTea = @"iyfxmLogGVIaH7aEgqwcIA";
static NSString *const kKeyNotGreenTea = @"4snMZS8LJkSctKypt2m+xA";
static NSString *const kKeyWapi = @"hiHut/WR+B9Lx/vd0WyeNg";

static NSString *WQMGestaltDocumentsPath(NSString *name)
{
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:name];
}
static NSString *WQMGestaltSavedPath(void) { return WQMGestaltDocumentsPath(@"OriginalGestalt.plist"); }
static NSString *WQMGestaltSavedSHAPath(void) { return WQMGestaltDocumentsPath(@"OriginalGestalt.sha256"); }

static NSString *WQMGestaltMachineName(void)
{
    struct utsname info;
    uname(&info);
    return [NSString stringWithUTF8String:info.machine] ?: @"";
}
static NSString *WQMGestaltBuildNumber(void)
{
    char buf[16] = {0};
    size_t len = sizeof(buf) - 1;
    if (sysctlbyname("kern.osversion", buf, &len, NULL, 0) == 0) {
        return [NSString stringWithUTF8String:buf] ?: @"未知";
    }
    return @"未知";
}
static BOOL WQMGestaltRaveSupported(void)
{
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27;
}
static BOOL WQMGestaltPatchedOS(void)
{
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion > 27) return YES;
    if (v.majorVersion == 27) {
        if (v.minorVersion > 3) return YES;
        if (v.minorVersion == 3) {
            if (v.patchVersion > 0) return YES;
            NSString *build = [WQMGestaltBuildNumber() uppercaseString];
            if ([build hasPrefix:@"24C503"]) return NO;
            if ([build hasPrefix:@"24C"]) return YES;
            return NO;
        }
        return NO;
    }
    if (v.majorVersion == 26) {
        return v.minorVersion > 7 || (v.minorVersion == 7 && v.patchVersion >= 3);
    }
    return NO;
}
static NSString *WQMGestaltSHA256(NSData *data)
{
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}
static void WQMGestaltExcludeBackup(NSString *path)
{
    NSURL *url = [NSURL fileURLWithPath:path];
    [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
}
static BOOL WQMGestaltValidatePlistData(NSData *data, NSString **errorText)
{
    if (data.length <= 256) {
        if (errorText) *errorText = [NSString stringWithFormat:@"待写入的 MobileGestalt 数据过小（%lu 字节），已拦截写入。", (unsigned long)data.length];
        return NO;
    }
    id obj = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) {
        if (errorText) *errorText = @"待写入的数据不是合法的 Plist 字典，已拦截写入。";
        return NO;
    }
    NSDictionary *extra = obj[@"CacheExtra"];
    if (![extra isKindOfClass:NSDictionary.class] || extra.count == 0) {
        if (errorText) *errorText = @"待写入的 Plist 缺少有效的 CacheExtra 字典，已拦截写入。";
        return NO;
    }
    NSData *cacheData = obj[@"CacheData"];
    if (![cacheData isKindOfClass:NSData.class] || cacheData.length == 0) {
        if (errorText) *errorText = @"待写入的 Plist 缺少有效的 CacheData 二进制段，已拦截写入。";
        return NO;
    }
    return YES;
}
static BOOL WQMGestaltValuesEqual(id a, id b)
{
    if (!a && !b) return YES;
    if (!a || !b) return NO;
    if ([a isKindOfClass:NSNumber.class] && [b isKindOfClass:NSNumber.class]) {
        BOOL boolA = CFGetTypeID((__bridge CFTypeRef)a) == CFBooleanGetTypeID();
        BOOL boolB = CFGetTypeID((__bridge CFTypeRef)b) == CFBooleanGetTypeID();
        if (boolA != boolB) return NO;
        if (boolA) return [a boolValue] == [b boolValue];
        BOOL floatA = CFNumberIsFloatType((__bridge CFNumberRef)a);
        BOOL floatB = CFNumberIsFloatType((__bridge CFNumberRef)b);
        if (floatA != floatB) return NO;
        return floatA ? [a doubleValue] == [b doubleValue]
                      : [[a stringValue] isEqualToString:[b stringValue]];
    }
    if ([a isKindOfClass:NSArray.class] && [b isKindOfClass:NSArray.class]) {
        if ([a count] != [b count]) return NO;
        for (NSUInteger i = 0; i < [a count]; i++) {
            if (!WQMGestaltValuesEqual(a[i], b[i])) return NO;
        }
        return YES;
    }
    if ([a isKindOfClass:NSDictionary.class] && [b isKindOfClass:NSDictionary.class]) {
        if ([a count] != [b count]) return NO;
        for (id key in a) {
            if (!WQMGestaltValuesEqual(a[key], b[key])) return NO;
        }
        return YES;
    }
    return [a isEqual:b];
}
static NSString *WQMGestaltFormatValue(id val)
{
    if (!val) return @"（不存在 / 已移除）";
    if ([val isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)val) == CFBooleanGetTypeID()) {
            return [val boolValue] ? @"true" : @"false";
        }
        if (CFNumberIsFloatType((__bridge CFNumberRef)val)) {
            return [NSString stringWithFormat:@"%@ (Float)", val];
        }
        return [val stringValue];
    }
    if ([val isKindOfClass:NSString.class]) return [val length] ? val : @"\"\"";
    if ([val isKindOfClass:NSData.class]) return [NSString stringWithFormat:@"<Data: %lu 字节>", (unsigned long)[val length]];
    if ([val isKindOfClass:NSArray.class]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in val) [items addObject:WQMGestaltFormatValue(item)];
        return [NSString stringWithFormat:@"[%@]", [items componentsJoinedByString:@", "]];
    }
    if ([val isKindOfClass:NSDictionary.class]) return [NSString stringWithFormat:@"<Dict: %lu 项>", (unsigned long)[val count]];
    return [val description];
}
static NSDictionary<NSString *, NSString *> *WQMGestaltUSRegByModel(void) {
    static NSDictionary *map; static dispatch_once_t once;
    dispatch_once(&once, ^{ map = @{@"A3718": @"A3473", @"A3717": @"A3473", @"A3716": @"A3473", @"A3715": @"A3472", @"A3714": @"A3472", @"A3713": @"A3472", @"A3721": @"A3447", @"A3720": @"A3447", @"A3719": @"A3447", @"A3521": @"A3258", @"A3520": @"A3258", @"A3519": @"A3258", @"A3524": @"A3256", @"A3523": @"A3256", @"A3522": @"A3256", @"A3527": @"A3257", @"A3526": @"A3257", @"A3525": @"A3257", @"A3518": @"A3260", @"A3517": @"A3260", @"A3516": @"A3260", @"A3635": @"A3575", @"A3634": @"A3575", @"A3288": @"A3081", @"A3287": @"A3081", @"A3286": @"A3081", @"A3291": @"A3082", @"A3290": @"A3082", @"A3289": @"A3082", @"A3294": @"A3083", @"A3293": @"A3083", @"A3292": @"A3083", @"A3297": @"A3084", @"A3296": @"A3084", @"A3295": @"A3084", @"A3410": @"A3212", @"A3409": @"A3212", @"A3408": @"A3212", @"A3092": @"A2846", @"A3090": @"A2846", @"A3089": @"A2846", @"A3096": @"A2847", @"A3094": @"A2847", @"A3093": @"A2847", @"A3104": @"A2848", @"A3102": @"A2848", @"A3101": @"A2848", @"A3108": @"A2849", @"A3106": @"A2849", @"A3105": @"A2849", @"A2884": @"A2649", @"A2881": @"A2649", @"A2883": @"A2649", @"A2882": @"A2649", @"A2888": @"A2632", @"A2885": @"A2632", @"A2887": @"A2632", @"A2886": @"A2632", @"A2892": @"A2650", @"A2889": @"A2650", @"A2891": @"A2650", @"A2890": @"A2650", @"A2896": @"A2651", @"A2893": @"A2651", @"A2895": @"A2651", @"A2894": @"A2651", @"A2634": @"A2482", @"A2631": @"A2482", @"A2635": @"A2482", @"A2633": @"A2482", @"A2629": @"A2481", @"A2626": @"A2481", @"A2630": @"A2481", @"A2628": @"A2481", @"A2639": @"A2483", @"A2636": @"A2483", @"A2640": @"A2483", @"A2638": @"A2483", @"A2644": @"A2484", @"A2641": @"A2484", @"A2645": @"A2484", @"A2643": @"A2484", @"A2404": @"A2172", @"A2402": @"A2172", @"A2403": @"A2172", @"A2400": @"A2176", @"A2398": @"A2176", @"A2399": @"A2176", @"A2408": @"A2341", @"A2406": @"A2341", @"A2407": @"A2341", @"A2412": @"A2342", @"A2410": @"A2342", @"A2411": @"A2342", @"A2298": @"A2275", @"A2296": @"A2275", @"A2785": @"A2595", @"A2782": @"A2595", @"A2784": @"A2595", @"A2783": @"A2595", @"A2460": @"A2301", @"A2459": @"A2301", @"A2462": @"A2379", @"A2461": @"A2379", @"A2591": @"A2589", @"A2762": @"A2435", @"A2761": @"A2435", @"A2766": @"A2764", @"A2437": @"A2764", @"A2900": @"A2899", @"A2904": @"A2903", @"A3270": @"A3267", @"A3271": @"A3269", @"A2996": @"A2995", @"A3006": @"A2837", @"A3007": @"A2926", @"A3356": @"A3355", @"A3463": @"A3460", @"A3464": @"A3462", @"A3359": @"A3358", @"A3362": @"A3361", @"A3597": @"A3596"}; });
    return map;
}

static NSDictionary<NSString *, NSString *> *WQMGestaltUSRegByProduct(void) {
    static NSDictionary *map; static dispatch_once_t once;
    dispatch_once(&once, ^{ map = @{@"iPhone12,8": @"A2275", @"iPhone13,1": @"A2176", @"iPhone13,2": @"A2172", @"iPhone13,3": @"A2341", @"iPhone13,4": @"A2342", @"iPhone14,2": @"A2483", @"iPhone14,3": @"A2484", @"iPhone14,4": @"A2481", @"iPhone14,5": @"A2482", @"iPhone14,6": @"A2595", @"iPhone14,7": @"A2649", @"iPhone14,8": @"A2632", @"iPhone15,2": @"A2650", @"iPhone15,3": @"A2651", @"iPhone15,4": @"A2846", @"iPhone15,5": @"A2847", @"iPhone16,1": @"A2848", @"iPhone16,2": @"A2849", @"iPhone17,1": @"A3083", @"iPhone17,2": @"A3084", @"iPhone17,3": @"A3081", @"iPhone17,4": @"A3082", @"iPhone17,5": @"A3212", @"iPhone18,1": @"A3256", @"iPhone18,2": @"A3257", @"iPhone18,3": @"A3258", @"iPhone18,4": @"A3260", @"iPhone18,5": @"A3575", @"iPhone19,1": @"A3471", @"iPhone19,2": @"A3472", @"iPhone19,3": @"A3473", @"iPhone19,4": @"A3447", @"iPhone19,5": @"A3471", @"iPhone19,6": @"A3472", @"iPhone19,7": @"A3473", @"iPhone19,8": @"A3447", @"iPad13,4": @"A2377", @"iPad13,5": @"A2301", @"iPad13,6": @"A2301", @"iPad13,7": @"A2301", @"iPad13,8": @"A2378", @"iPad13,9": @"A2379", @"iPad13,10": @"A2379", @"iPad13,11": @"A2379", @"iPad13,16": @"A2588", @"iPad13,17": @"A2589", @"iPad14,3": @"A2759", @"iPad14,4": @"A2435", @"iPad14,5": @"A2436", @"iPad14,6": @"A2764", @"iPad14,8": @"A2902", @"iPad14,9": @"A2903", @"iPad14,10": @"A2898", @"iPad14,11": @"A2899", @"iPad15,3": @"A3266", @"iPad15,4": @"A3267", @"iPad15,5": @"A3268", @"iPad15,6": @"A3269", @"iPad16,1": @"A2993", @"iPad16,2": @"A2995", @"iPad16,3": @"A2836", @"iPad16,4": @"A2837", @"iPad16,5": @"A2925", @"iPad16,6": @"A2926", @"iPad15,7": @"A3354", @"iPad15,8": @"A3355", @"iPad16,8": @"A3459", @"iPad16,9": @"A3460", @"iPad16,10": @"A3461", @"iPad16,11": @"A3462", @"iPad17,1": @"A3357", @"iPad17,2": @"A3358", @"iPad17,3": @"A3360", @"iPad17,4": @"A3361", @"iPad19,1": @"A3595", @"iPad19,2": @"A3596"}; });
    return map;
}

static NSDictionary<NSString *, NSString *> *WQMGestaltChinaRegByProduct(void) {
    static NSDictionary *map; static dispatch_once_t once;
    dispatch_once(&once, ^{ map = @{@"iPhone12,8": @"A2298", @"iPhone13,1": @"A2400", @"iPhone13,2": @"A2404", @"iPhone13,3": @"A2408", @"iPhone13,4": @"A2412", @"iPhone14,2": @"A2639", @"iPhone14,3": @"A2644", @"iPhone14,4": @"A2629", @"iPhone14,5": @"A2634", @"iPhone14,6": @"A2785", @"iPhone14,7": @"A2884", @"iPhone14,8": @"A2888", @"iPhone15,2": @"A2892", @"iPhone15,3": @"A2896", @"iPhone15,4": @"A3092", @"iPhone15,5": @"A3096", @"iPhone16,1": @"A3104", @"iPhone16,2": @"A3108", @"iPhone17,1": @"A3294", @"iPhone17,2": @"A3297", @"iPhone17,3": @"A3288", @"iPhone17,4": @"A3291", @"iPhone17,5": @"A3410", @"iPhone18,1": @"A3524", @"iPhone18,2": @"A3527", @"iPhone18,3": @"A3521", @"iPhone18,4": @"A3518", @"iPhone18,5": @"A3635", @"iPhone19,2": @"A3715", @"iPhone19,6": @"A3715", @"iPhone19,3": @"A3718", @"iPhone19,7": @"A3718", @"iPhone19,4": @"A3721", @"iPhone19,8": @"A3721", @"iPad13,5": @"A2460", @"iPad13,6": @"A2460", @"iPad13,7": @"A2460", @"iPad13,9": @"A2462", @"iPad13,10": @"A2462", @"iPad13,11": @"A2462", @"iPad13,17": @"A2591", @"iPad14,4": @"A2762", @"iPad14,6": @"A2766", @"iPad14,9": @"A2904", @"iPad14,11": @"A2900", @"iPad15,4": @"A3270", @"iPad15,6": @"A3271", @"iPad16,2": @"A2996", @"iPad16,4": @"A3006", @"iPad16,6": @"A3007", @"iPad15,8": @"A3356", @"iPad16,9": @"A3463", @"iPad16,11": @"A3464", @"iPad17,2": @"A3359", @"iPad17,4": @"A3362", @"iPad19,2": @"A3597"}; });
    return map;
}

static NSDictionary<NSString *, NSString *> *WQMGestaltMarketingNames(void) {
    static NSDictionary *map; static dispatch_once_t once;
    dispatch_once(&once, ^{ map = @{@"iPhone13,1": @"iPhone 12 mini", @"iPhone13,2": @"iPhone 12", @"iPhone13,3": @"iPhone 12 Pro", @"iPhone13,4": @"iPhone 12 Pro Max", @"iPhone12,8": @"iPhone SE (2nd generation)", @"iPhone14,6": @"iPhone SE (3rd generation)", @"iPhone14,2": @"iPhone 13 Pro", @"iPhone14,3": @"iPhone 13 Pro Max", @"iPhone14,4": @"iPhone 13 mini", @"iPhone14,5": @"iPhone 13", @"iPhone14,7": @"iPhone 14", @"iPhone14,8": @"iPhone 14 Plus", @"iPhone15,2": @"iPhone 14 Pro", @"iPhone15,3": @"iPhone 14 Pro Max", @"iPhone15,4": @"iPhone 15", @"iPhone15,5": @"iPhone 15 Plus", @"iPhone16,1": @"iPhone 15 Pro", @"iPhone16,2": @"iPhone 15 Pro Max", @"iPhone17,1": @"iPhone 16 Pro", @"iPhone17,2": @"iPhone 16 Pro Max", @"iPhone17,3": @"iPhone 16", @"iPhone17,4": @"iPhone 16 Plus", @"iPhone17,5": @"iPhone 16e", @"iPhone18,1": @"iPhone 17 Pro", @"iPhone18,2": @"iPhone 17 Pro Max", @"iPhone18,3": @"iPhone 17", @"iPhone18,4": @"iPhone Air", @"iPhone18,5": @"iPhone 17e", @"iPhone19,1": @"iPhone 18", @"iPhone19,5": @"iPhone 18", @"iPhone19,2": @"iPhone 18 Pro", @"iPhone19,6": @"iPhone 18 Pro", @"iPhone19,3": @"iPhone 18 Pro Max", @"iPhone19,7": @"iPhone 18 Pro Max", @"iPhone19,4": @"iPhone Duo", @"iPhone19,8": @"iPhone Duo", @"iPad13,4": @"iPad Pro 11-inch (3rd generation)", @"iPad13,5": @"iPad Pro 11-inch (3rd generation)", @"iPad13,6": @"iPad Pro 11-inch (3rd generation)", @"iPad13,7": @"iPad Pro 11-inch (3rd generation)", @"iPad13,8": @"iPad Pro 12.9-inch (5th generation)", @"iPad13,9": @"iPad Pro 12.9-inch (5th generation)", @"iPad13,10": @"iPad Pro 12.9-inch (5th generation)", @"iPad13,11": @"iPad Pro 12.9-inch (5th generation)", @"iPad14,3": @"iPad Pro 11-inch (4th generation)", @"iPad14,4": @"iPad Pro 11-inch (4th generation)", @"iPad14,5": @"iPad Pro 12.9-inch (6th generation)", @"iPad14,6": @"iPad Pro 12.9-inch (6th generation)", @"iPad13,16": @"iPad Air (5th generation)", @"iPad13,17": @"iPad Air (5th generation)", @"iPad14,8": @"iPad Air 11-inch (M2)", @"iPad14,9": @"iPad Air 11-inch (M2)", @"iPad14,10": @"iPad Air 13-inch (M2)", @"iPad14,11": @"iPad Air 13-inch (M2)", @"iPad15,3": @"iPad Air 11-inch (M3)", @"iPad15,4": @"iPad Air 11-inch (M3)", @"iPad15,5": @"iPad Air 13-inch (M3)", @"iPad15,6": @"iPad Air 13-inch (M3)", @"iPad16,8": @"iPad Air 11-inch (M4)", @"iPad16,9": @"iPad Air 11-inch (M4)", @"iPad16,10": @"iPad Air 13-inch (M4)", @"iPad16,11": @"iPad Air 13-inch (M4)", @"iPad16,1": @"iPad mini (A17 Pro)", @"iPad16,2": @"iPad mini (A17 Pro)", @"iPad19,1": @"iPad mini (A20 Pro)", @"iPad19,2": @"iPad mini (A20 Pro)", @"iPad16,3": @"iPad Pro 11-inch (M4)", @"iPad16,4": @"iPad Pro 11-inch (M4)", @"iPad16,5": @"iPad Pro 13-inch (M4)", @"iPad16,6": @"iPad Pro 13-inch (M4)", @"iPad17,1": @"iPad Pro 11-inch (M5)", @"iPad17,2": @"iPad Pro 11-inch (M5)", @"iPad17,3": @"iPad Pro 13-inch (M5)", @"iPad17,4": @"iPad Pro 13-inch (M5)", @"iPad15,7": @"iPad (A16)", @"iPad15,8": @"iPad (A16)"}; });
    return map;
}

static NSArray<NSDictionary *> *WQMGestaltRegionGroups(void) {
    static NSArray *groups; static dispatch_once_t once;
    dispatch_once(&once, ^{ groups = @[@{@"types": @[@"iPhone13,1"], @"numbers": @{@"us": @"A2176", @"jp": @"A2398", @"tw": @"A2399", @"hk": @"A2400", @"sg": @"A2399", @"uk": @"A2399", @"de": @"A2399"}}, @{@"types": @[@"iPhone13,2"], @"numbers": @{@"us": @"A2172", @"jp": @"A2402", @"tw": @"A2403", @"hk": @"A2404", @"sg": @"A2403", @"uk": @"A2403", @"de": @"A2403"}}, @{@"types": @[@"iPhone13,3"], @"numbers": @{@"us": @"A2341", @"jp": @"A2406", @"tw": @"A2407", @"hk": @"A2408", @"sg": @"A2407", @"uk": @"A2407", @"de": @"A2407"}}, @{@"types": @[@"iPhone13,4"], @"numbers": @{@"us": @"A2342", @"jp": @"A2410", @"tw": @"A2411", @"hk": @"A2412", @"sg": @"A2411", @"uk": @"A2411", @"de": @"A2411"}}, @{@"types": @[@"iPhone12,8"], @"numbers": @{@"us": @"A2275", @"jp": @"A2296", @"tw": @"A2296", @"hk": @"A2296", @"sg": @"A2296", @"uk": @"A2296", @"de": @"A2296"}}, @{@"types": @[@"iPhone14,4"], @"numbers": @{@"us": @"A2481", @"jp": @"A2626", @"tw": @"A2628", @"hk": @"A2629", @"sg": @"A2628", @"uk": @"A2628", @"de": @"A2628"}}, @{@"types": @[@"iPhone14,5"], @"numbers": @{@"us": @"A2482", @"jp": @"A2631", @"tw": @"A2633", @"hk": @"A2634", @"sg": @"A2633", @"uk": @"A2633", @"de": @"A2633"}}, @{@"types": @[@"iPhone14,2"], @"numbers": @{@"us": @"A2483", @"jp": @"A2636", @"tw": @"A2638", @"hk": @"A2639", @"sg": @"A2638", @"uk": @"A2638", @"de": @"A2638"}}, @{@"types": @[@"iPhone14,3"], @"numbers": @{@"us": @"A2484", @"jp": @"A2641", @"tw": @"A2643", @"hk": @"A2644", @"sg": @"A2643", @"uk": @"A2643", @"de": @"A2643"}}, @{@"types": @[@"iPhone14,6"], @"numbers": @{@"us": @"A2595", @"jp": @"A2782", @"tw": @"A2783", @"hk": @"A2783", @"sg": @"A2783", @"uk": @"A2783", @"de": @"A2783"}}, @{@"types": @[@"iPhone14,7"], @"numbers": @{@"us": @"A2649", @"jp": @"A2881", @"tw": @"A2882", @"hk": @"A2884", @"sg": @"A2882", @"uk": @"A2882", @"de": @"A2882"}}, @{@"types": @[@"iPhone14,8"], @"numbers": @{@"us": @"A2632", @"jp": @"A2885", @"tw": @"A2886", @"hk": @"A2888", @"sg": @"A2886", @"uk": @"A2886", @"de": @"A2886"}}, @{@"types": @[@"iPhone15,2"], @"numbers": @{@"us": @"A2650", @"jp": @"A2889", @"tw": @"A2890", @"hk": @"A2892", @"sg": @"A2890", @"uk": @"A2890", @"de": @"A2890"}}, @{@"types": @[@"iPhone15,3"], @"numbers": @{@"us": @"A2651", @"jp": @"A2893", @"tw": @"A2894", @"hk": @"A2896", @"sg": @"A2894", @"uk": @"A2894", @"de": @"A2894"}}, @{@"types": @[@"iPhone15,4"], @"numbers": @{@"us": @"A2846", @"jp": @"A3089", @"tw": @"A3090", @"hk": @"A3092", @"sg": @"A3090", @"uk": @"A3090", @"de": @"A3090"}}, @{@"types": @[@"iPhone15,5"], @"numbers": @{@"us": @"A2847", @"jp": @"A3093", @"tw": @"A3094", @"hk": @"A3096", @"sg": @"A3094", @"uk": @"A3094", @"de": @"A3094"}}, @{@"types": @[@"iPhone16,1"], @"numbers": @{@"us": @"A2848", @"jp": @"A3101", @"tw": @"A3102", @"hk": @"A3104", @"sg": @"A3102", @"uk": @"A3102", @"de": @"A3102"}}, @{@"types": @[@"iPhone16,2"], @"numbers": @{@"us": @"A2849", @"jp": @"A3105", @"tw": @"A3106", @"hk": @"A3108", @"sg": @"A3106", @"uk": @"A3106", @"de": @"A3106"}}, @{@"types": @[@"iPhone17,3"], @"numbers": @{@"us": @"A3081", @"jp": @"A3286", @"tw": @"A3287", @"hk": @"A3288", @"sg": @"A3287", @"uk": @"A3287", @"de": @"A3287"}}, @{@"types": @[@"iPhone17,4"], @"numbers": @{@"us": @"A3082", @"jp": @"A3289", @"tw": @"A3290", @"hk": @"A3291", @"sg": @"A3290", @"uk": @"A3290", @"de": @"A3290"}}, @{@"types": @[@"iPhone17,1"], @"numbers": @{@"us": @"A3083", @"jp": @"A3292", @"tw": @"A3293", @"hk": @"A3294", @"sg": @"A3293", @"uk": @"A3293", @"de": @"A3293"}}, @{@"types": @[@"iPhone17,2"], @"numbers": @{@"us": @"A3084", @"jp": @"A3295", @"tw": @"A3296", @"hk": @"A3297", @"sg": @"A3296", @"uk": @"A3296", @"de": @"A3296"}}, @{@"types": @[@"iPhone17,5"], @"numbers": @{@"us": @"A3212", @"jp": @"A3409", @"tw": @"A3409", @"hk": @"A3409", @"sg": @"A3409", @"uk": @"A3409", @"de": @"A3409"}}, @{@"types": @[@"iPhone18,3"], @"numbers": @{@"us": @"A3258", @"jp": @"A3519", @"tw": @"A3520", @"hk": @"A3520", @"sg": @"A3520", @"uk": @"A3520", @"de": @"A3520"}}, @{@"types": @[@"iPhone18,1"], @"numbers": @{@"us": @"A3256", @"jp": @"A3522", @"tw": @"A3523", @"hk": @"A3523", @"sg": @"A3523", @"uk": @"A3523", @"de": @"A3523"}}, @{@"types": @[@"iPhone18,2"], @"numbers": @{@"us": @"A3257", @"jp": @"A3525", @"tw": @"A3526", @"hk": @"A3526", @"sg": @"A3526", @"uk": @"A3526", @"de": @"A3526"}}, @{@"types": @[@"iPhone18,4"], @"numbers": @{@"us": @"A3260", @"jp": @"A3516", @"tw": @"A3517", @"hk": @"A3517", @"sg": @"A3517", @"uk": @"A3517", @"de": @"A3517"}}, @{@"types": @[@"iPhone18,5"], @"numbers": @{@"us": @"A3575", @"jp": @"A3575", @"tw": @"A3634", @"hk": @"A3634", @"sg": @"A3634", @"uk": @"A3634", @"de": @"A3634"}}, @{@"types": @[@"iPhone19,2", @"iPhone19,6"], @"numbers": @{@"us": @"A3472", @"jp": @"A3713", @"tw": @"A3714", @"hk": @"A3714", @"sg": @"A3714", @"uk": @"A3714", @"de": @"A3714"}}, @{@"types": @[@"iPhone19,3", @"iPhone19,7"], @"numbers": @{@"us": @"A3473", @"jp": @"A3716", @"tw": @"A3717", @"hk": @"A3717", @"sg": @"A3717", @"uk": @"A3717", @"de": @"A3717"}}, @{@"types": @[@"iPhone19,4", @"iPhone19,8"], @"numbers": @{@"us": @"A3447", @"jp": @"A3719", @"tw": @"A3720", @"hk": @"A3720", @"sg": @"A3720", @"uk": @"A3720", @"de": @"A3720"}}, @{@"types": @[@"iPad13,4"], @"numbers": @{@"us": @"A2377", @"jp": @"A2377", @"tw": @"A2377", @"hk": @"A2377", @"sg": @"A2377", @"uk": @"A2377", @"de": @"A2377"}}, @{@"types": @[@"iPad13,5", @"iPad13,6", @"iPad13,7"], @"numbers": @{@"us": @"A2301", @"jp": @"A2459", @"tw": @"A2459", @"hk": @"A2459", @"sg": @"A2459", @"uk": @"A2459", @"de": @"A2459"}}, @{@"types": @[@"iPad13,8"], @"numbers": @{@"us": @"A2378", @"jp": @"A2378", @"tw": @"A2378", @"hk": @"A2378", @"sg": @"A2378", @"uk": @"A2378", @"de": @"A2378"}}, @{@"types": @[@"iPad13,9", @"iPad13,10", @"iPad13,11"], @"numbers": @{@"us": @"A2379", @"jp": @"A2461", @"tw": @"A2461", @"hk": @"A2461", @"sg": @"A2461", @"uk": @"A2461", @"de": @"A2461"}}, @{@"types": @[@"iPad13,16"], @"numbers": @{@"us": @"A2588", @"jp": @"A2588", @"tw": @"A2588", @"hk": @"A2588", @"sg": @"A2588", @"uk": @"A2588", @"de": @"A2588"}}, @{@"types": @[@"iPad13,17"], @"numbers": @{@"us": @"A2589", @"jp": @"A2589", @"tw": @"A2589", @"hk": @"A2589", @"sg": @"A2589", @"uk": @"A2589", @"de": @"A2589"}}, @{@"types": @[@"iPad14,3"], @"numbers": @{@"us": @"A2759", @"jp": @"A2759", @"tw": @"A2759", @"hk": @"A2759", @"sg": @"A2759", @"uk": @"A2759", @"de": @"A2759"}}, @{@"types": @[@"iPad14,4"], @"numbers": @{@"us": @"A2435", @"jp": @"A2761", @"tw": @"A2761", @"hk": @"A2761", @"sg": @"A2761", @"uk": @"A2761", @"de": @"A2761"}}, @{@"types": @[@"iPad14,5"], @"numbers": @{@"us": @"A2436", @"jp": @"A2436", @"tw": @"A2436", @"hk": @"A2436", @"sg": @"A2436", @"uk": @"A2436", @"de": @"A2436"}}, @{@"types": @[@"iPad14,6"], @"numbers": @{@"us": @"A2764", @"jp": @"A2437", @"tw": @"A2437", @"hk": @"A2437", @"sg": @"A2437", @"uk": @"A2437", @"de": @"A2437"}}, @{@"types": @[@"iPad14,8"], @"numbers": @{@"us": @"A2902", @"jp": @"A2902", @"tw": @"A2902", @"hk": @"A2902", @"sg": @"A2902", @"uk": @"A2902", @"de": @"A2902"}}, @{@"types": @[@"iPad14,9"], @"numbers": @{@"us": @"A2903", @"jp": @"A2903", @"tw": @"A2903", @"hk": @"A2903", @"sg": @"A2903", @"uk": @"A2903", @"de": @"A2903"}}, @{@"types": @[@"iPad14,10"], @"numbers": @{@"us": @"A2898", @"jp": @"A2898", @"tw": @"A2898", @"hk": @"A2898", @"sg": @"A2898", @"uk": @"A2898", @"de": @"A2898"}}, @{@"types": @[@"iPad14,11"], @"numbers": @{@"us": @"A2899", @"jp": @"A2899", @"tw": @"A2899", @"hk": @"A2899", @"sg": @"A2899", @"uk": @"A2899", @"de": @"A2899"}}, @{@"types": @[@"iPad15,3"], @"numbers": @{@"us": @"A3266", @"jp": @"A3266", @"tw": @"A3266", @"hk": @"A3266", @"sg": @"A3266", @"uk": @"A3266", @"de": @"A3266"}}, @{@"types": @[@"iPad15,4"], @"numbers": @{@"us": @"A3267", @"jp": @"A3267", @"tw": @"A3267", @"hk": @"A3267", @"sg": @"A3267", @"uk": @"A3267", @"de": @"A3267"}}, @{@"types": @[@"iPad15,5"], @"numbers": @{@"us": @"A3268", @"jp": @"A3268", @"tw": @"A3268", @"hk": @"A3268", @"sg": @"A3268", @"uk": @"A3268", @"de": @"A3268"}}, @{@"types": @[@"iPad15,6"], @"numbers": @{@"us": @"A3269", @"jp": @"A3269", @"tw": @"A3269", @"hk": @"A3269", @"sg": @"A3269", @"uk": @"A3269", @"de": @"A3269"}}, @{@"types": @[@"iPad16,1"], @"numbers": @{@"us": @"A2993", @"jp": @"A2993", @"tw": @"A2993", @"hk": @"A2993", @"sg": @"A2993", @"uk": @"A2993", @"de": @"A2993"}}, @{@"types": @[@"iPad16,2"], @"numbers": @{@"us": @"A2995", @"jp": @"A2995", @"tw": @"A2995", @"hk": @"A2995", @"sg": @"A2995", @"uk": @"A2995", @"de": @"A2995"}}, @{@"types": @[@"iPad16,3"], @"numbers": @{@"us": @"A2836", @"jp": @"A2836", @"tw": @"A2836", @"hk": @"A2836", @"sg": @"A2836", @"uk": @"A2836", @"de": @"A2836"}}, @{@"types": @[@"iPad16,4"], @"numbers": @{@"us": @"A2837", @"jp": @"A2837", @"tw": @"A2837", @"hk": @"A2837", @"sg": @"A2837", @"uk": @"A2837", @"de": @"A2837"}}, @{@"types": @[@"iPad16,5"], @"numbers": @{@"us": @"A2925", @"jp": @"A2925", @"tw": @"A2925", @"hk": @"A2925", @"sg": @"A2925", @"uk": @"A2925", @"de": @"A2925"}}, @{@"types": @[@"iPad16,6"], @"numbers": @{@"us": @"A2926", @"jp": @"A2926", @"tw": @"A2926", @"hk": @"A2926", @"sg": @"A2926", @"uk": @"A2926", @"de": @"A2926"}}, @{@"types": @[@"iPad15,7"], @"numbers": @{@"us": @"A3354", @"jp": @"A3354", @"tw": @"A3354", @"hk": @"A3354", @"sg": @"A3354", @"uk": @"A3354", @"de": @"A3354"}}, @{@"types": @[@"iPad15,8"], @"numbers": @{@"us": @"A3355", @"jp": @"A3355", @"tw": @"A3355", @"hk": @"A3355", @"sg": @"A3355", @"uk": @"A3355", @"de": @"A3355"}}, @{@"types": @[@"iPad16,8"], @"numbers": @{@"us": @"A3459", @"jp": @"A3459", @"tw": @"A3459", @"hk": @"A3459", @"sg": @"A3459", @"uk": @"A3459", @"de": @"A3459"}}, @{@"types": @[@"iPad16,9"], @"numbers": @{@"us": @"A3460", @"jp": @"A3460", @"tw": @"A3460", @"hk": @"A3460", @"sg": @"A3460", @"uk": @"A3460", @"de": @"A3460"}}, @{@"types": @[@"iPad16,10"], @"numbers": @{@"us": @"A3461", @"jp": @"A3461", @"tw": @"A3461", @"hk": @"A3461", @"sg": @"A3461", @"uk": @"A3461", @"de": @"A3461"}}, @{@"types": @[@"iPad16,11"], @"numbers": @{@"us": @"A3462", @"jp": @"A3462", @"tw": @"A3462", @"hk": @"A3462", @"sg": @"A3462", @"uk": @"A3462", @"de": @"A3462"}}, @{@"types": @[@"iPad17,1"], @"numbers": @{@"us": @"A3357", @"jp": @"A3357", @"tw": @"A3357", @"hk": @"A3357", @"sg": @"A3357", @"uk": @"A3357", @"de": @"A3357"}}, @{@"types": @[@"iPad17,2"], @"numbers": @{@"us": @"A3358", @"jp": @"A3358", @"tw": @"A3358", @"hk": @"A3358", @"sg": @"A3358", @"uk": @"A3358", @"de": @"A3358"}}, @{@"types": @[@"iPad17,3"], @"numbers": @{@"us": @"A3360", @"jp": @"A3360", @"tw": @"A3360", @"hk": @"A3360", @"sg": @"A3360", @"uk": @"A3360", @"de": @"A3360"}}, @{@"types": @[@"iPad17,4"], @"numbers": @{@"us": @"A3361", @"jp": @"A3361", @"tw": @"A3361", @"hk": @"A3361", @"sg": @"A3361", @"uk": @"A3361", @"de": @"A3361"}}, @{@"types": @[@"iPad19,1"], @"numbers": @{@"us": @"A3595", @"jp": @"A3595", @"tw": @"A3595", @"hk": @"A3595", @"sg": @"A3595", @"uk": @"A3595", @"de": @"A3595"}}, @{@"types": @[@"iPad19,2"], @"numbers": @{@"us": @"A3596", @"jp": @"A3596", @"tw": @"A3596", @"hk": @"A3596", @"sg": @"A3596", @"uk": @"A3596", @"de": @"A3596"}}]; });
    return groups;
}

#pragma mark - CacheData 槽位解析（照 MGCacheLayout，只保留 green-tea/not-green-tea/wapi）

@interface WQMGestaltLayout : NSObject
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic) NSInteger slotCount;
@property (nonatomic) NSInteger greenTeaIndex;
@property (nonatomic) NSInteger notGreenTeaIndex;
@property (nonatomic) NSInteger wapiIndex; // -1 无
- (NSInteger)byteCount;
- (NSInteger)greenTeaOffset;
- (NSInteger)notGreenTeaOffset;
- (NSInteger)wapiOffset; // -1 无
- (BOOL)validateSingleSlot:(NSInteger)slot inData:(NSData *)data;
- (NSData *)validatePlist:(NSDictionary *)dict checkWapi:(BOOL)checkWapi error:(NSString **)errorText;
@end

@implementation WQMGestaltLayout
- (NSInteger)byteCount { return self.slotCount * 9; }
- (NSInteger)greenTeaOffset { return self.greenTeaIndex * 8; }
- (NSInteger)notGreenTeaOffset { return self.notGreenTeaIndex * 8; }
- (NSInteger)wapiOffset { return self.wapiIndex >= 0 ? self.wapiIndex * 8 : -1; }
- (BOOL)validateSingleSlot:(NSInteger)slot inData:(NSData *)data
{
    if ((NSInteger)data.length != [self byteCount]) return NO;
    if (slot < 0 || slot >= self.slotCount) return NO;
    NSInteger valOff = slot * 8;
    NSInteger validOff = self.slotCount * 8 + slot;
    if (validOff >= (NSInteger)data.length || valOff + 8 > (NSInteger)data.length) return NO;
    const uint8_t *bytes = data.bytes;
    if (bytes[validOff] != 1 || bytes[valOff] > 1) return NO;
    for (NSInteger i = valOff + 1; i < valOff + 8; i++) {
        if (bytes[i] != 0) return NO;
    }
    return YES;
}
- (NSData *)validatePlist:(NSDictionary *)dict checkWapi:(BOOL)checkWapi error:(NSString **)errorText
{
    if (self.slotCount < 1 || self.slotCount > 16384 ||
        self.greenTeaIndex < 0 || self.greenTeaIndex >= self.slotCount ||
        self.notGreenTeaIndex < 0 || self.notGreenTeaIndex >= self.slotCount ||
        self.greenTeaIndex == self.notGreenTeaIndex) {
        if (errorText) *errorText = @"缓存槽位索引超出合法范围。";
        return nil;
    }
    NSString *plistUUID = dict[@"CacheUUID"];
    if (![plistUUID isKindOfClass:NSString.class] || plistUUID.length == 0) {
        if (errorText) *errorText = @"MobileGestalt 文件缺少 CacheUUID 字段，拒绝修改。";
        return nil;
    }
    if ([plistUUID caseInsensitiveCompare:self.uuid] != NSOrderedSame) {
        if (errorText) *errorText = [NSString stringWithFormat:@"缓存文件 CacheUUID (%@) 与本机系统库 (%@) 不一致，拒绝修改！", plistUUID, self.uuid];
        return nil;
    }
    NSData *cacheData = dict[@"CacheData"];
    if (![cacheData isKindOfClass:NSData.class]) {
        if (errorText) *errorText = @"MobileGestalt 文件缺少二进制 CacheData 字段，拒绝修改。";
        return nil;
    }
    if ((NSInteger)cacheData.length != [self byteCount]) {
        if (errorText) *errorText = [NSString stringWithFormat:@"CacheData 长度 (%lu 字节) 与系统库计算的精确长度 (%ld 字节，%ld 槽位) 不一致，拒绝修改！",
                                     (unsigned long)cacheData.length, (long)[self byteCount], (long)self.slotCount];
        return nil;
    }
    NSMutableArray<NSNumber *> *slots = [@[@(self.greenTeaIndex), @(self.notGreenTeaIndex)] mutableCopy];
    if (self.wapiIndex >= 0) {
        if (checkWapi || [self validateSingleSlot:self.wapiIndex inData:cacheData]) {
            [slots addObject:@(self.wapiIndex)];
        }
    } else if (checkWapi) {
        if (errorText) *errorText = @"当前系统库未解析出有效的 wapi 槽位，拒绝修改该项。";
        return nil;
    }
    const uint8_t *bytes = cacheData.bytes;
    for (NSNumber *slotNum in slots) {
        NSInteger slot = slotNum.integerValue;
        NSInteger valOff = slot * 8;
        NSInteger validOff = self.slotCount * 8 + slot;
        if (validOff >= (NSInteger)cacheData.length || valOff + 8 > (NSInteger)cacheData.length) {
            if (errorText) *errorText = [NSString stringWithFormat:@"槽位 %ld 偏移越界，拒绝修改。", (long)slot];
            return nil;
        }
        if (bytes[validOff] != 1) {
            if (errorText) *errorText = [NSString stringWithFormat:@"槽位 %ld（有效位偏移 0x%lX）未被系统标记为有效 (validity != 1)，拒绝修改！", (long)slot, (long)validOff];
            return nil;
        }
        if (bytes[valOff] > 1) {
            if (errorText) *errorText = [NSString stringWithFormat:@"槽位 %ld（偏移 0x%lX）当前字节值 (%d) 不是合法布尔值 (0/1)，拒绝修改！", (long)slot, (long)valOff, bytes[valOff]];
            return nil;
        }
        for (NSInteger pad = valOff + 1; pad < valOff + 8; pad++) {
            if (bytes[pad] != 0) {
                if (errorText) *errorText = [NSString stringWithFormat:@"槽位 %ld 填充字节非零（偏移 0x%lX = %d），拒绝修改！", (long)slot, (long)pad, bytes[pad]];
                return nil;
            }
        }
    }
    NSDictionary *extra = dict[@"CacheExtra"];
    if ([extra isKindOfClass:NSDictionary.class]) {
        NSMutableArray *forbidden = [@[kKeyGreenTea, kKeyNotGreenTea, @"green-tea", @"not-green-tea"] mutableCopy];
        if (checkWapi) [forbidden addObjectsFromArray:@[kKeyWapi, @"wapi"]];
        for (NSString *key in forbidden) {
            if (extra[key]) {
                if (errorText) *errorText = [NSString stringWithFormat:@"检测到 CacheExtra 中已存在覆盖键 %@，为确保安全已拒绝修改 CacheData。", key];
                return nil;
            }
        }
    }
    return cacheData;
}
@end

static WQMGestaltLayout *WQMGestaltScanLayout(NSString **errorText)
{
    static WQMGestaltLayout *cached;
    static dispatch_once_t once;
    static NSString *cachedError;
    dispatch_once(&once, ^{
        NSDictionary *image = MGCopyLoadedMobileGestaltImage();
        if (!image) {
            cachedError = @"无法从内存只读加载 /usr/lib/libMobileGestalt.dylib 段数据。";
            return;
        }
        NSData *strings = image[@"strings"];
        NSNumber *addressNum = image[@"stringAddress"];
        NSArray<NSData *> *constants = image[@"constants"];
        NSArray<NSString *> *extraUUIDs = image[@"cfUUIDs"] ?: @[];
        if (![strings isKindOfClass:NSData.class] || !addressNum ||
            ![constants isKindOfClass:NSArray.class]) {
            cachedError = @"系统库镜像缺少必要的 __cstring 或 __const 段数据。";
            return;
        }
        if (strings.length == 0 || strings.length > 32 * 1024 * 1024 ||
            addressNum.unsignedLongLongValue == 0 || constants.count == 0 || constants.count > 8) {
            cachedError = @"系统库段大小或地址范围异常，已拒绝解析。";
            return;
        }
        for (NSData *sec in constants) {
            if (sec.length > 32 * 1024 * 1024) {
                cachedError = @"系统库段大小或地址范围异常，已拒绝解析。";
                return;
            }
        }
        NSMutableDictionary<NSNumber *, NSString *> *hashByAddress = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *uuids = [NSMutableSet set];
        for (NSString *u in extraUUIDs) {
            if (u.length == 36 && [NSUUID.alloc initWithUUIDString:u]) {
                [uuids addObject:u.uppercaseString];
            }
        }
        const uint8_t *base = strings.bytes;
        NSUInteger count = strings.length;
        NSUInteger tokenStart = 0;
        for (NSUInteger idx = 0; idx < count; idx++) {
            if (base[idx] != 0) continue;
            NSUInteger len = idx - tokenStart;
            if (len == 22) {
                BOOL valid = YES;
                for (NSUInteger k = tokenStart; k < idx; k++) {
                    uint8_t b = base[k];
                    if (!((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
                          (b >= '0' && b <= '9') || b == '+' || b == '/')) { valid = NO; break; }
                }
                if (valid) {
                    NSString *key = [[NSString alloc] initWithBytes:base + tokenStart length:22 encoding:NSUTF8StringEncoding];
                    hashByAddress[@(addressNum.unsignedLongLongValue + tokenStart)] = key;
                }
            } else if (len == 36) {
                NSString *text = [[NSString alloc] initWithBytes:base + tokenStart length:36 encoding:NSUTF8StringEncoding];
                if (text && [NSUUID.alloc initWithUUIDString:text]) {
                    [uuids addObject:text.uppercaseString];
                }
            }
            tokenStart = idx + 1;
        }
        if (uuids.count == 0) {
            cachedError = @"未能在系统库中找到唯一的 CacheUUID 标识，已拒绝修改。";
            return;
        }
        if (uuids.count != 1) {
            cachedError = [NSString stringWithFormat:@"系统库中发现多个 UUID 候选（%lu 个），拒绝猜测偏移！", (unsigned long)uuids.count];
            return;
        }
        NSSet *required = [NSSet setWithObjects:kKeyGreenTea, kKeyNotGreenTea, kKeyWapi, nil];
        NSMutableSet<NSNumber *> *positive = [NSMutableSet set];
        NSMutableDictionary<NSString *, NSMutableSet<NSNumber *> *> *targetIndices = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *targetAlign = [NSMutableDictionary dictionary];
        for (NSUInteger secID = 0; secID < constants.count; secID++) {
            NSData *sec = constants[secID];
            if (sec.length < 64) continue;
            const uint8_t *raw = sec.bytes;
            for (NSUInteger off = 0; off + 64 <= sec.length; off += 8) {
                uint64_t rawPtr;
                memcpy(&rawPtr, raw + off, 8);
                uint64_t canonical = rawPtr & 0x00007FFFFFFFFFFFULL;
                NSString *key = hashByAddress[@(canonical)];
                if (!key) continue;
                int16_t slotIdx;
                uint32_t queryType;
                memcpy(&slotIdx, raw + off + 0x3A, 2);
                memcpy(&queryType, raw + off + 0x3C, 4);
                if (slotIdx < -1 || slotIdx >= 16384 || queryType < 1 || queryType > 11) continue;
                if (slotIdx >= 0) [positive addObject:@(slotIdx)];
                if ([required containsObject:key]) {
                    if (queryType != 11 || slotIdx < 0) {
                        cachedError = [NSString stringWithFormat:@"目标键 %@ 的描述符类型 (%u) 或槽位 (%d) 非有效布尔缓存项。", key, queryType, slotIdx];
                        return;
                    }
                    if (!targetIndices[key]) targetIndices[key] = [NSMutableSet set];
                    if (!targetAlign[key]) targetAlign[key] = [NSMutableSet set];
                    [targetIndices[key] addObject:@(slotIdx)];
                    [targetAlign[key] addObject:[NSString stringWithFormat:@"%lu:%lu", (unsigned long)secID, (unsigned long)(off % 64)]];
                }
            }
        }
        NSInteger maxSlot = -1;
        for (NSNumber *n in positive) maxSlot = MAX(maxSlot, n.integerValue);
        if (maxSlot < 1) {
            cachedError = @"未能在系统库中定位有效的 MobileGestalt 查询描述符表。";
            return;
        }
        NSInteger slotCount = maxSlot + 1;
        if ((NSInteger)positive.count <= slotCount / 2) {
            cachedError = [NSString stringWithFormat:@"描述符表槽位覆盖率异常（%lu/%ld），已拒绝解析。", (unsigned long)positive.count, (long)slotCount];
            return;
        }
        NSSet *gtSet = targetIndices[kKeyGreenTea];
        NSSet *ngtSet = targetIndices[kKeyNotGreenTea];
        if (gtSet.count != 1 || ngtSet.count != 1) {
            cachedError = @"无法唯一确定 green-tea / not-green-tea 的缓存槽位或表对齐不一致，已拒绝修改。";
            return;
        }
        NSInteger gt = [(NSNumber *)gtSet.anyObject integerValue];
        NSInteger ngt = [(NSNumber *)ngtSet.anyObject integerValue];
        NSSet *gtAlign = targetAlign[kKeyGreenTea];
        if (gt == ngt || gt < 0 || gt >= slotCount || ngt < 0 || ngt >= slotCount ||
            gtAlign.count != 1 || ![gtAlign isEqualToSet:targetAlign[kKeyNotGreenTea]]) {
            cachedError = @"无法唯一确定 green-tea / not-green-tea 的缓存槽位或表对齐不一致，已拒绝修改。";
            return;
        }
        NSInteger wapi = -1;
        NSSet *wapiSet = targetIndices[kKeyWapi];
        if (wapiSet) {
            if (wapiSet.count != 1) {
                cachedError = @"wapi 描述符存在歧义或对齐不一致，已拒绝解析。";
                return;
            }
            wapi = [(NSNumber *)wapiSet.anyObject integerValue];
            if (wapi < 0 || wapi >= slotCount || wapi == gt || wapi == ngt ||
                ![targetAlign[kKeyWapi] isEqualToSet:gtAlign]) {
                cachedError = @"wapi 描述符存在歧义或对齐不一致，已拒绝解析。";
                return;
            }
        }
        WQMGestaltLayout *layout = [WQMGestaltLayout new];
        layout.uuid = uuids.anyObject;
        layout.slotCount = slotCount;
        layout.greenTeaIndex = gt;
        layout.notGreenTeaIndex = ngt;
        layout.wapiIndex = wapi;
        cached = layout;
    });
    if (!cached && errorText) *errorText = cachedError ?: @"动态解析失败，已拒绝修改。";
    return cached;
}

static NSData *WQMGestaltResolveValidated(NSDictionary *dict, BOOL checkWapi,
                                          WQMGestaltLayout **layoutOut, NSString **errorText)
{
    WQMGestaltLayout *layout = WQMGestaltScanLayout(errorText);
    if (!layout) return nil;
    NSData *data = [layout validatePlist:dict checkWapi:checkWapi error:errorText];
    if (data && layoutOut) *layoutOut = layout;
    return data;
}

static BOOL WQMGestaltValidateTransition(NSDictionary *before, NSDictionary *after, NSString **errorText)
{
    NSData *beforeData = before[@"CacheData"];
    NSData *afterData = after[@"CacheData"];
    if ([beforeData isEqual:afterData]) return YES;
    WQMGestaltLayout *layout = WQMGestaltScanLayout(errorText);
    if (!layout) return NO;
    NSData *validBefore = [layout validatePlist:before checkWapi:NO error:errorText];
    NSData *validAfter = [layout validatePlist:after checkWapi:NO error:errorText];
    if (!validBefore || !validAfter || validBefore.length != validAfter.length) {
        if (!*errorText) *errorText = @"修改前后 CacheData 校验未通过，已拒绝写入。";
        return NO;
    }
    NSInteger wOff = [layout wapiOffset];
    const uint8_t *b = validBefore.bytes;
    const uint8_t *a = validAfter.bytes;
    if (wOff >= 0 && b[wOff] != a[wOff]) {
        if (![layout validatePlist:after checkWapi:YES error:errorText]) return NO;
    }
    NSSet<NSNumber *> *allowed = [NSSet setWithObjects:@([layout greenTeaOffset]),
                                  @([layout notGreenTeaOffset]),
                                  wOff >= 0 ? @(wOff) : @(-1), nil];
    for (NSUInteger i = 0; i < validBefore.length; i++) {
        if (b[i] != a[i] && ![allowed containsObject:@(i)]) {
            if (errorText) *errorText = [NSString stringWithFormat:@"检测到未授权的无关缓存字节变动（偏移 0x%lX：0x%02X -> 0x%02X），已强制中止写入！",
                                         (unsigned long)i, b[i], a[i]];
            return NO;
        }
    }
    return YES;
}

#pragma mark - 备份双份与原位写入

static BOOL WQMGestaltGrantDir(NSString *path)
{
    NSString *dir = [path stringByDeletingLastPathComponent];
    if ([NSFileManager.defaultManager isWritableFileAtPath:dir]) return YES;
    NSInteger code = 0;
    BOOL ok = wq_grant_with_diagnostics(dir, &code, NULL);
    return ok || [NSFileManager.defaultManager isWritableFileAtPath:dir];
}
static void WQMGestaltSyncVault(NSData *data, NSString *hex)
{
    if (!WQMGestaltGrantDir(kMGVaultPath)) return;
    if ([data writeToFile:kMGVaultPath atomically:YES]) {
        WQMGestaltExcludeBackup(kMGVaultPath);
        [[hex dataUsingEncoding:NSUTF8StringEncoding] writeToFile:kMGVaultSHAPath atomically:YES];
        WQMGestaltExcludeBackup(kMGVaultSHAPath);
    }
}
static BOOL WQMGestaltSaveBackup(NSData *data)
{
    NSString *hex = WQMGestaltSHA256(data);
    if (![data writeToFile:WQMGestaltSavedPath() atomically:YES]) return NO;
    WQMGestaltExcludeBackup(WQMGestaltSavedPath());
    [[hex dataUsingEncoding:NSUTF8StringEncoding] writeToFile:WQMGestaltSavedSHAPath() atomically:YES];
    WQMGestaltExcludeBackup(WQMGestaltSavedSHAPath());
    WQMGestaltSyncVault(data, hex);
    return YES;
}
static BOOL WQMGestaltVerifyBackup(NSString *plistPath, NSString *shaPath, BOOL requireDigest, NSString **errorText)
{
    NSData *data = [NSData dataWithContentsOfFile:plistPath];
    if (!data.length) {
        if (errorText) *errorText = [NSString stringWithFormat:@"找不到或无法读取备份文件 %@！", plistPath.lastPathComponent];
        return NO;
    }
    NSString *err = nil;
    if (!WQMGestaltValidatePlistData(data, &err)) {
        if (errorText) *errorText = [NSString stringWithFormat:@"备份文件结构已损坏：%@", err];
        return NO;
    }
    NSString *savedHex = [NSString stringWithContentsOfFile:shaPath encoding:NSUTF8StringEncoding error:nil];
    savedHex = [savedHex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (savedHex.length == 64) {
        NSString *actual = WQMGestaltSHA256(data);
        if ([actual caseInsensitiveCompare:savedHex] != NSOrderedSame) {
            if (errorText) *errorText = [NSString stringWithFormat:@"备份文件 SHA-256 完整性摘要校验未通过（预期 %@...，实际 %@...），可能已被篡改或损坏！",
                                         [savedHex substringToIndex:12], [actual substringToIndex:12]];
            return NO;
        }
    } else if (requireDigest) {
        if (errorText) *errorText = @"缺少对应的 SHA-256 完整性校验文件！";
        return NO;
    }
    return YES;
}
static BOOL WQMGestaltHasVault(void)
{
    return WQMGestaltVerifyBackup(kMGVaultPath, kMGVaultSHAPath, YES, nil);
}
static NSDictionary *WQMGestaltSavedDict(void)
{
    return [NSDictionary dictionaryWithContentsOfFile:WQMGestaltSavedPath()];
}
static id WQMGestaltOriginalValue(NSString *key)
{
    NSDictionary *extra = WQMGestaltSavedDict()[@"CacheExtra"];
    return [extra isKindOfClass:NSDictionary.class] ? extra[key] : nil;
}
static NSString *WQMGestaltOriginalProductType(void)
{
    NSString *prod = WQMGestaltOriginalValue(kKeyProdType);
    if ([prod isKindOfClass:NSString.class] && prod.length) return prod;
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"ogMachineName"];
    return saved.length ? saved : WQMGestaltMachineName();
}

// 记录原始 green-tea/not-green-tea/wapi（照 recordBaselineIfNeeded）
static void WQMGestaltRecordBaseline(NSDictionary *live, NSDictionary *saved)
{
    NSString *key = @"mgRecordedOriginalCacheFlagsByUUID_v1";
    NSDictionary *map = [NSUserDefaults.standardUserDefaults dictionaryForKey:key] ?: @{};
    WQMGestaltLayout *layout = nil;
    NSData *data = nil;
    NSDictionary *source = nil;
    if (saved) {
        data = WQMGestaltResolveValidated(saved, NO, &layout, nil);
        source = saved;
    }
    if (!data) {
        data = WQMGestaltResolveValidated(live, NO, &layout, nil);
        source = live;
    }
    if (!data || !layout) return;
    NSString *uuidKey = layout.uuid.uppercaseString;
    if (map[uuidKey]) return;
    const uint8_t *bytes = data.bytes;
    NSMutableDictionary *flags = [@{
        @"layoutUUID": uuidKey,
        @"cacheVersion": source[@"CacheVersion"] ?: @"",
        @"greenTea": @(bytes[[layout greenTeaOffset]] == 1),
        @"notGreenTea": @(bytes[[layout notGreenTeaOffset]] == 1),
    } mutableCopy];
    if (layout.wapiIndex >= 0 && [layout validateSingleSlot:layout.wapiIndex inData:data]) {
        flags[@"wapi"] = @(bytes[[layout wapiOffset]] == 1);
    }
    NSMutableDictionary *newMap = [map mutableCopy];
    newMap[uuidKey] = flags;
    [NSUserDefaults.standardUserDefaults setObject:newMap forKey:key];
}
static NSDictionary *WQMGestaltOriginalFlags(WQMGestaltLayout *layout)
{
    NSDictionary *saved = WQMGestaltSavedDict();
    if (saved) {
        NSData *data = [layout validatePlist:saved checkWapi:NO error:nil];
        if (data) {
            const uint8_t *bytes = data.bytes;
            NSMutableDictionary *flags = [@{
                @"greenTea": @(bytes[[layout greenTeaOffset]] == 1),
                @"notGreenTea": @(bytes[[layout notGreenTeaOffset]] == 1),
            } mutableCopy];
            if (layout.wapiIndex >= 0 && [layout validateSingleSlot:layout.wapiIndex inData:data]) {
                flags[@"wapi"] = @(bytes[[layout wapiOffset]] == 1);
            }
            return flags;
        }
    }
    NSDictionary *map = [NSUserDefaults.standardUserDefaults
                         dictionaryForKey:@"mgRecordedOriginalCacheFlagsByUUID_v1"];
    return map[layout.uuid.uppercaseString];
}

static NSString *WQMGestaltDetectDirty(NSDictionary *dict)
{
    NSDictionary *extra = dict[@"CacheExtra"] ?: @{};
    NSString *kernel = WQMGestaltMachineName();
    NSString *prod = extra[kKeyProdType];
    if ([prod isKindOfClass:NSString.class] && prod.length && kernel.length &&
        ![prod isEqualToString:kernel]) {
        return [NSString stringWithFormat:@"检测到机型标识符 (%@) 与内核真实硬件型号 (%@) 不符（可能曾开启机型伪装）", prod, kernel];
    }
    if ([extra[@"EqrsVvjcYDdxHBiQmGhAWw"] intValue] == 1 ||
        [extra[@"LBJfwOEzExRxzlAnSuI7eg"] intValue] == 1) {
        return @"检测到内部安装模式 (InternalInstall / InternalBuild) 处于开启状态（说明安装本应用前设备曾被其他工具修改，与 Apple 智能互斥；现在你可直接关闭对应开关清除该残留）";
    }
    if ([extra[kKeyRegionCode] isEqualToString:@"LL"]) {
        WQMGestaltLayout *layout = nil;
        NSData *data = WQMGestaltResolveValidated(dict, YES, &layout, nil);
        if (data && layout.wapiIndex >= 0 && ((const uint8_t *)data.bytes)[[layout wapiOffset]] == 1) {
            return @"检测到销售地区已处于美版 (LL)，但底层仍带有国行硬件独有的 WAPI 标记（说明安装本应用前设备已改过地区）";
        }
    }
    return nil;
}

// 返回 0 正常，1 从金库找回，2 首次备份疑似已修改（warning 带回）
static NSInteger WQMGestaltEnsureBackup(NSData *liveData, NSString **warning)
{
    NSDictionary *liveDict = [NSPropertyListSerialization propertyListWithData:liveData options:0 format:nil error:nil] ?: @{};
    NSString *liveBuild = liveDict[@"CacheVersion"] ?: @"";
    NSString *liveUUID = liveDict[@"CacheUUID"] ?: @"";
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:WQMGestaltSavedPath()]) {
        if (![fm fileExistsAtPath:WQMGestaltSavedSHAPath()]) {
            NSData *existing = [NSData dataWithContentsOfFile:WQMGestaltSavedPath()];
            if (existing && WQMGestaltValidatePlistData(existing, nil)) {
                [[WQMGestaltSHA256(existing) dataUsingEncoding:NSUTF8StringEncoding]
                 writeToFile:WQMGestaltSavedSHAPath() atomically:YES];
                WQMGestaltExcludeBackup(WQMGestaltSavedSHAPath());
            }
        }
        WQMGestaltExcludeBackup(WQMGestaltSavedPath());
        if (WQMGestaltVerifyBackup(WQMGestaltSavedPath(), WQMGestaltSavedSHAPath(), NO, nil)) {
            NSData *localData = [NSData dataWithContentsOfFile:WQMGestaltSavedPath()];
            NSDictionary *localDict = WQMGestaltSavedDict();
            NSString *localBuild = localDict[@"CacheVersion"] ?: @"";
            NSDictionary *vaultDict = [NSDictionary dictionaryWithContentsOfFile:kMGVaultPath];
            NSString *vaultBuild = vaultDict[@"CacheVersion"] ?: @"";
            if (!WQMGestaltHasVault() ||
                (localBuild.length && [localBuild isEqualToString:liveBuild] &&
                 ![vaultBuild isEqualToString:liveBuild])) {
                WQMGestaltSyncVault(localData, WQMGestaltSHA256(localData));
            }
        }
        return 0;
    }
    WQMGestaltGrantDir(kMGVaultPath);
    if (WQMGestaltHasVault()) {
        NSData *vaultData = [NSData dataWithContentsOfFile:kMGVaultPath];
        NSDictionary *vaultDict = [NSPropertyListSerialization propertyListWithData:vaultData options:0 format:nil error:nil];
        NSString *vaultBuild = vaultDict[@"CacheVersion"] ?: @"";
        NSString *vaultUUID = vaultDict[@"CacheUUID"] ?: @"";
        NSString *vaultProd = vaultDict[@"CacheExtra"][kKeyProdType] ?: @"";
        NSUInteger vaultLen = [vaultDict[@"CacheData"] length];
        NSUInteger liveLen = [liveDict[@"CacheData"] length];
        NSString *kernel = WQMGestaltMachineName();
        BOOL hw = vaultProd.length == 0 || kernel.length == 0 || [vaultProd isEqualToString:kernel];
        BOOL build = vaultBuild.length && [vaultBuild isEqualToString:liveBuild];
        BOOL uuid = vaultUUID.length && [vaultUUID caseInsensitiveCompare:liveUUID] == NSOrderedSame;
        BOOL len = vaultLen > 0 && vaultLen == liveLen;
        if (hw && build && uuid && len) {
            NSString *hex = WQMGestaltSHA256(vaultData);
            [vaultData writeToFile:WQMGestaltSavedPath() atomically:YES];
            WQMGestaltExcludeBackup(WQMGestaltSavedPath());
            [[hex dataUsingEncoding:NSUTF8StringEncoding] writeToFile:WQMGestaltSavedSHAPath() atomically:YES];
            WQMGestaltExcludeBackup(WQMGestaltSavedSHAPath());
            return 1;
        }
    }
    NSString *dirty = WQMGestaltDetectDirty(liveDict);
    WQMGestaltSaveBackup(liveData);
    if (dirty) {
        if (warning) *warning = dirty;
        return 2;
    }
    return 0;
}

static BOOL WQMGestaltPwriteAll(int fd, NSData *data)
{
    const uint8_t *bytes = data.bytes;
    NSUInteger written = 0;
    while (written < data.length) {
        ssize_t res = pwrite(fd, bytes + written, data.length - written, (off_t)written);
        if (res > 0) { written += (NSUInteger)res; continue; }
        if (res < 0 && errno == EINTR) continue;
        return NO;
    }
    return YES;
}
static BOOL WQMGestaltFullSync(int fd)
{
    if (fcntl(fd, F_FULLFSYNC) == 0) return YES;
    return fsync(fd) == 0;
}
// 原位写：pwrite 不预截断，写后截尾，F_FULLFSYNC，读回比对，失败回滚
static BOOL WQMGestaltWriteInPlace(NSData *data, NSString *path, NSString **errorText)
{
    if (!data.length) {
        if (errorText) *errorText = @"安全拦截：禁止向目标文件原位写入 0 字节空数据！";
        return NO;
    }
    NSData *og = [NSData dataWithContentsOfFile:path];
    if (!og) {
        if (errorText) *errorText = @"无法读取原文件备份数据，已中止原位写入！";
        return NO;
    }
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        if (errorText) *errorText = [NSString stringWithFormat:@"打开文件描述符失败 (errno=%d)", errno];
        return NO;
    }
    BOOL ok = WQMGestaltPwriteAll(fd, data);
    if (ok && data.length < og.length) ok = ftruncate(fd, (off_t)data.length) == 0;
    if (ok) ok = WQMGestaltFullSync(fd);
    if (ok) {
        NSMutableData *verify = [NSMutableData data];
        uint8_t buf[65536];
        lseek(fd, 0, SEEK_SET);
        ssize_t n;
        while ((n = read(fd, buf, sizeof(buf))) > 0) [verify appendBytes:buf length:(NSUInteger)n];
        ok = [verify isEqualToData:data];
    }
    if (!ok) {
        if (WQMGestaltPwriteAll(fd, og)) {
            ftruncate(fd, (off_t)og.length);
            WQMGestaltFullSync(fd);
        }
        close(fd);
        if (errorText) *errorText = @"原位写入或物理落盘校验失败，已执行原位回滚。";
        return NO;
    }
    close(fd);
    return YES;
}
static BOOL WQMGestaltWriteDetailed(NSData *data, BOOL factoryRestore, NSString **errorText)
{
    if (!WQMGestaltValidatePlistData(data, errorText)) return NO;
    NSData *original = [NSData dataWithContentsOfFile:kMGPath];
    if (!original.length) {
        if (errorText) *errorText = @"读取设备当前 MobileGestalt 原始文件失败（文件为空或无权限），已中止写入以保护系统！";
        return NO;
    }
    NSDictionary *liveDict = [NSPropertyListSerialization propertyListWithData:original options:0 format:nil error:nil];
    NSDictionary *targetDict = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if (liveDict && targetDict) {
        if (factoryRestore) {
            if (!WQMGestaltResolveValidated(targetDict, NO, nil, errorText)) return NO;
        } else {
            if (!WQMGestaltValidateTransition(liveDict, targetDict, errorText)) return NO;
        }
    }
    NSString *writeErr = nil;
    if (!WQMGestaltWriteInPlace(data, kMGPath, &writeErr)) {
        if (errorText) *errorText = [NSString stringWithFormat:@"写入系统文件失败：%@", writeErr];
        return NO;
    }
    NSData *readback = [NSData dataWithContentsOfFile:kMGPath];
    NSDictionary *expected = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    NSDictionary *actual = readback ? [NSPropertyListSerialization propertyListWithData:readback options:0 format:nil error:nil] : nil;
    if (![readback isEqualToData:data] || !WQMGestaltValidatePlistData(readback, nil) ||
        !WQMGestaltValuesEqual(expected, actual)) {
        BOOL rollback = WQMGestaltWriteInPlace(original, kMGPath, nil);
        BOOL verified = [[NSData dataWithContentsOfFile:kMGPath] isEqualToData:original];
        if (errorText) {
            *errorText = (rollback && verified)
                ? @"写后读回校验未通过，已自动原位安全回滚至修改前状态！"
                : @"写后读回校验失败且自动回滚异常，请勿重启并前往高级设置检查缓存！";
        }
        return NO;
    }
    return YES;
}
static void WQMGestaltResetPrefs(void)
{
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"mgRecordedOriginalCacheFlagsByUUID_v1"];
}
static BOOL WQMGestaltCleanRebuild(NSString **errorText)
{
    WQMGestaltGrantDir(kMGPath);
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:WQMGestaltSavedPath()]) {
        NSString *archive = WQMGestaltDocumentsPath(
            [NSString stringWithFormat:@"ArchivedOriginalGestalt_%lld.plist",
             (long long)NSDate.date.timeIntervalSince1970]);
        [fm copyItemAtPath:WQMGestaltSavedPath() toPath:archive error:nil];
        WQMGestaltExcludeBackup(archive);
        [fm removeItemAtPath:WQMGestaltSavedPath() error:nil];
    }
    [fm removeItemAtPath:WQMGestaltSavedSHAPath() error:nil];
    [fm removeItemAtPath:kMGVaultPath error:nil];
    [fm removeItemAtPath:kMGVaultSHAPath error:nil];
    WQMGestaltResetPrefs();
    NSError *err = nil;
    if ([fm fileExistsAtPath:kMGPath] && ![fm removeItemAtPath:kMGPath error:&err]) {
        if (errorText) *errorText = err.localizedDescription;
        return NO;
    }
    return YES;
}
// 0 成功(details) 1 拦截需重建(title/reason) 2 失败(reason)
static NSInteger WQMGestaltFactoryRestore(NSString **titleOut, NSString **reasonOut)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!WQMGestaltGrantDir(kMGPath)) {
        *reasonOut = @"获取 MobileGestalt 目录写入权限失败，请完全退出并重新打开本应用后再试。";
        return 2;
    }
    if (![fm fileExistsAtPath:WQMGestaltSavedPath()] && WQMGestaltHasVault()) {
        NSData *vaultData = [NSData dataWithContentsOfFile:kMGVaultPath];
        NSString *hex = WQMGestaltSHA256(vaultData);
        [vaultData writeToFile:WQMGestaltSavedPath() atomically:YES];
        WQMGestaltExcludeBackup(WQMGestaltSavedPath());
        [[hex dataUsingEncoding:NSUTF8StringEncoding] writeToFile:WQMGestaltSavedSHAPath() atomically:YES];
        WQMGestaltExcludeBackup(WQMGestaltSavedSHAPath());
    }
    NSString *err = nil;
    if (!WQMGestaltVerifyBackup(WQMGestaltSavedPath(), WQMGestaltSavedSHAPath(), NO, &err)) {
        *titleOut = @"原始备份缺失或校验未通过！";
        *reasonOut = [NSString stringWithFormat:@"%@\n\n你可以选择下方的「重建系统纯净缓存」，让 iOS 在重启时直接从主板硬件熔丝重新生成 100%% 参数。", err];
        return 1;
    }
    NSMutableDictionary *apply = [NSMutableDictionary dictionaryWithContentsOfFile:WQMGestaltSavedPath()];
    if (!apply) {
        *titleOut = @"无法读取原始备份！";
        *reasonOut = @"未找到有效的 OriginalGestalt.plist。可使用下方「重建系统纯净缓存」在重启时自动重建配置。";
        return 1;
    }
    NSDictionary *live = [NSDictionary dictionaryWithContentsOfFile:kMGPath];
    if (live) {
        NSString *ogBuild = apply[@"CacheVersion"] ?: @"";
        NSString *liveBuild = live[@"CacheVersion"] ?: @"";
        if (ogBuild.length && liveBuild.length && ![ogBuild isEqualToString:liveBuild]) {
            *titleOut = @"已安全拦截跨 iOS 版本备份覆盖";
            *reasonOut = [NSString stringWithFormat:@"检测到原始备份来自旧版系统 (%@)，而当前系统已升级至 %@，二进制槽位布局已变化，直接覆盖存在风险。\n\n点击下方「重建系统纯净缓存」即可安全删除旧缓存，并在重启后由 %@ 系统自动重算 100%% 参数！", ogBuild, liveBuild, liveBuild];
            return 1;
        }
        NSString *ogUUID = apply[@"CacheUUID"] ?: @"";
        NSString *liveUUID = live[@"CacheUUID"] ?: @"";
        if (ogUUID.length && liveUUID.length &&
            [ogUUID caseInsensitiveCompare:liveUUID] != NSOrderedSame) {
            *titleOut = @"已安全拦截不匹配的 CacheUUID 还原";
            *reasonOut = [NSString stringWithFormat:@"原始备份的 CacheUUID (%@) 与当前系统 (%@) 不一致，安全护栏已阻止直接覆盖。\n\n点击「重建系统纯净缓存」并重启即可安全恢复 100%% 状态。", ogUUID, liveUUID];
            return 1;
        }
        NSUInteger ogLen = [apply[@"CacheData"] length];
        NSUInteger liveLen = [live[@"CacheData"] length];
        if (ogLen && liveLen && ogLen != liveLen) {
            *titleOut = @"已安全拦截长度不一致的二进制缓存还原";
            *reasonOut = [NSString stringWithFormat:@"原始备份的 CacheData 长度 (%lu 字节) 与当前系统 (%lu 字节) 不一致，已阻止直接写入！\n\n点击「重建系统纯净缓存」并重启即可安全恢复 100%% 状态。", (unsigned long)ogLen, (unsigned long)liveLen];
            return 1;
        }
        NSString *ogProd = apply[@"CacheExtra"][kKeyProdType] ?: @"";
        NSString *hw = WQMGestaltMachineName();
        if (ogProd.length && hw.length && ![ogProd isEqualToString:hw]) {
            *titleOut = @"已拦截跨机型备份还原！";
            *reasonOut = [NSString stringWithFormat:@"该备份来自其他机型 (%@)，与本机真实硬件 (%@) 不符，直接写入会导致白苹果软砖！请点击「重建系统纯净缓存」恢复本机配置。", ogProd, hw];
            return 1;
        }
    }
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:apply
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0 error:nil];
    if (!data || !WQMGestaltWriteDetailed(data, YES, &err)) {
        *reasonOut = err ?: @"还原失败";
        return 2;
    }
    WQMGestaltResetPrefs();
    *reasonOut = @"已通过 SHA-256 与物理落盘校验恢复本机备份，并已同步清空本地自定义开关残留。建议【手动重启一次手机】以确保所有底层参数彻底复原。";
    return 0;
}

#pragma mark - 地区映射

static NSArray<NSString *> *WQMGestaltRegionIDs(void)
{
    return @[@"us", @"jp", @"tw", @"hk", @"sg", @"uk", @"de"];
}
static NSString *WQMGestaltRegionName(NSString *region)
{
    NSDictionary *names = @{@"us": @"美国", @"jp": @"日本", @"tw": @"台湾", @"hk": @"香港",
                            @"sg": @"新加坡", @"uk": @"英国", @"de": @"德国"};
    return names[region] ?: @"美国";
}
static NSString *WQMGestaltRegionCode(NSString *region, NSString *productType)
{
    BOOL is17Plus = [productType hasPrefix:@"iPhone18,"] || [productType hasPrefix:@"iPhone19,"];
    if ([region isEqualToString:@"jp"]) return @"J";
    if ([region isEqualToString:@"tw"]) return is17Plus ? @"ZP" : @"TA";
    if ([region isEqualToString:@"hk"]) return is17Plus ? @"ZA" : @"ZP";
    if ([region isEqualToString:@"sg"]) return is17Plus ? @"X" : @"ZA";
    if ([region isEqualToString:@"uk"]) return is17Plus ? @"QN" : @"B";
    if ([region isEqualToString:@"de"]) return @"ZD";
    return @"LL";
}
static NSString *WQMGestaltUSRegModel(NSString *productType, NSString *originalReg)
{
    NSString *mapped = WQMGestaltUSRegByModel()[originalReg ?: @""];
    if (mapped) return mapped;
    return WQMGestaltUSRegByProduct()[productType ?: @""];
}
static NSString *WQMGestaltRegionalRegModel(NSString *region, NSString *productType, NSString *originalReg)
{
    if ([region isEqualToString:@"us"]) return WQMGestaltUSRegModel(productType, originalReg);
    for (NSDictionary *group in WQMGestaltRegionGroups()) {
        NSArray *types = group[@"types"];
        NSDictionary *numbers = group[@"numbers"];
        if ([types containsObject:productType] ||
            (originalReg.length && [numbers.allValues containsObject:originalReg])) {
            return numbers[region];
        }
    }
    return nil;
}
static NSString *WQMGestaltKeyDisplayName(NSString *key)
{
    NSDictionary *names = @{
        kKeyRegionCode: @"地区代码 (RegionCode)",
        kKeyRegionInfo: @"销售地区 (RegionInfo)",
        kKeyRegionSysconfig: @"销售地区 (RegionInfo)",
        kKeyRegModel: @"监管型号 (RegulatoryModel)",
        kKeyGreenTea: @"国行设备标记 (green-tea)",
        kKeyNotGreenTea: @"非国行标记 (not-green-tea)",
        kKeyWapi: @"无线局域网显示标记 (wapi)",
        kKeyProdType: @"机型标识符 (ProductType)",
        @"ArtworkDeviceSubType": @"屏幕子类型 (Subtype)",
        @"ArtworkDeviceProductDescription": @"自定义机型名称",
    };
    return names[key] ?: key;
}
// diff 项：{id,label,keyPath,before,after,rank}
static NSArray<NSDictionary *> *WQMGestaltComputeDiff(NSDictionary *before, NSDictionary *after)
{
    NSMutableArray *items = [NSMutableArray array];
    NSData *beforeData = before[@"CacheData"];
    NSData *afterData = after[@"CacheData"];
    if (![beforeData isEqual:afterData]) {
        WQMGestaltLayout *layout = WQMGestaltScanLayout(nil);
        BOOL described = NO;
        if (layout && [layout validatePlist:before checkWapi:NO error:nil] &&
            [layout validatePlist:after checkWapi:NO error:nil] &&
            beforeData.length == afterData.length) {
            described = YES;
            const uint8_t *b = beforeData.bytes;
            const uint8_t *a = afterData.bytes;
            NSArray *slots = @[
                @[@"CacheData.green-tea", @"国行设备标记 (green-tea)", @(layout.greenTeaIndex),
                  @"true", @"false", @4],
                @[@"CacheData.not-green-tea", @"非国行标记 (not-green-tea)", @(layout.notGreenTeaIndex),
                  @"true", @"false", @5],
            ];
            NSMutableArray *all = [slots mutableCopy];
            if (layout.wapiIndex >= 0 &&
                [layout validateSingleSlot:layout.wapiIndex inData:beforeData] &&
                [layout validateSingleSlot:layout.wapiIndex inData:afterData]) {
                [all addObject:@[@"CacheData.wapi", @"无线局域网显示标记 (wapi)", @(layout.wapiIndex),
                                 @"true", @"false", @6]];
            }
            for (NSArray *slot in all) {
                NSInteger off = [slot[2] integerValue] * 8;
                if (b[off] != a[off]) {
                    [items addObject:@{@"id": slot[0], @"label": slot[1], @"keyPath": slot[0],
                                       @"before": b[off] ? slot[3] : slot[4],
                                       @"after": a[off] ? slot[3] : slot[4],
                                       @"rank": slot[5]}];
                }
            }
        }
        if (!described) {
            [items addObject:@{@"id": @"root.CacheData", @"label": @"底层二进制缓存 (CacheData)",
                               @"keyPath": @"CacheData",
                               @"before": WQMGestaltFormatValue(beforeData),
                               @"after": WQMGestaltFormatValue(afterData), @"rank": @7}];
        }
    }
    NSDictionary *beforeExtra = before[@"CacheExtra"] ?: @{};
    NSDictionary *afterExtra = after[@"CacheExtra"] ?: @{};
    NSMutableSet *keys = [NSMutableSet setWithArray:beforeExtra.allKeys];
    [keys addObjectsFromArray:afterExtra.allKeys];
    for (NSString *key in [keys.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        id oldVal = beforeExtra[key];
        id newVal = afterExtra[key];
        if (WQMGestaltValuesEqual(oldVal, newVal)) continue;
        if ([key isEqualToString:kKeyArtwork] &&
            [oldVal isKindOfClass:NSDictionary.class] &&
            [newVal isKindOfClass:NSDictionary.class]) {
            NSMutableSet *artKeys = [NSMutableSet setWithArray:[oldVal allKeys]];
            [artKeys addObjectsFromArray:[newVal allKeys]];
            for (NSString *aKey in [artKeys.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
                if (!WQMGestaltValuesEqual(oldVal[aKey], newVal[aKey])) {
                    [items addObject:@{@"id": [@"Artwork." stringByAppendingString:aKey],
                                       @"label": WQMGestaltKeyDisplayName(aKey),
                                       @"keyPath": aKey,
                                       @"before": WQMGestaltFormatValue(oldVal[aKey]),
                                       @"after": WQMGestaltFormatValue(newVal[aKey]),
                                       @"rank": @7}];
                }
            }
            continue;
        }
        NSInteger rank = 7;
        if ([key isEqualToString:kKeyRegionCode]) rank = 0;
        else if ([key isEqualToString:kKeyRegionSysconfig]) rank = 1;
        else if ([key isEqualToString:kKeyRegionInfo]) rank = 2;
        else if ([key isEqualToString:kKeyRegModel]) rank = 3;
        [items addObject:@{@"id": [@"CacheExtra." stringByAppendingString:key],
                           @"label": WQMGestaltKeyDisplayName(key), @"keyPath": key,
                           @"before": WQMGestaltFormatValue(oldVal),
                           @"after": WQMGestaltFormatValue(newVal), @"rank": @(rank)}];
    }
    return [items sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        return [x[@"rank"] compare:y[@"rank"]];
    }];
}

#pragma mark - Gestalt 页

@interface WQMGestaltViewController ()
@property (nonatomic, strong) NSMutableDictionary *staged;
@property (nonatomic, strong) NSDictionary *baseline;
@property (nonatomic) BOOL loaded;
@property (nonatomic) BOOL hasWriteAccess;
@property (nonatomic) BOOL promptedBuildMismatch;
@property (nonatomic, strong) WKWebView *respringWebView;
@property (nonatomic) BOOL transitionFinished;
@property (nonatomic) BOOL hasPendingFinishLoad;
@end

@implementation WQMGestaltViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"Gestalt";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    WQMSettingsApplyTransparentNavigationBarAppearance(self.navigationItem);
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.view.tintColor = WQMTheme.highlightColor;
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 16);
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
    if (![NSUserDefaults.standardUserDefaults stringForKey:@"ogMachineName"].length) {
        [NSUserDefaults.standardUserDefaults setObject:WQMGestaltMachineName() forKey:@"ogMachineName"];
    }
    // Like the Access page: enter first (large title shows immediately),
    // load in the background, then reload on the main queue.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self loadData];
    });
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.transitionFinished = !animated;
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    self.transitionFinished = YES;
    if (!self.hasPendingFinishLoad) return;
    self.hasPendingFinishLoad = NO;
    [self refreshApplyButton];
    [self.tableView reloadData];
}

- (NSMutableDictionary *)cacheExtra
{
    NSMutableDictionary *extra = self.staged[@"CacheExtra"];
    return [extra isKindOfClass:NSMutableDictionary.class] ? extra : [NSMutableDictionary dictionary];
}
- (NSString *)targetRegion
{
    NSString *raw = [NSUserDefaults.standardUserDefaults stringForKey:@"mgTargetRegion"];
    return [WQMGestaltRegionIDs() containsObject:raw] ? raw : @"us";
}
- (NSString *)targetCode
{
    return WQMGestaltRegionCode([self targetRegion], WQMGestaltOriginalProductType());
}
- (NSString *)targetSuffix
{
    return [[self targetCode] stringByAppendingString:@"/A"];
}
- (NSString *)expectedRegModel
{
    NSString *ogReg = WQMGestaltOriginalValue(kKeyRegModel) ?: [self cacheExtra][kKeyRegModel] ?: @"";
    return WQMGestaltRegionalRegModel([self targetRegion], WQMGestaltOriginalProductType(), ogReg);
}
- (BOOL)chinaHardware
{
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged ?: @{}, YES, &layout, nil);
    if (!data) return NO;
    NSDictionary *flags = WQMGestaltOriginalFlags(layout);
    if ([flags[@"greenTea"] boolValue] || [flags[@"wapi"] boolValue]) return YES;
    if (layout.wapiIndex >= 0 && ((const uint8_t *)data.bytes)[[layout wapiOffset]] == 1) return YES;
    return NO;
}
- (BOOL)regionCodeOn
{
    return [[self cacheExtra][kKeyRegionCode] isEqualToString:[self targetCode]];
}
- (BOOL)salesOn
{
    if (![[self cacheExtra][kKeyRegionSysconfig] isEqualToString:[self targetSuffix]]) return NO;
    NSString *model = [self expectedRegModel];
    if (model) return [[self cacheExtra][kKeyRegModel] isEqualToString:model];
    return YES;
}
- (void)applyRegionCode
{
    [self cacheExtra][kKeyRegionCode] = [self targetCode];
}
- (void)restoreRegionCode
{
    NSString *og = WQMGestaltOriginalValue(kKeyRegionCode);
    if ([og isKindOfClass:NSString.class] && og.length) {
        [self cacheExtra][kKeyRegionCode] =
            ([og isEqualToString:@"LL"] && [self chinaHardware]) ? @"CH" : og;
    } else if ([self chinaHardware]) {
        [self cacheExtra][kKeyRegionCode] = @"CH";
    } else {
        [[self cacheExtra] removeObjectForKey:kKeyRegionCode];
    }
}
- (void)applySales
{
    NSString *suffix = [self targetSuffix];
    [self cacheExtra][kKeyRegionSysconfig] = suffix;
    if (!WQMGestaltRaveSupported() && WQMGestaltOriginalValue(kKeyRegionInfo)) {
        [self cacheExtra][kKeyRegionInfo] = suffix;
    } else {
        [[self cacheExtra] removeObjectForKey:kKeyRegionInfo];
    }
    NSString *ogReg = WQMGestaltOriginalValue(kKeyRegModel) ?: [self cacheExtra][kKeyRegModel] ?: @"";
    NSString *model = WQMGestaltRegionalRegModel([self targetRegion],
                                                 WQMGestaltOriginalProductType(), ogReg);
    if (model) [self cacheExtra][kKeyRegModel] = model;
}
- (void)restoreSales
{
    NSString *ogSys = WQMGestaltOriginalValue(kKeyRegionSysconfig);
    if ([ogSys isKindOfClass:NSString.class] && ogSys.length) {
        [self cacheExtra][kKeyRegionSysconfig] =
            ([ogSys isEqualToString:@"LL/A"] && [self chinaHardware]) ? @"CH/A" : ogSys;
    } else if ([self chinaHardware]) {
        [self cacheExtra][kKeyRegionSysconfig] = @"CH/A";
    } else {
        [[self cacheExtra] removeObjectForKey:kKeyRegionSysconfig];
    }
    NSString *ogReg = WQMGestaltOriginalValue(kKeyRegModel);
    if ([ogReg isKindOfClass:NSString.class] && ogReg.length) {
        NSString *usModel = WQMGestaltUSRegModel(WQMGestaltOriginalProductType(), @"");
        NSString *cnModel = WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()];
        if (usModel && [ogReg isEqualToString:usModel] && [self chinaHardware] && cnModel) {
            [self cacheExtra][kKeyRegModel] = cnModel;
        } else {
            [self cacheExtra][kKeyRegModel] = ogReg;
        }
    } else if ([self chinaHardware] &&
               WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()]) {
        [self cacheExtra][kKeyRegModel] =
            WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()];
    } else {
        [[self cacheExtra] removeObjectForKey:kKeyRegModel];
    }
    if (WQMGestaltRaveSupported()) {
        [[self cacheExtra] removeObjectForKey:kKeyRegionInfo];
    } else {
        id og = WQMGestaltOriginalValue(kKeyRegionInfo);
        if (og) [self cacheExtra][kKeyRegionInfo] = og;
        else [[self cacheExtra] removeObjectForKey:kKeyRegionInfo];
    }
}
// 地区代码展示三段：{text, changed}
- (NSArray<NSArray *> *)regionSegments
{
    BOOL china = [self chinaHardware];
    NSString *ogCode = WQMGestaltOriginalValue(kKeyRegionCode);
    NSString *backupCode;
    if ([ogCode isKindOfClass:NSString.class] && ogCode.length) {
        backupCode = ([ogCode isEqualToString:@"LL"] && china) ? @"CH" : ogCode;
    } else {
        backupCode = china ? @"CH" : @"原机值";
    }
    NSString *stagedCode = [self cacheExtra][kKeyRegionCode];
    NSString *code = ([stagedCode isKindOfClass:NSString.class] && stagedCode.length)
        ? stagedCode : backupCode;
    NSString *ogSys = WQMGestaltOriginalValue(kKeyRegionSysconfig);
    NSString *backupSuffix;
    if ([ogSys isKindOfClass:NSString.class] && ogSys.length) {
        backupSuffix = ([ogSys isEqualToString:@"LL/A"] && china) ? @"CH/A" : ogSys;
    } else {
        backupSuffix = china ? @"CH/A" : @"原机值";
    }
    NSString *stagedSuffix = [self cacheExtra][kKeyRegionSysconfig];
    NSString *suffix = ([stagedSuffix isKindOfClass:NSString.class] && stagedSuffix.length)
        ? stagedSuffix : backupSuffix;
    NSString *ogReg = WQMGestaltOriginalValue(kKeyRegModel);
    NSString *backupModel;
    if ([ogReg isKindOfClass:NSString.class] && ogReg.length) {
        NSString *usModel = WQMGestaltUSRegModel(WQMGestaltOriginalProductType(), @"");
        NSString *cnModel = WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()];
        backupModel = (usModel && [ogReg isEqualToString:usModel] && china && cnModel)
            ? cnModel : ogReg;
    } else if (china && WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()]) {
        backupModel = WQMGestaltChinaRegByProduct()[WQMGestaltOriginalProductType()];
    } else {
        backupModel = @"原机值";
    }
    NSString *stagedModel = [self cacheExtra][kKeyRegModel];
    NSString *model = ([stagedModel isKindOfClass:NSString.class] && stagedModel.length)
        ? stagedModel : backupModel;
    return @[@[code, @(![code isEqualToString:backupCode])],
             @[suffix, @(![suffix isEqualToString:backupSuffix])],
             @[model, @(![model isEqualToString:backupModel])]];
}
- (BOOL)greenTeaReady
{
    return WQMGestaltResolveValidated(self.staged ?: @{}, NO, nil, nil) != nil;
}
- (BOOL)wapiReady
{
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged ?: @{}, YES, &layout, nil);
    return data && layout.wapiIndex >= 0;
}
- (BOOL)esimOn
{
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged ?: @{}, NO, &layout, nil);
    if (!data) return NO;
    const uint8_t *bytes = data.bytes;
    return bytes[[layout greenTeaOffset]] == 0 && bytes[[layout notGreenTeaOffset]] == 1;
}
- (BOOL)wifiOn
{
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged ?: @{}, YES, &layout, nil);
    if (!data || layout.wapiIndex < 0) return NO;
    return ((const uint8_t *)data.bytes)[[layout wapiOffset]] == 0;
}
- (void)setEsim:(BOOL)enabled
{
    NSString *err = nil;
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged, NO, &layout, &err);
    if (!data) {
        [self alert:@"动态解析失败，已拒绝修改！" message:err action:nil handler:nil];
        return;
    }
    NSMutableData *mutable = [data mutableCopy];
    uint8_t *bytes = mutable.mutableBytes;
    if (enabled) {
        bytes[[layout greenTeaOffset]] = 0;
        bytes[[layout notGreenTeaOffset]] = 1;
    } else {
        NSDictionary *flags = WQMGestaltOriginalFlags(layout);
        if (flags && !(![flags[@"greenTea"] boolValue] && [flags[@"notGreenTea"] boolValue])) {
            bytes[[layout greenTeaOffset]] = [flags[@"greenTea"] boolValue] ? 1 : 0;
            bytes[[layout notGreenTeaOffset]] = [flags[@"notGreenTea"] boolValue] ? 1 : 0;
        } else {
            bytes[[layout greenTeaOffset]] = 1;
            bytes[[layout notGreenTeaOffset]] = 0;
        }
    }
    NSMutableDictionary *test = [self.staged mutableCopy];
    test[@"CacheData"] = mutable;
    if (![layout validatePlist:test checkWapi:NO error:&err]) {
        [self alert:@"缓存数据校验未通过，已拒绝修改！" message:err action:nil handler:nil];
        return;
    }
    self.staged[@"CacheData"] = mutable;
}
- (void)setWifi:(BOOL)enabled
{
    NSString *err = nil;
    WQMGestaltLayout *layout = nil;
    NSData *data = WQMGestaltResolveValidated(self.staged, YES, &layout, &err);
    if (!data || layout.wapiIndex < 0) {
        [self alert:@"动态解析失败，已拒绝修改！"
            message:err ?: @"当前系统库未能唯一解析 wapi 槽位偏移。" action:nil handler:nil];
        return;
    }
    NSMutableData *mutable = [data mutableCopy];
    ((uint8_t *)mutable.mutableBytes)[[layout wapiOffset]] = enabled ? 0 : 1;
    NSMutableDictionary *test = [self.staged mutableCopy];
    test[@"CacheData"] = mutable;
    if (![layout validatePlist:test checkWapi:YES error:&err]) {
        [self alert:@"缓存数据校验未通过，已拒绝修改！" message:err action:nil handler:nil];
        return;
    }
    self.staged[@"CacheData"] = mutable;
}

- (void)alert:(NSString *)title message:(NSString *)message
       action:(NSString *)action handler:(void (^)(void))handler
{
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self alert:title message:message action:action handler:handler];
        });
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    if (action) {
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                                  style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:action
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *a) {
            if (handler) handler();
        }]];
    } else {
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                                  style:UIAlertActionStyleDefault handler:nil]];
    }
    alert.view.tintColor = WQMTheme.highlightColor;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)finishLoad
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.transitionFinished) {
            // Keep the result until the push transition ends; reloading
            // mid-transition re-lays-out the table and the card jumps.
            self.hasPendingFinishLoad = YES;
            return;
        }
        [self refreshApplyButton];
        [self.tableView reloadData];
    });
}

- (void)loadData
{
    NSString *dir = [kMGPath stringByDeletingLastPathComponent];
    if ([NSFileManager.defaultManager isWritableFileAtPath:kMGPath]) {
        self.hasWriteAccess = YES;
    } else {
        NSInteger code = 0;
        BOOL ok = wq_grant_with_diagnostics(dir, &code, NULL);
        self.hasWriteAccess = ok || [NSFileManager.defaultManager isWritableFileAtPath:kMGPath];
        if (!self.hasWriteAccess) {
            if (code == -1) {
                [self alert:@"缺少 App Group 签名权限（result: -1）"
                    message:@"当前侧载签名工具剥离了 App Group 容器权限，导致只能读取而无法写入 MobileGestalt。\n\n请更换保留 App Groups 能力的工具重新签名安装（免费个人自签推荐 SideStore / AltStore / Impactor / iLoader；证书重签请确保描述文件勾选了 App Groups 权限，切勿使用默认剥离权限的 Sideloadly 免费签）。"
                     action:nil handler:nil];
            } else {
                [self alert:@"获取 MobileGestalt 写入权限失败！"
                    message:[NSString stringWithFormat:@"错误码：%ld。修改将无法保存生效，请尝试重启本应用后再试。", (long)code]
                     action:nil handler:nil];
            }
        }
    }
    NSData *data = [NSData dataWithContentsOfFile:kMGPath];
    NSString *err = nil;
    if (!data || !WQMGestaltValidatePlistData(data, &err)) {
        [self alert:@"读取 MobileGestalt 失败！"
            message:@"当前无法正常加载配置文件，请检查日志。" action:nil handler:nil];
        self.staged = [NSMutableDictionary dictionary];
        self.baseline = @{};
        self.loaded = YES;
        [self finishLoad];
        return;
    }
    NSString *warning = nil;
    NSInteger outcome = WQMGestaltEnsureBackup(data, &warning);
    if (outcome == 1) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self alert:@"已自动找回初始备份！"
                message:@"检测到应用曾卸载重装，已从系统安全金库无损恢复你最初未修改的 MobileGestalt 备份（SHA-256 校验通过）。"
                 action:nil handler:nil];
        });
    } else if (outcome == 2 && warning) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self alert:@"首次备份异常状态提示"
                message:[NSString stringWithFormat:@"%@\n\n当前系统状态已被保存为初始备份。若希望获取 100%% 纯净基线，可在本页下方选择「清除并重建缓存」并重启。", warning]
                 action:nil handler:nil];
        });
    }
    NSDictionary *ogDict = WQMGestaltSavedDict();
    NSDictionary *ogExtra = ogDict[@"CacheExtra"];
    NSDictionary *ogArtwork = [ogExtra isKindOfClass:NSDictionary.class] ? ogExtra[kKeyArtwork] : nil;
    if (![ogArtwork isKindOfClass:NSDictionary.class]) {
        [self alert:@"读取 MobileGestalt 失败！"
            message:@"无法从 MobileGestalt 读取原始硬件配置" action:nil handler:nil];
        self.staged = [NSMutableDictionary dictionary];
        self.baseline = @{};
        self.loaded = YES;
        [self finishLoad];
        return;
    }
    self.baseline = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    self.staged = [NSPropertyListSerialization propertyListWithData:data
                                                           options:NSPropertyListMutableContainersAndLeaves
                                                            format:nil error:nil];
    WQMGestaltRecordBaseline(self.staged, ogDict);
    NSString *ogBuild = ogDict[@"CacheVersion"] ?: @"";
    NSString *curBuild = self.staged[@"CacheVersion"] ?: @"";
    if (!self.promptedBuildMismatch && ogBuild.length && curBuild.length &&
        ![ogBuild isEqualToString:curBuild]) {
        self.promptedBuildMismatch = YES;
        // 未修改判定简化：地区/eSIM/Wi-Fi 与备份一致才提示更新备份
        NSDictionary *curExtra = self.staged[@"CacheExtra"] ?: @{};
        BOOL unmodified =
            WQMGestaltValuesEqual(curExtra[kKeyRegionCode], ogExtra[kKeyRegionCode]) &&
            WQMGestaltValuesEqual(curExtra[kKeyRegionSysconfig], ogExtra[kKeyRegionSysconfig]) &&
            WQMGestaltValuesEqual(curExtra[kKeyRegModel], ogExtra[kKeyRegModel]) &&
            [self.staged[@"CacheData"] isEqual:ogDict[@"CacheData"]];
        if (unmodified) {
            __weak typeof(self) weakSelf = self;
            [self alert:@"检测到系统版本已更新"
                message:[NSString stringWithFormat:@"原始备份文件来自旧版系统 (%@)，而当前系统已更新至 %@（当前缓存处于未修改状态）。\n\n建议立即将原始备份同步更新为 %@ 的文件，以免后续误用旧版备份覆盖。", ogBuild, curBuild, curBuild]
                 action:@"更新原始备份" handler:^{
                WQMGestaltSaveBackup(data);
                [weakSelf loadData];
            }];
        }
    }
    self.loaded = YES;
    [self finishLoad];
}

- (NSMutableDictionary *)candidateDict:(NSString **)errorText
{
    NSData *snapshot = [NSPropertyListSerialization dataWithPropertyList:self.staged
                                                                  format:NSPropertyListBinaryFormat_v1_0
                                                                 options:0 error:nil];
    NSMutableDictionary *candidate = snapshot
        ? [NSPropertyListSerialization propertyListWithData:snapshot
                                                    options:NSPropertyListMutableContainersAndLeaves
                                                     format:nil error:nil] : nil;
    NSMutableDictionary *extra = candidate[@"CacheExtra"];
    if (![extra isKindOfClass:NSMutableDictionary.class]) {
        if (errorText) *errorText = @"无法构建待写入的 CacheExtra 字典！";
        return nil;
    }
    if (![extra[kKeyArtwork] isKindOfClass:NSMutableDictionary.class]) {
        if (errorText) *errorText = [NSString stringWithFormat:@"检测到 ArtworkTraits (%@) 字段缺失或非有效字典结构，为防止丢失屏幕特征已拦截写入！", kKeyArtwork];
        return nil;
    }
    if (WQMGestaltRaveSupported()) {
        [extra removeObjectForKey:kKeyRegionInfo];
        [extra removeObjectForKey:@"0L5PkT61qoH1b/B1USWqjQ"];
    }
    for (NSString *key in @[@"iyfxmLogGVIaH7aEgqwcIA", @"4snMZS8LJkSctKypt2m+xA",
                            @"hiHut/WR+B9Lx/vd0WyeNg", @"green-tea", @"not-green-tea", @"wapi"]) {
        [extra removeObjectForKey:key];
    }
    return candidate;
}
- (BOOL)hasPendingChanges
{
    if (!self.loaded || self.baseline.count == 0) return NO;
    NSMutableDictionary *candidate = [self candidateDict:nil];
    if (!candidate) return YES;
    return WQMGestaltComputeDiff(self.baseline, candidate).count > 0;
}
- (void)refreshApplyButton
{
    if ([self hasPendingChanges]) {
        UIBarButtonItem *apply = [[UIBarButtonItem alloc] initWithTitle:@"应用"
                                                                  style:UIBarButtonItemStyleDone
                                                                 target:self
                                                                 action:@selector(applyTapped)];
        apply.tintColor = WQMTheme.highlightColor;
        apply.enabled = self.hasWriteAccess;
        self.navigationItem.rightBarButtonItem = apply;
    } else {
        self.navigationItem.rightBarButtonItem = nil;
    }
}
- (void)applyTapped
{
    NSString *err = nil;
    NSMutableDictionary *candidate = [self candidateDict:&err];
    if (!candidate) {
        [self alert:@"无法应用更改" message:err action:nil handler:nil];
        return;
    }
    if (!WQMGestaltValidateTransition(self.baseline, candidate, &err)) {
        [self alert:@"无法应用更改" message:err action:nil handler:nil];
        return;
    }
    NSArray *diffs = WQMGestaltComputeDiff(self.baseline, candidate);
    if (diffs.count == 0) {
        [self alert:@"没有待应用的更改"
            message:@"当前各项配置与系统缓存文件中的内容完全一致，无需重复写入。"
             action:nil handler:nil];
        return;
    }
    NSMutableArray *lines = [@[@"本次更改内容："] mutableCopy];
    [diffs enumerateObjectsUsingBlock:^(NSDictionary *item, NSUInteger idx, BOOL *stop) {
        [lines addObject:[NSString stringWithFormat:@"%lu. %@", (unsigned long)idx + 1, item[@"label"]]];
        [lines addObject:[NSString stringWithFormat:@"    %@ → %@", item[@"before"], item[@"after"]]];
    }];
    [lines addObject:@""];
    [lines addObject:@"如果注销后没有生效，请手动重启！"];
    __weak typeof(self) weakSelf = self;
    [self alert:@"确认注销设备后更改生效"
        message:[lines componentsJoinedByString:@"\n"]
         action:@"确认注销" handler:^{
        [weakSelf commit:candidate];
    }];
}
- (void)commit:(NSMutableDictionary *)candidate
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:candidate
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0 error:nil];
    NSString *err = nil;
    if (data && WQMGestaltWriteDetailed(data, NO, &err)) {
        [self loadData];
        [self respring];
    } else {
        [self alert:@"应用 MobileGestalt 失败！" message:err ?: @"写入失败" action:nil handler:nil];
    }
}
- (void)respring
{
    NSString *html = @"<!DOCTYPE html><html><head><style>html,body{background:#000;margin:0;padding:0}iframe{background:#000;border:0}</style></head><body>"
        "<iframe id=\"frame\" srcdoc=\"\" sandbox=\"allow-forms allow-modals allow-orientation-lock allow-pointer-lock allow-popups allow-presentation allow-scripts\"></iframe>"
        "<script>const frame=document.getElementById('frame');"
        "const s=`<html><head><style>html,body{background:#000;margin:0;padding:0}</style></head><body><script>"
        "const c=document.createElement('div');"
        "c.style.cssText='perspective: 1px; perspective-origin: 9999999% 9999999%;';"
        "document.body.appendChild(c);"
        "for(let i=0;i<500;i++){let d=document.createElement('div');"
        "d.style.cssText='position: absolute; width: 100vw; height: 100vh; backdrop-filter: blur(100px); -webkit-backdrop-filter: blur(100px); transform: translate3d(100000px, 100000px, '+i+'px) rotateY(90deg);';"
        "c.appendChild(d);}"
        "setInterval(()=>{navigator.share({title:'R',text:'R'.repeat(100000)}).catch(()=>{});"
        "let x=new Uint8Array(1024*1024*10);crypto.getRandomValues(x);},0);"
        "<\\/script></body></html>`;"
        "frame.srcdoc=s;</script></body></html>";
    // 照原版呈现：WebView 可见全屏参与渲染（隐藏不生效），且从第一帧起全黑。
    // 原版 SwiftUI .brightness(-1.0) 把整个视图压黑；ObjC 无等价 API，
    // 故把 WebView 本体、scrollView、underPage 与网页 html/body 全部设黑，
    // 不加遮挡层，避免影响 backdrop-filter 合成载荷。
    UIWindow *window = self.view.window;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
                if (candidate.isKeyWindow) window = candidate;
            }
        }
    }
    WKWebView *web = [[WKWebView alloc] initWithFrame:window.bounds];
    web.backgroundColor = UIColor.blackColor;
    web.opaque = YES;
    web.scrollView.backgroundColor = UIColor.blackColor;
    if (@available(iOS 15.0, *)) web.underPageBackgroundColor = UIColor.blackColor;
    [window addSubview:web];
    self.respringWebView = web;
    [web loadHTMLString:html baseURL:nil];
}
- (void)exitApp
{
    [[UIControl new] sendAction:NSSelectorFromString(@"suspend") to:UIApplication.sharedApplication forEvent:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ exit(0); });
}

#pragma mark - 列表

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return WQMGestaltPatchedOS() ? 5 : 4;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (WQMGestaltPatchedOS()) section -= 1;
    switch (section) {
        case -1: return 1;
        case 0: return 3;
        case 1: return 4;
        case 2: return 2;
        default: return 4;
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"gestalt"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"gestalt"];
    }
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 14);
    cell.textLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    WQMSettingsApplyMinimumRowHeight(cell);
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.attributedText = nil;
    NSInteger section = indexPath.section;
    if (WQMGestaltPatchedOS()) section -= 1;
    NSInteger row = indexPath.row;
    if (section == -1) {
        cell.textLabel.text = @"当前系统版本已封堵 worse_query 漏洞";
        cell.textLabel.textColor = UIColor.systemRedColor;
        cell.detailTextLabel.text = @"iOS 27.3 beta 2+（及 26.7.3+）无法写入，最高支持 27.3 beta 1，建议停留在 27.2.1。";
        return cell;
    }
    if (section == 0) {
        NSArray *titles = @[@"本机型号", @"型号名称", @"系统版本"];
        NSString *machine = WQMGestaltMachineName();
        NSArray *values = @[machine,
                            WQMGestaltMarketingNames()[machine] ?: machine,
                            [@"iOS " stringByAppendingString:UIDevice.currentDevice.systemVersion]];
        cell.textLabel.text = titles[row];
        cell.detailTextLabel.text = values[row];
        return cell;
    }
    if (section == 1) {
        if (row == 0) {
            cell.textLabel.text = @"选择更改地区";
            cell.detailTextLabel.text = WQMGestaltRegionName([self targetRegion]);
            cell.detailTextLabel.textColor = WQMTheme.highlightColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if (row == 1 || row == 2) {
            cell.textLabel.text = row == 1 ? @"更改地区代码" : @"更改销售地区";
            UISwitch *toggle = [UISwitch new];
            toggle.onTintColor = WQMTheme.highlightColor;
            toggle.on = row == 1 ? [self regionCodeOn] : [self salesOn];
            toggle.tag = row;
            [toggle addTarget:self action:@selector(regionToggleChanged:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        } else {
            cell.textLabel.text = @"地区代码展示";
            NSMutableAttributedString *text = [NSMutableAttributedString new];
            NSArray *segments = [self regionSegments];
            [segments enumerateObjectsUsingBlock:^(NSArray *seg, NSUInteger idx, BOOL *stop) {
                if (idx > 0) {
                    [text appendAttributedString:[[NSAttributedString alloc]
                        initWithString:@"·" attributes:@{NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
                }
                UIColor *color = [seg[1] boolValue] ? WQMTheme.highlightColor
                                                    : UIColor.secondaryLabelColor;
                [text appendAttributedString:[[NSAttributedString alloc]
                    initWithString:seg[0] attributes:@{NSForegroundColorAttributeName: color}]];
            }];
            cell.detailTextLabel.attributedText = text;
        }
        return cell;
    }
    if (section == 2) {
        cell.textLabel.text = row == 0 ? @"解除国行设备 eSIM 限制" : @"无线局域网显示为 Wi-Fi";
        UISwitch *toggle = [UISwitch new];
        toggle.onTintColor = WQMTheme.highlightColor;
        toggle.on = row == 0 ? [self esimOn] : [self wifiOn];
        toggle.enabled = row == 0 ? [self greenTeaReady] : [self wapiReady];
        toggle.tag = row + 10;
        [toggle addTarget:self action:@selector(cacheToggleChanged:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }
    NSArray *actions = @[@"注销设备", @"清除并重建缓存", @"重新生成原始备份", @"一键恢复原始配置"];
    cell.textLabel.text = actions[row];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (row == 3) {
        cell.detailTextLabel.text = @"已双重安全备份";
        cell.detailTextLabel.textColor = WQMTheme.highlightColor;
    }
    if ((row == 1 || row == 3) && !self.hasWriteAccess) {
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}
- (void)regionToggleChanged:(UISwitch *)toggle
{
    if (!self.loaded) { [self.tableView reloadData]; return; }
    if (toggle.tag == 1) {
        if (toggle.on) [self applyRegionCode]; else [self restoreRegionCode];
    } else {
        if (toggle.on) [self applySales]; else [self restoreSales];
    }
    [self refreshApplyButton];
    [self.tableView reloadData];
}
- (void)cacheToggleChanged:(UISwitch *)toggle
{
    if (!self.loaded) { [self.tableView reloadData]; return; }
    if (toggle.tag == 10) [self setEsim:toggle.on];
    else [self setWifi:toggle.on];
    [self refreshApplyButton];
    [self.tableView reloadData];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!self.loaded) return;
    NSInteger section = indexPath.section;
    if (WQMGestaltPatchedOS()) section -= 1;
    if (section == 1 && indexPath.row == 0) {
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择更改地区"
                                                                       message:nil
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        BOOL codeOn = [self regionCodeOn];
        BOOL salesOn = [self salesOn];
        for (NSString *region in WQMGestaltRegionIDs()) {
            NSString *name = WQMGestaltRegionName(region);
            if ([region isEqualToString:[self targetRegion]]) {
                name = [@"✓ " stringByAppendingString:name];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:name
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *a) {
                [NSUserDefaults.standardUserDefaults setObject:region forKey:@"mgTargetRegion"];
                if (codeOn) [self applyRegionCode];
                if (salesOn) [self applySales];
                [self refreshApplyButton];
                [self.tableView reloadData];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
                                                  style:UIAlertActionStyleCancel handler:nil]];
        sheet.view.tintColor = WQMTheme.highlightColor;
        sheet.popoverPresentationController.sourceView =
            [tableView cellForRowAtIndexPath:indexPath];
        [self presentViewController:sheet animated:YES completion:nil];
        return;
    }
    if (section != 3) return;
    __weak typeof(self) weakSelf = self;
    switch (indexPath.row) {
        case 0: {
            [self alert:@"确认注销设备？" message:@"确认后将注销当前设备！"
                 action:@"确认注销" handler:^{ [weakSelf respring]; }];
            break;
        }
        case 1: {
            if (!self.hasWriteAccess) return;
            [self alert:@"确定要彻底重建 MobileGestalt 缓存吗？"
                message:@"重置 MobileGestalt 将删除系统原始缓存文件并让系统在重启时重新生成。这有助于彻底清除无法还原的修改，但存在极低概率引发异常，请谨慎操作。"
                 action:@"确认重建" handler:^{
                NSString *err = nil;
                if (WQMGestaltCleanRebuild(&err)) {
                    weakSelf.staged = [NSMutableDictionary dictionary];
                    weakSelf.baseline = @{};
                    [weakSelf refreshApplyButton];
                    [weakSelf.tableView reloadData];
                    UIAlertController *done = [UIAlertController
                        alertControllerWithTitle:@"已准备缓存重建！"
                        message:@"已移除当前 MobileGestalt 缓存并将旧备份安全归档。请立即【手动重启你的设备】，系统将在开机时从硬件熔丝重新生成 100% 纯净的参数。"
                        preferredStyle:UIAlertControllerStyleAlert];
                    [done addAction:[UIAlertAction actionWithTitle:@"退出并手动重启"
                                                             style:UIAlertActionStyleDefault
                                                           handler:^(__unused UIAlertAction *a) {
                        [weakSelf exitApp];
                    }]];
                    done.view.tintColor = WQMTheme.highlightColor;
                    [weakSelf presentViewController:done animated:YES completion:nil];
                } else {
                    [weakSelf alert:@"重建缓存失败！" message:err action:nil handler:nil];
                }
            }];
            break;
        }
        case 2: {
            [self alert:@"警告！"
                message:@"重新生成原始备份前，请确保当前已还原所有修改，否则当前处于开启状态的修改会被写入新的原始备份中！"
                 action:@"确认覆盖" handler:^{
                NSFileManager *fm = NSFileManager.defaultManager;
                [fm removeItemAtPath:WQMGestaltSavedPath() error:nil];
                [fm removeItemAtPath:WQMGestaltSavedSHAPath() error:nil];
                [fm removeItemAtPath:kMGVaultPath error:nil];
                [fm removeItemAtPath:kMGVaultSHAPath error:nil];
                WQMGestaltResetPrefs();
                [weakSelf loadData];
            }];
            break;
        }
        case 3: {
            if (!self.hasWriteAccess) return;
            [self alert:@"确认一键恢复本机参数？"
                message:@"即将执行本机参数恢复：\n\n1. 严格核对备份的 SHA-256 摘要、系统版本、CacheUUID 与真实硬件型号；\n2. 通过无零字节窗口原位刷盘 (pwrite + F_FULLFSYNC) 恢复 MobileGestalt 并读回验证；\n3. 同步复位本地自定义键值、自定义机型名与越界门禁开关，杜绝残留回写。"
                 action:@"确认恢复" handler:^{
                NSString *title = nil;
                NSString *reason = nil;
                NSInteger result = WQMGestaltFactoryRestore(&title, &reason);
                if (result == 0) {
                    [weakSelf loadData];
                    [weakSelf alert:@"已恢复并校验参数！" message:reason
                             action:@"立即注销" handler:^{ [weakSelf respring]; }];
                } else if (result == 1) {
                    [weakSelf alert:title message:reason
                             action:@"重建系统纯净缓存" handler:^{
                        NSString *err = nil;
                        if (WQMGestaltCleanRebuild(&err)) {
                            UIAlertController *done = [UIAlertController
                                alertControllerWithTitle:@"已准备缓存重建！"
                                message:@"已移除当前 MobileGestalt 缓存并将旧备份安全归档。请立即【手动重启你的设备】，系统将在开机时从硬件熔丝重新生成 100% 纯净的参数。"
                                preferredStyle:UIAlertControllerStyleAlert];
                            [done addAction:[UIAlertAction actionWithTitle:@"退出并手动重启"
                                                                     style:UIAlertActionStyleDefault
                                                                   handler:^(__unused UIAlertAction *a) {
                                [weakSelf exitApp];
                            }]];
                            done.view.tintColor = WQMTheme.highlightColor;
                    [weakSelf presentViewController:done animated:YES completion:nil];
                        } else {
                            [weakSelf alert:@"重建缓存失败！" message:err action:nil handler:nil];
                        }
                    }];
                } else {
                    [weakSelf alert:@"还原 MobileGestalt 失败！" message:reason
                             action:nil handler:nil];
                }
            }];
            break;
        }
    }
}

@end
