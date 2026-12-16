#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Removes temporary artifacts left behind by interrupted backups, imports or
/// exports. Runs once at launch on a utility queue; never blocks the UI.
@interface WQMHousekeeping : NSObject

+ (void)runAtLaunch;

/// Diagnostics 0.7.0 wrote to Documents, where the Files app shows them. They
/// are written to Library/Caches since 0.7.1.
+ (void)removeLegacyDiagnosticsIn:(nullable NSString *)documents;
/// Items in `directory` named `prefix`… last changed before `cutoff` (launch): left by a run
/// that ended.
+ (void)removeIn:(nullable NSString *)directory prefix:(NSString *)prefix changedBefore:(nullable NSDate *)cutoff;

/// Everything in the staging area last changed before this launch: what interrupted
/// backups left (copies, half-written backups). Cleared at once rather than
/// after an hour; work started in this
/// launch is newer and stays. A Safety-<RestoreID> folder a journal in `recoveryRoot`
/// names is kept: an interrupted restore rolls back from it (§9.1, §9.3).
+ (void)removeStagingIn:(nullable NSString *)stagingRoot keepingFor:(nullable NSString *)recoveryRoot
          changedBefore:(NSDate *)cutoff;

/// Testable core. Only entries older than `maxAge` are removed.
+ (void)runWithStagingRoot:(nullable NSString *)stagingRoot
              recoveryRoot:(nullable NSString *)recoveryRoot
             temporaryRoot:(nullable NSString *)temporaryRoot
                    maxAge:(NSTimeInterval)maxAge;

@end

NS_ASSUME_NONNULL_END
