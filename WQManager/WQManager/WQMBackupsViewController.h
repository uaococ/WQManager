#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupsViewController : UITableViewController <UIDocumentPickerDelegate>
@property (nonatomic, copy, nullable) UIViewController *(^migrationPreviewProvider)(WQMBackupRecord *backup);
- (void)importBackupAtURL:(NSURL *)url;
- (void)presentImportPicker;
/// 用外部传入的迁移码（系统相机扫到的 deep link）直接打开接收页。
- (void)receiveMigrationWithCode:(NSString *)code;
/// 从应用页跳到这个 App 的备份：打开它的备份页；它没有备份（或传 nil）时
/// 回到备份总览顶部。数据还没读完时先记下，读完再跳。
- (void)showBackupsForBundleIdentifier:(nullable NSString *)bundleIdentifier;
@end

NS_ASSUME_NONNULL_END

