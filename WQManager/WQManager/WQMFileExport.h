#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Exporting files out of another app's container to the Files app.
/// The system share sheet cannot read those paths (it comes up blank),
/// so the items are first copied into this app's own temporary storage
/// and the document picker exports the copies; the staged copies are
/// removed once the picker finishes, saved or cancelled.
@interface WQMFileExport : NSObject

/// Copies `paths` (files or folders) to staging, then presents the
/// system save-to-Files picker from `presenter`. The completion runs on
/// the main queue: `exported` is YES only when the user picked a
/// destination, `count` is how many items were staged for export.
+ (void)exportPaths:(NSArray<NSString *> *)paths
               from:(UIViewController *)presenter
         completion:(nullable void (^)(BOOL exported, NSUInteger count))completion;

@end

NS_ASSUME_NONNULL_END
