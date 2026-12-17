//
//  WQMGoToPathViewController.h
//  WQManager
//
//  前往路径 as its own page, in the Find Files page's style: leading
//  title beside the back button, a big path field, live suggestions
//  from the folder being typed, and recent paths below.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMGoToPathViewController : UITableViewController

/// `openPath` opens a validated absolute path (folder browser or file
/// preview); the caller owns that routing.
- (instancetype)initWithOpenPath:(void (^)(NSString *path))openPath;

@end

NS_ASSUME_NONNULL_END
