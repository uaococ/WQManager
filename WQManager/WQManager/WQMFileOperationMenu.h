//
//  WQMFileOperationMenu.h
//  WQManager
//
//  Copy / cut / rename menu actions shared by every file list, so each entry
//  point stages into the same WQMFilePasteboard the browsers paste from.
//  GPL-3.0, same as the rest of the app.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMFileOperationMenu : NSObject

/// Backup storage and protected system paths are never written through
/// generic file operations (same refusals as the container browser).
+ (BOOL)writeRefusedForPath:(NSString *)path;

/// Copy always; Cut only when allowCut (the caller knows the source may be
/// written); Rename only for a single path when allowRename; copy-path
/// last. `refresh` runs after a rename lands so the list can reload; it
/// may be nil. When `noAccess` (the caller's stored mark: the item cannot
/// be read) every action that would read or write it is shown disabled
/// instead of being left out, so the menu still says what would be there
/// with access; copying the path stays enabled, as in the file browser.
+ (NSArray<UIAction *> *)actionsForPaths:(NSArray<NSString *> *)paths
                                allowCut:(BOOL)allowCut
                             allowRename:(BOOL)allowRename
                                noAccess:(BOOL)noAccess
                               presenter:(UIViewController *)presenter
                                 refresh:(void (^_Nullable)(void))refresh;

@end

NS_ASSUME_NONNULL_END
