#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The App Group this build is signed with: the first group in its
/// entitlements whose container exists. `scripts/sign_ldid.sh` can sign with a
/// group other than the default, so the identifier is read, never assumed.
/// The default identifier is the answer only when the entitlements cannot be read.
FOUNDATION_EXPORT NSString *WQMSharedAppGroupIdentifier(void);
/// The choice itself, apart from the system calls: the first string in
/// `entitled` that `available` accepts, else the default identifier.
FOUNDATION_EXPORT NSString *WQMSharedAppGroupChoose(id _Nullable entitled, BOOL (^available)(NSString *group));

@interface WQMSharedInbox : NSObject

+ (nullable NSURL *)inboxURLCreatingIfNeeded:(BOOL)create error:(NSError *_Nullable *_Nullable)error;
+ (NSArray<NSURL *> *)pendingURLs;
+ (BOOL)enqueueURL:(NSURL *)sourceURL error:(NSError *_Nullable *_Nullable)error;
+ (nullable NSURL *)takeNextPendingURL:(NSError *_Nullable *_Nullable)error;

/// Absolute path of the App Group inbox, or nil when the group is unavailable.
+ (nullable NSString *)inboxPath;

/// Removes inbox items (backup packages and .incoming staging directories)
/// older than `maxAge` seconds. Returns the number removed; `freedBytes`
/// receives the reclaimed size.
+ (NSUInteger)purgeStaleItemsOlderThan:(NSTimeInterval)maxAge
                            freedBytes:(nullable unsigned long long *)freedBytes;

@end

NS_ASSUME_NONNULL_END
