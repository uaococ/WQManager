#import <UIKit/UIKit.h>

@class WQMBackupRecord;
NS_ASSUME_NONNULL_BEGIN

@interface WQMMigrationReceiveViewController : UITableViewController
- (instancetype)initWithImportedBackup:(void (^)(WQMMigrationReceiveViewController *receiver, WQMBackupRecord *backup))imported;
/// 带上从外部链接拿到的迁移码，页面出现后直接进入接收确认；传 nil 等同扫码/粘贴流程。
- (instancetype)initWithImportedBackup:(void (^)(WQMMigrationReceiveViewController *receiver, WQMBackupRecord *backup))imported
                          initialCode:(nullable NSString *)code;
@end

NS_ASSUME_NONNULL_END
