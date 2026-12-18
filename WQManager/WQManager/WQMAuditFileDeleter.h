//
//  WQMAuditFileDeleter.h
//  WQManager
//
//  Moving search-result files into the recycle bin, used by the global
//  file search so its deletes behave like the file browser's.
//

#import <UIKit/UIKit.h>

@class WQMAppModel;
@class WQMAuditFile;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAuditFileDeleter : NSObject

- (instancetype)initWithAppsByBundle:(NSDictionary<NSString *, WQMAppModel *> *)appsByBundle
                           presenter:(UIViewController *)presenter;

/// Straight into the recycle bin, no confirmation dialog, like the file
/// browser, in its own bin session.
/// `completion` receives the absolute paths actually moved.
- (void)deleteFile:(WQMAuditFile *)file
        completion:(void (^_Nullable)(NSSet<NSString *> *removedPaths))completion;

@end

NS_ASSUME_NONNULL_END
