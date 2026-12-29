#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Sockets, named pipes and device nodes: they only mean something while the app that
/// made them runs (it makes them again when it starts), and they cannot be copied.
/// Backups leave them out; tree listings and content signatures skip them the same way.
FOUNDATION_EXPORT BOOL WQMIsSpecialFileAtPath(NSString *path);

/// A file manager whose copies leave out special files (and copy everything else as
/// -copyItemAtPath:toPath:error: does). One per copy: it carries its own delegate.
FOUNDATION_EXPORT NSFileManager *WQMCopyingFileManager(void);

/// Copies the item at `sourcePath` to `stagePath` (which must not exist yet) and
/// verifies the copy before reporting success: the whole tree is compared entry
/// by entry — kind, regular-file size and symlink target — so a copy that
/// silently dropped or truncated something is a failure, not a landing.
/// Symlinks are copied as links, never followed. An item containing a special
/// file (socket, pipe, device node) cannot be copied faithfully and fails
/// before anything is written. On failure any partial stage copy is removed
/// and the source is untouched; *errorOut, when given, carries the errno.
FOUNDATION_EXPORT BOOL WQMCopyItemVerified(NSString *sourcePath, NSString *stagePath,
                                           int *_Nullable errorOut);

/// Removes the item at `path`: a symlink is unlinked itself, never followed;
/// a folder goes with everything inside it. YES only when the path is gone
/// afterwards (already gone counts as removed).
FOUNDATION_EXPORT BOOL WQMRemoveItemAtPath(NSString *path);

/// Deletes the item at `path` for good: a symlink is unlinked itself, never
/// followed; a folder goes with everything inside it, borrowing each
/// folder's sandbox grant on the way down. Already gone counts as deleted.
/// On failure *errorOut, when given, carries the errno.
FOUNDATION_EXPORT BOOL WQMDeleteItemAtPath(NSString *path, int *_Nullable errorOut);

/// `path` as the bytes the file system is given, every name exactly as the string holds it.
///
/// -fileSystemRepresentation rewrites composed characters (é, 한, が) as a base character
/// followed by combining marks. APFS finds an entry under either spelling but stores the
/// one it was given, so an entry created through -fileSystemRepresentation gets a name of
/// other bytes than the original it stands for. A backup's content signature covers names:
/// it then no longer matches, and a listing of the copy no longer names what a listing of
/// the source names.
///
/// Use this wherever an entry is created, or renamed into place, under a name that came
/// from a directory listing or from a backup's file table. Looking an existing entry up
/// works with either.
static inline const char *WQMExactPath(NSString *path)
{
    return path.UTF8String ?: path.fileSystemRepresentation;
}

NS_ASSUME_NONNULL_END
