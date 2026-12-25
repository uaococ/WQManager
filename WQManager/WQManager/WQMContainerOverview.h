//
//  WQMContainerOverview.h
//  WQManager
//
//  Read-only model for shared (App Group) and extension containers.
//
//  What this model is allowed to claim:
//
//  1. Container identity. The identifier a container reports (a group id, an app
//     bundle id, an extension bundle id) comes from the container's own metadata
//     or from a LaunchServices record. That is evidence, not a guess, but it only
//     describes the container - never who else uses it.
//
//  2. Extension -> host app. An extension bundle id begins with its host bundle
//     id and both containers are installed. Only the longest matching host id
//     counts, so "com.a.b" and "com.a.b.widget" are never confused.
//
//  3. App -> shared group. There is no readable source on a non-jailbroken
//     device: another app's signed entitlements cannot be read, and a group
//     container only reports its own group id. Unless an authoritative
//     membership table names both sides, the owner stays unknown. A
//     "group.<bundle id>" name is recorded as a suspicion, never as ownership,
//     and suspected bytes are never attributed to an app.
//
//  Duplicate observations (the same container seen through LaunchServices and
//  through the container query) collapse to one entry, so sizes are not counted
//  twice. Two different identifiers on one path, or one identifier on two paths,
//  are surfaced instead of silently merged.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Owner bundle id for a well-known shared-container identifier whose name
/// the exact "group.<bundle id>" rule cannot resolve, or nil. Shared by the
/// containers page and global search so both name the same owner.
NSString *_Nullable WQMContainerMappedOwner(NSString *_Nullable identifier);

/// The one name-inference rule both the containers page and global search
/// use, so a group is never named for one app in one place and another (or
/// nobody) in the other: the mapping table first (it wins even when that
/// app is not installed, so a service-named group is not re-attributed to
/// whichever installed bundle id happens to prefix it), then
/// "group.<bundle id>" possibly with more after it, the longest matching
/// known bundle id winning. Nil when neither names an owner. This is a
/// suspicion from the name, never verified ownership.
NSString *_Nullable WQMContainerSuspectedOwner(NSString *_Nullable identifier,
                                               NSArray<NSString *> *_Nullable knownBundleIdentifiers);

typedef NS_ENUM(NSInteger, WQMContainerKind) {
    WQMContainerKindApplication = 0,
    WQMContainerKindExtension,
    WQMContainerKindSharedGroup,
};

typedef NS_ENUM(NSInteger, WQMContainerOwnership) {
    /// No readable source names an owner. The default, and the honest answer for
    /// most shared groups.
    WQMContainerOwnershipUnknown = 0,
    /// A name-only hint ("group.<bundle id>"). Never counted as an owner.
    WQMContainerOwnershipSuspected,
    /// Exactly one owner, from a source that names the container and the owner.
    WQMContainerOwnershipVerified,
    /// Two or more owners from such a source.
    WQMContainerOwnershipShared,
};

typedef NS_ENUM(NSInteger, WQMContainerEvidence) {
    WQMContainerEvidenceNone = 0,
    /// This build's own signed entitlement. Only ever true for the host app.
    WQMContainerEvidenceOwnEntitlement,
    /// Extension bundle id nested under an installed host app bundle id.
    WQMContainerEvidenceBundleHierarchy,
    /// An injected table that names both the group and its member apps.
    WQMContainerEvidenceMembershipRecord,
    /// Name convention only; recorded as a suspicion.
    WQMContainerEvidenceNameConvention,
};

typedef NS_ENUM(NSInteger, WQMContainerUnknownReason) {
    WQMContainerUnknownReasonNone = 0,
    /// No readable source maps apps to a shared group on this OS.
    WQMContainerUnknownReasonNoMembershipSource,
    /// An extension whose host app is not installed or not visible.
    WQMContainerUnknownReasonHostAppMissing,
    /// The container did not report an identifier.
    WQMContainerUnknownReasonIdentifierUnavailable,
    /// One path reported two different identifiers; merging would be a guess.
    WQMContainerUnknownReasonIdentityConflict,
};

/// One observation of a shared group container. Several observations of the same
/// path collapse into a single entry during the build.
@interface WQMContainerObservation : NSObject

@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *identifier;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL readable;
/// Container identity on disk; 0 when unknown. Used to dedupe the same container
/// reached through two paths (firmlinks, /var vs /private/var).
@property (nonatomic) unsigned long long device;
@property (nonatomic) unsigned long long inode;

+ (instancetype)observationWithPath:(NSString *)path
                         identifier:(nullable NSString *)identifier
                          sizeBytes:(unsigned long long)sizeBytes
                          sizeKnown:(BOOL)sizeKnown
                           readable:(BOOL)readable
                             device:(unsigned long long)device
                              inode:(unsigned long long)inode;

@end

@interface WQMContainerEntry : NSObject

@property (nonatomic, readonly) WQMContainerKind kind;
@property (nonatomic, readonly, nullable) NSString *identifier;
@property (nonatomic, readonly) NSString *path;
@property (nonatomic, readonly) NSString *canonicalPath;
@property (nonatomic, readonly) unsigned long long sizeBytes;
@property (nonatomic, readonly) BOOL sizeKnown;
@property (nonatomic, readonly) BOOL readable;
/// Whether this build actually tried to read the container. A container that was
/// only discovered (an extension, for instance) is not "unreadable" until it has
/// been probed.
@property (nonatomic, readonly) BOOL probed;
@property (nonatomic, readonly) WQMContainerOwnership ownership;
@property (nonatomic, readonly) WQMContainerEvidence evidence;
/// Bundle ids the evidence names. Empty unless ownership is suspected or better.
@property (nonatomic, readonly) NSArray<NSString *> *owners;
@property (nonatomic, readonly) WQMContainerUnknownReason unknownReason;
/// One path carried two identifiers.
@property (nonatomic, readonly) BOOL identityConflict;
/// The same identifier was seen at more than one path.
@property (nonatomic, readonly) BOOL duplicateIdentifier;
/// How many distinct containers reported this identifier (1 when unique).
@property (nonatomic, readonly) NSUInteger duplicateContainerCount;
@property (nonatomic, readonly) NSUInteger pathCount;
/// The container belongs to this build (own app or own declared group).
@property (nonatomic, readonly) BOOL ownBuild;
/// Observations that collapsed into this entry.
@property (nonatomic, readonly) NSUInteger observationCount;

@end

@interface WQMContainerOverview : NSObject

@property (nonatomic, copy, readonly) NSArray<WQMContainerEntry *> *entries;
/// Inputs (containers or app records) dropped because their path or bundle id
/// could not be trusted. Never silently ignored.
@property (nonatomic, readonly) NSUInteger invalidObservationCount;
@property (nonatomic, readonly) NSUInteger unreadableCount;
@property (nonatomic, readonly) NSUInteger unknownSizeCount;

/// Plain-data snapshot of the last result, so the containers page can show
/// the previous list immediately and refresh behind it. Only display fields
/// are kept; a snapshot is never treated as a fresh measurement.
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
+ (nullable instancetype)overviewWithDictionary:(NSDictionary<NSString *, id> *)dictionary;

- (NSArray<WQMContainerEntry *> *)entriesOfKind:(WQMContainerKind)kind;
/// Bytes of every entry of this kind, each container counted once. Suspected and
/// unknown containers are included: the bytes exist regardless of ownership.
- (unsigned long long)knownBytesOfKind:(WQMContainerKind)kind;
- (nullable WQMContainerEntry *)entryForPath:(NSString *)path;

@end

@interface WQMContainerOverviewBuilder : NSObject

/// Installed app containers, bundle id -> container path.
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *applicationContainers;
/// Installed extension containers, extension bundle id -> container path.
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *extensionContainers;
/// Measurements for extension containers, matched by canonical path. An
/// extension without one stays "discovered but not measured".
@property (nonatomic, copy) NSArray<WQMContainerObservation *> *extensionObservations;
/// Every observation of a shared group container, duplicates allowed.
@property (nonatomic, copy) NSArray<WQMContainerObservation *> *sharedGroupContainers;
/// Group ids this build's own entitlement declares.
@property (nonatomic, copy) NSArray<NSString *> *ownGroupIdentifiers;
@property (nonatomic, copy, nullable) NSString *ownBundleIdentifier;
/// Authoritative membership records, group id -> member bundle ids. Empty unless
/// a future source can name both sides; the collector currently supplies none.
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<NSString *> *> *membershipRecords;

- (WQMContainerOverview *)build;

@end

NS_ASSUME_NONNULL_END
