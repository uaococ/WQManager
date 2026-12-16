#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A system container area shown as a file list: the path row with its copy
/// button on top, then one card per child folder, tapping one opens it in
/// the file browser. Writes stay blocked by the safety policy.
///
/// - System shared containers (/private/var/containers/Shared/SystemGroup): the parent
///   itself cannot be listed (it gets no token; its children do), so known
///   child names are probed one by one and only existing ones shown.
@interface WQMSystemGroupViewController : UITableViewController

- (instancetype)initSystemGroup;
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
