//
//  WQMSafeTrashMover.h
//  WQManager
//
//  The one way the file browser and the container browser move items into the
//  recycle bin. Every move re-checks, right before it happens, that the target
//  app is closed, that the container is still the one the user chose, that the
//  path below it contains no links, and that the item is the one the user
//  confirmed. The move itself is a rename between two directories opened that
//  way; when the bin is on another volume than the item, it copies into the
//  bin session under a staging name, verifies the copy entry by entry, renames
//  it into place inside the session, and only then removes the original.
//

#import <Foundation/Foundation.h>
#include <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMSafeTrashOutcome) {
    WQMSafeTrashOutcomeMoved = 0,
    /// One of the container's apps was running.
    WQMSafeTrashOutcomeAppRunning,
    /// The container could not be opened or is no longer the same directory/identifier.
    WQMSafeTrashOutcomeContainerChanged,
    /// The item is not inside the container, or a folder on the way is a link.
    WQMSafeTrashOutcomeUnsafePath,
    /// The item is gone, was replaced, or changed after the user confirmed it.
    WQMSafeTrashOutcomeItemChanged,
    /// Keep last: the summary counts outcomes up to this one.
    WQMSafeTrashOutcomeFailed,
};

/// The container items leave, as it was when the user chose it.
@interface WQMSafeTrashContainer : NSObject

@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, readonly) dev_t device;
@property (nonatomic, readonly) ino_t inode;
/// Container-manager identifier the folder must still report. Nil skips that
/// check; callers with no such metadata pass nil.
@property (nonatomic, copy, readonly, nullable) NSString *identifier;
/// Apps that must not be running while items move out or back.
@property (nonatomic, copy, readonly) NSArray<NSString *> *runningBundleIdentifiers;

- (instancetype)initWithPath:(NSString *)path
                      device:(dev_t)device
                       inode:(ino_t)inode
                  identifier:(nullable NSString *)identifier
    runningBundleIdentifiers:(NSArray<NSString *> *)runningBundleIdentifiers NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Opens `path` without following links and records its identity now. Nil
/// when it cannot be opened. Asks for a sandbox grant first; never drops one.
+ (nullable instancetype)captureAtPath:(NSString *)path
                            identifier:(nullable NSString *)identifier
              runningBundleIdentifiers:(NSArray<NSString *> *)runningBundleIdentifiers;

@end

/// One item exactly as the user confirmed it.
@interface WQMSafeTrashItem : NSObject

@property (nonatomic, copy, readonly) NSString *originalPath;
@property (nonatomic, copy, readonly) NSString *displayName;
/// Unique name inside the bin session ("item-N").
@property (nonatomic, copy, readonly) NSString *storedName;
@property (nonatomic) unsigned long long bytes;
/// NO when the item could not be read at confirmation time; it never moves.
@property (nonatomic, readonly) BOOL captured;
@property (nonatomic, readonly) BOOL directory;

/// The manifest row for WQMTrashStore, carrying the container's identity so a
/// restore can verify it. Every field the bin needs is in it.
- (NSDictionary<NSString *, id> *)manifestEntryForContainer:(WQMSafeTrashContainer *)container;

@end

@interface WQMSafeTrashMover : NSObject

/// Records the identity of `names` inside `level`, walking down from the
/// container without following links. Stored names are item-0, item-1, ... in
/// order. Names that cannot be read come back with captured == NO.
+ (NSArray<WQMSafeTrashItem *> *)captureItemsNamed:(NSArray<NSString *> *)names
                                           inLevel:(NSString *)level
                                         container:(WQMSafeTrashContainer *)container;

/// Moves each item into `sessionPath` under its stored name and returns one
/// WQMSafeTrashOutcome per item, in order. Blocking: call it off the main thread.
/// An app seen running stops every move; an unknown run state counts as closed.
+ (NSArray<NSNumber *> *)moveItems:(NSArray<WQMSafeTrashItem *> *)items
                     fromContainer:(WQMSafeTrashContainer *)container
                       intoSession:(NSString *)sessionPath;
/// One localized line per kind of failure, with its count. Nil when all moved.
+ (nullable NSString *)failureSummaryForOutcomes:(NSArray<NSNumber *> *)outcomes;

@end

NS_ASSUME_NONNULL_END
