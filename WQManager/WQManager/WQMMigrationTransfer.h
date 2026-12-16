#import <Foundation/Foundation.h>

@class WQMBackupRecord;
NS_ASSUME_NONNULL_BEGIN

/// wqmanager://receive?url=<http://private-address:port/uuid>&sha256=<64 hex>:
/// where to download, and the digest of the file. Exactly these two. The
/// transfer is plain HTTP on the local network; the digest only checks that
/// what arrived is what was sent.
@interface WQMMigrationCode : NSObject
@property (nonatomic, readonly) NSURL *URL;
@property (nonatomic, readonly) NSString *digest;
+ (nullable NSString *)codeWithDownloadURL:(NSURL *)url digest:(NSString *)digest;
+ (nullable instancetype)parse:(NSString *)code;
/// A code from an older WQManager (it carries a third, key, item this version
/// no longer uses): not accepted, but recognised, so the person is told to
/// update the sending phone rather than that the code is invalid.
+ (BOOL)isLegacyCode:(NSString *)code;
@end

@interface WQMMigrationTransfer : NSObject
/// Call on the main thread. Reports bytes, then verification, then publication.
- (void)receiveCode:(WQMMigrationCode *)code
           progress:(void (^)(int64_t received, int64_t total))progress
          verifying:(void (^)(void))verifying
          importing:(void (^)(void))importing
         completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
