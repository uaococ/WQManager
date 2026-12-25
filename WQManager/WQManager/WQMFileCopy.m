#import "WQMFileCopy.h"
#import "WQAppsSupport.h"
#include <sys/stat.h>

BOOL WQMIsSpecialFileAtPath(NSString *path)
{
    struct stat info;
    if (WQAppsSupportLstatWithGrant(path, &info) != 0) return NO;
    return S_ISSOCK(info.st_mode) || S_ISFIFO(info.st_mode) || S_ISCHR(info.st_mode) || S_ISBLK(info.st_mode);
}

@interface WQMSpecialFileSkipper : NSObject <NSFileManagerDelegate>
@end

@implementation WQMSpecialFileSkipper

- (BOOL)fileManager:(NSFileManager *)fileManager shouldCopyItemAtPath:(NSString *)source toPath:(NSString *)destination
{
    return !WQMIsSpecialFileAtPath(source);
}

@end

NSFileManager *WQMCopyingFileManager(void)
{
    // The delegate is held weakly by the manager: one shared, stateless instance.
    static WQMSpecialFileSkipper *skipper;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ skipper = [WQMSpecialFileSkipper new]; });
    NSFileManager *manager = [NSFileManager new];
    manager.delegate = skipper;
    return manager;
}
