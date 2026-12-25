#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMMigrationArchive : NSObject

// Synchronous streaming operations for a worker queue. Destination paths must be owned by the caller.
+ (nullable NSString *)packDirectory:(NSURL *)package toFile:(NSURL *)file cancellation:(NSProgress *)cancellation
                              error:(NSError **)error;
+ (BOOL)unpackFile:(NSURL *)file expectedDigest:(NSString *)digest toNewDirectory:(NSURL *)package
      cancellation:(NSProgress *)cancellation error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
