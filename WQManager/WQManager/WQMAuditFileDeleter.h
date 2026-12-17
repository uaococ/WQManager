//
//  WQMAuditFileDeleter.h
//  WQManager
//
//  Moving audit/search files into the recycle bin, shared by Large Files
//  and Find Files so both delete the same way.
//

#import <UIKit/UIKit.h>

@class WQMAppModel;
@class WQMAuditFile;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAuditFileDeleter : NSObject

- (instancetype)initWithAppsByBundle:(NSDictionary<NSString *, WQMAppModel *> *)appsByBundle
                           presenter:(UIViewController *)presenter;

/// Straight into the recycle bin, no confirmation dialog, like the file
/// browser. Files can span apps and folders; they move group by group
/// (one app, one folder per group), each group its own bin session.
/// `completion` receives the absolute paths actually moved.
- (void)deleteFiles:(NSArray<WQMAuditFile *> *)files
         completion:(void (^_Nullable)(NSSet<NSString *> *removedPaths))completion;

@end

NS_ASSUME_NONNULL_END
