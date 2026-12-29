//
//  WQMAuditFileDeleter.h
//  WQManager
//
//  Deleting search-result files for good, used by the global file search
//  so its deletes behave like the file browser's.
//

#import <UIKit/UIKit.h>

@class WQMAuditFile;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAuditFileDeleter : NSObject

- (instancetype)initWithPresenter:(UIViewController *)presenter;

/// Asks first, then deletes for good, like the file browser.
/// `completion` receives the absolute paths actually deleted.
- (void)deleteFile:(WQMAuditFile *)file
        completion:(void (^_Nullable)(NSSet<NSString *> *removedPaths))completion;

@end

NS_ASSUME_NONNULL_END
