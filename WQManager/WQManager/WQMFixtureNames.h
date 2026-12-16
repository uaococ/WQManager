#import <Foundation/Foundation.h>

/// Sample app names of the UI fixtures (DEBUG builds only). Made-up category words, never a real
/// app; WQM_UI_FIXTURE_NAMES=en gives them in English, for English screenshots.
static inline NSString *WQMFixtureName(NSString *name)
{
    if (![NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURE_NAMES"] isEqualToString:@"en"]) return name;
    NSDictionary<NSString *, NSString *> *english = @{@"社交": @"Social", @"剪辑": @"Editor", @"短视频": @"Shorts",
                                                       @"照片": @"Photos", @"文件": @"Files"};
    return english[name] ?: name;
}
