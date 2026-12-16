#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMWiFiShareViewController : UITableViewController

/// Takes ownership of a disposable copy in its own staging directory.
- (instancetype)initWithStagedFile:(NSURL *)file;
/// A Wi‑Fi migration: the package and its digest (the digest goes into the
/// code shown here).
- (instancetype)initWithStagedFile:(NSURL *)file migrationDigest:(NSString *)digest;

@end

NS_ASSUME_NONNULL_END
