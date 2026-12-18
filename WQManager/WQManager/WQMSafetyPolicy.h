#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMConfirmationState) {
    WQMConfirmationStateIdle = 0,
    WQMConfirmationStateScopeAcknowledged,
    WQMConfirmationStateAuthorized,
};

@interface WQMSafetyPolicy : NSObject

+ (NSArray<NSString *> *)allowedCleanupRelativePaths;
+ (NSArray<NSString *> *)protectedAbsolutePaths;

+ (BOOL)isAllowedCleanupPath:(NSString *)targetPath
      inAppDataContainer:(NSString *)containerPath
                   reason:(NSString *_Nullable *_Nullable)reason;

+ (BOOL)isProtectedSystemPath:(NSString *)path;

@end

/// `path` with every symlink component that can be read resolved (the
/// /var alias included) and "." / ".." folded against the resolved
/// prefix, never textually across a link. Components that do not exist
/// or cannot be stat'ed are kept as written, so the result is never less
/// specific than the input. For safety checks that compare paths as
/// text: a link inside an allowed folder must not smuggle a protected
/// target past a prefix test.
NSString *_Nullable WQMResolvedPathForSafetyCheck(NSString *_Nullable path);

@interface WQMConfirmationGate : NSObject

@property (nonatomic, copy, readonly, nullable) NSString *operationIdentifier;
@property (nonatomic, readonly) WQMConfirmationState state;

- (BOOL)beginForOperation:(NSString *)operationIdentifier;
- (BOOL)acknowledgeScopeForOperation:(NSString *)operationIdentifier;
- (BOOL)authorizeExecutionForOperation:(NSString *)operationIdentifier;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END

