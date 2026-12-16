#import <UIKit/UIKit.h>

@class WQMAppModel, WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMRestoreWorkbenchViewController : UIViewController

- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups
                      targetApp:(nullable WQMAppModel *)app
                        restore:(nullable void (^)(WQMBackupRecord *backup))restore;

- (instancetype)initWithBackup:(WQMBackupRecord *)backup
                     targetApp:(nullable WQMAppModel *)app
                       restore:(nullable void (^)(WQMBackupRecord *backup))restore;

@end

NS_ASSUME_NONNULL_END
