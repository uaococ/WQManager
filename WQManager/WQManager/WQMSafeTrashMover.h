//
//  WQMSafeTrashMover.h
//  WQManager
//
//  The one way the file browser and the container browser move items into the
//  recycle bin. Every move re-checks, right before it happens, that the target
//  app is closed, that the container is still the one the user chose, that the
//  path below it contains no links, and that the item is the one the user
//  confirmed. The move itself is a rename between two directories opened that
//  way; it never falls back to copy-and-delete.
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
    /// The bin is on another volume; nothing is copied instead.
    WQMSafeTrashOutcomeCrossDevice,
    /// Whether the container's apps are running could not be determined; nothing moves on a guess.
    WQMSafeTrashOutcomeAppStateUnknown,
    /// Keep last: the summary counts outcomes up to this one.
    WQMSafeTrashOutcomeFailed,
};

/// What is known about the apps that use a container.
typedef NS_ENUM(NSInteger, WQMSafeTrashAppsState) {
    /// Every one of them could be checked and none is running.
    WQMSafeTrashAppsClosed = 0,
    WQMSafeTrashAppsRunning,
    /// None was seen running, but at least one could not be checked.
    WQMSafeTrashAppsUnknown,
};

/// The container items leave, as it was when the user chose it.
@interface WQMSafeTrashContainer : NSObject

@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, readonly) dev_t device;
@property (nonatomic, readonly) ino_t inode;
/// Container-manager identifier the folder must still report. Nil skips that
/// check; only the Debug UI fixtures, which have no such metadata, pass nil.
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
+ (NSArray<NSNumber *> *)moveItems:(NSArray<WQMSafeTrashItem *> *)items
                     fromContainer:(WQMSafeTrashContainer *)container
                       intoSession:(NSString *)sessionPath;
/// `appsConfirmedClosed`: the user has said the apps that use the container are
/// closed (WQMAppClosedPrompt). It stands in for an answer the system would not
/// give; an app seen running still stops every move.
+ (NSArray<NSNumber *> *)moveItems:(NSArray<WQMSafeTrashItem *> *)items
                     fromContainer:(WQMSafeTrashContainer *)container
                       intoSession:(NSString *)sessionPath
               appsConfirmedClosed:(BOOL)appsConfirmedClosed;

/// Whether the container's apps are closed, running, or could not be checked,
/// right now. Items move only when they are known to be closed. A container
/// whose apps are not known at all (a shared group nobody claims) reads as
/// could-not-check: no app on the list is not the same as no app using it.
+ (WQMSafeTrashAppsState)containerAppsState:(WQMSafeTrashContainer *)container;
/// As above, with the user's word that the apps are closed counting as closed
/// where the system could not tell. Running still reads as running.
+ (WQMSafeTrashAppsState)containerAppsState:(WQMSafeTrashContainer *)container
                        appsConfirmedClosed:(BOOL)appsConfirmedClosed;

/// One localized line per kind of failure, with its count. Nil when all moved.
+ (nullable NSString *)failureSummaryForOutcomes:(NSArray<NSNumber *> *)outcomes;

@end

NS_ASSUME_NONNULL_END
