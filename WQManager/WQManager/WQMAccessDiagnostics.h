#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Automatic access-capability detection: device and system identity, and
/// whether an App Group declared in the current process's signing
/// entitlements has a container that actually opens.
@interface WQMAccessDiagnostics : NSObject
+ (NSDictionary *)environment;
@end

NS_ASSUME_NONNULL_END
