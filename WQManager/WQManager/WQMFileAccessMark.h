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

/// YES when a regular file can be read but not saved: the file itself or
/// its folder refuses writing (an atomic save needs the folder). Same
/// grant precondition as WQMPathHasNoAccess. Folders are never marked:
/// a folder refusing writes is a different thing from a read-only file.
static inline BOOL WQMPathIsReadOnly(NSString *_Nullable path)
{
    if (!path.length) return NO;
    if (access(path.fileSystemRepresentation, R_OK) != 0) return NO;
    if (access(path.fileSystemRepresentation, W_OK) != 0 &&
        (errno == EACCES || errno == EPERM)) return YES;
    NSString *parent = path.stringByDeletingLastPathComponent;
    if (parent.length && access(parent.fileSystemRepresentation, W_OK | X_OK) != 0 &&
        (errno == EACCES || errno == EPERM)) return YES;
    return NO;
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

/// 只读 wording and the crossed-out pencil shown on a read-only row.
/// The lock already means 无访问权限 (cannot even read); read-only can
/// be opened and read, just not edited, so it gets its own mark and
/// the title is not greyed.
static inline NSString *WQMReadOnlyText(void)
{
    return WQML(@"FILE_READ_ONLY", @"只读");
}

static inline UIImage *_Nullable WQMReadOnlyImage(void)
{
    return [UIImage systemImageNamed:@"pencil.slash"];
}

/// `subtitle` with the access mark appended: 无访问权限 wins over 只读.
static inline NSString *WQMSubtitleWithAccessMark(NSString *_Nullable subtitle,
                                                  BOOL noAccess, BOOL readOnly)
{
    if (noAccess) return WQMSubtitleWithNoAccess(subtitle, YES);
    if (!readOnly) return subtitle ?: @"";
    return subtitle.length ? [subtitle stringByAppendingFormat:@" · %@", WQMReadOnlyText()]
                           : WQMReadOnlyText();
}

NS_ASSUME_NONNULL_END
