#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Automatic access-capability detection: signing evidence from the current
/// process, not a guess about the certificate/vendor used to install.
@interface WQMAccessDiagnostics : NSObject
+ (NSDictionary *)environmentWithProtectedDataAvailable:(BOOL)available;
@end

NS_ASSUME_NONNULL_END
