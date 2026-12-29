//
//  WQMExtraTools.h
//  WQManager
//
//  Features ported from WQFiles (GPL-3.0) at the user's selection:
//  text/plist editing, ZIP compress/extract, clear app data and app bundle browsing.
//  GPL-3.0, same as the rest of the app.
//

#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMExtraTools : NSObject

#pragma mark ZIP
+ (void)compressPaths:(NSArray<NSString *> *)paths
            presenter:(UIViewController *)presenter
              refresh:(void (^_Nullable)(void))refresh;
+ (void)extractZipAtPath:(NSString *)path
               presenter:(UIViewController *)presenter
                 refresh:(void (^_Nullable)(void))refresh;
+ (BOOL)isZipPath:(NSString *)path;

#pragma mark Clear cache
/// Confirm, then clear only Library/Caches + tmp of the app (cleaner logic).
+ (void)confirmClearCacheForApp:(WQMAppModel *)app
                      presenter:(UIViewController *)presenter
                     completion:(void (^_Nullable)(BOOL cleared))completion;

#pragma mark Clear data
/// Confirm, then delete Documents + Library + tmp contents of the app.
+ (void)confirmClearDataForApp:(WQMAppModel *)app
                     presenter:(UIViewController *)presenter
                    completion:(void (^_Nullable)(BOOL cleared))completion;

#pragma mark File writing (editors)
/// Writes data back to a file in another container, borrowing a grant.
+ (BOOL)writeData:(NSData *)data toPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;
+ (nullable NSData *)readDataAtPath:(NSString *)path maxBytes:(NSUInteger)maxBytes;
/// YES when saving to `path` would be refused (protected/backup storage,
/// or the file/folder refuses writing under the same grant a save takes).
/// Editors check this before offering any edit entry.
+ (BOOL)isReadOnlyPath:(NSString *)path;

@end

/// Plain-text editor with a save button writing back to the original file.
@interface WQMTextEditorViewController : UIViewController
- (instancetype)initWithPath:(NSString *)path;
@end

/// Plist editor: key/value rows, drill into dictionaries and arrays,
/// edit scalar values, save in the original format (binary stays binary).
@interface WQMPlistEditorViewController : UITableViewController
- (instancetype)initWithPath:(NSString *)path;
@end

NS_ASSUME_NONNULL_END
