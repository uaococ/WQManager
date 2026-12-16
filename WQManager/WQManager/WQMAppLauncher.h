#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Opens another installed app (LaunchServices; checked on a device with WQManager's
/// signature, S0 probe M, 2026-12-09). NO when the system would not.
FOUNDATION_EXPORT BOOL WQMOpenAppWithBundleIdentifier(NSString *bundleIdentifier);

NS_ASSUME_NONNULL_END
