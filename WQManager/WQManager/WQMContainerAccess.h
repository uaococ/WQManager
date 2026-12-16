#import "WQMAppModel.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"

/// The Debug UI fixture: a synthetic container in our own tmp that stands in for
/// 社交. It has no container-manager identifier and needs no grant. Always NO in
/// Release builds.
static inline BOOL WQMAppContainerIsUIFixture(WQMAppModel *app)
{
#if DEBUG
    return [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        [app.bundleIdentifier isEqual:@"com.example.social"] &&
        [app.containerPath isEqual:[NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainerFixture"]];
#else
    (void)app;
    return NO;
#endif
}

/// Used by the read-only directory tools. The returned descriptor is owned by
/// the caller. Cached UI paths never substitute for a current identity check.
static inline int WQMOpenAppContainer(WQMAppModel *app)
{
    if (!app.accessAvailable || !app.identityKnown || !app.bundleIdentifier.length) return -1;
    BOOL fixture = WQMAppContainerIsUIFixture(app);
    if (!fixture && !wq_grant(app.containerPath)) return -1;
    int fd = WQOpenDirectoryNoLinks(app.containerPath);
    struct stat st;
    if (fd < 0) return -1;
    if (fstat(fd, &st) != 0 || st.st_dev != app.containerDevice || st.st_ino != app.containerInode ||
        (!fixture && ![wq_container_label(app.containerPath) isEqual:app.bundleIdentifier])) {
        close(fd); return -1;
    }
    return fd;
}

/// The same as WQMOpenAppContainer, but borrows the grant (wq_grant_acquire), so
/// no other work on the container can release it meanwhile. On success the
/// caller closes the descriptor and calls wq_grant_release(app.containerPath);
/// on failure nothing is left borrowed.
static inline int WQMBorrowAppContainer(WQMAppModel *app)
{
    if (!app.accessAvailable || !app.identityKnown || !app.bundleIdentifier.length) return -1;
    BOOL fixture = WQMAppContainerIsUIFixture(app);
    if (!fixture && !wq_grant_acquire(app.containerPath)) return -1;
    int fd = WQOpenDirectoryNoLinks(app.containerPath);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0 || st.st_dev != app.containerDevice || st.st_ino != app.containerInode ||
        (!fixture && ![wq_container_label(app.containerPath) isEqual:app.bundleIdentifier])) {
        if (fd >= 0) close(fd);
        if (!fixture) wq_grant_release(app.containerPath);
        return -1;
    }
    return fd;
}
