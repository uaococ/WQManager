//
//  WQMFileAccessMark.h
//  WQManager
//
//  The shared "no access" mark for file and folder rows: greyed, a lock
//  icon, and 无访问权限 in the subtitle. Every list decides access the same
//  way so a row is never marked in one place and plain in another.
//

#import <UIKit/UIKit.h>
#import <errno.h>
#import <unistd.h>
#import "WQMLanguageManager.h"

NS_ASSUME_NONNULL_BEGIN

/// YES only when the system refuses reading (and, for a folder, entering)
/// `path` with EACCES/EPERM. A missing item (ENOENT) or any other error is
/// not a permission problem and must not be marked as one.
///
/// The caller must already hold whatever grant the path needs (a container
/// grant covers everything below it): without it, access(2) reports the
/// sandbox refusal for perfectly readable files in other apps' containers,
/// and every row would be marked. Lists whose scan dropped its grants
/// re-acquire the container grant before checking, and leave rows unmarked
/// when the grant cannot be had, rather than guess.
static inline BOOL WQMPathHasNoAccess(NSString *_Nullable path, BOOL isDirectory)
{
    if (!path.length) return NO;
    int mode = R_OK | (isDirectory ? X_OK : 0);
    if (access(path.fileSystemRepresentation, mode) == 0) return NO;
    return errno == EACCES || errno == EPERM;
}

/// The subtitle wording, in the app's language.
static inline NSString *WQMNoAccessText(void)
{
    return WQML(@"FILE_NO_ACCESS", @"无访问权限");
}

/// `subtitle` with the no-access wording appended when `noAccess`, so the
/// size or folder line a row already had is kept, not replaced.
static inline NSString *WQMSubtitleWithNoAccess(NSString *_Nullable subtitle, BOOL noAccess)
{
    if (!noAccess) return subtitle ?: @"";
    return subtitle.length ? [subtitle stringByAppendingFormat:@" · %@", WQMNoAccessText()]
                           : WQMNoAccessText();
}

/// The lock shown on a marked row.
static inline UIImage *_Nullable WQMNoAccessLockImage(void)
{
    return [UIImage systemImageNamed:@"lock.fill"];
}

NS_ASSUME_NONNULL_END
