#import <Foundation/Foundation.h>

@class WQMBackupRecord;
@class WQMTrashItem;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupArchiveService : NSObject

+ (NSString *)backupContentTypeIdentifier;

- (void)prepareExportForBackup:(WQMBackupRecord *)backup
                    completion:(void (^)(NSURL *_Nullable exportURL, NSError *_Nullable error))completion;

- (void)importBackupAtURL:(NSURL *)sourceURL
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

/// Consumes the extracted directory under an app-owned migration staging folder.
- (void)importStagedMigrationAtURL:(NSURL *)url
    completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

/// A Wi-Fi migration of a backup: the backup folder packed into one file for
/// the transfer, with its SHA-256 digest for the code. The transfer itself is
/// plain HTTP on the local network; the digest only checks the download.
- (NSProgress *)prepareMigrationForBackup:(WQMBackupRecord *)backup
    completion:(void (^)(NSURL *_Nullable file, NSString *_Nullable digest,
                         NSError *_Nullable error))completion;

/// Moves backups into the recycle bin, one bin item per backup in a single
/// session: the folder is renamed there and its registry row goes with it in
/// the session manifest, so restoring from the bin puts both back. A protected
/// backup is refused, except an old-format one, whose protection cannot be
/// turned off.
/// `failures` names each backup that stayed, with why; the rest still move.
- (void)trashBackups:(NSArray<WQMBackupRecord *> *)backups
          completion:(void (^)(NSUInteger trashed, NSArray<NSString *> *failures))completion;

/// Puts a backup item of the recycle bin back into the library, at the place
/// it came from (a name taken since gets a "-2" suffix, and the registry row
/// follows). The row is restored only when the backup's fingerprint still
/// matches it; a mismatch leaves the item in the bin. Synchronous: call it
/// off the main thread.
+ (BOOL)restoreTrashedBackup:(WQMTrashItem *)item error:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END

