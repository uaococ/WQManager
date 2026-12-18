//
//  WQMContainerOverview.m
//  WQManager
//

#import "WQMContainerOverview.h"
#import "WQAccessSafety.h"

#pragma mark - Path identity

/// Only Apple's documented /var alias is rewritten, matching WQAccess, so a path
/// seen through LaunchServices and through the container query compares equal.
/// ".." is rejected rather than resolved: resolving it would let two different
/// containers claim the same identity.
static NSString *_Nullable WQMContainerCanonicalPath(NSString *path)
{
    if (![path isKindOfClass:NSString.class] || path.length == 0) return nil;
    if (![path hasPrefix:@"/"]) return nil;
    if ([path rangeOfString:@"\0"].location != NSNotFound) return nil;
    NSString *trimmed = path;
    while (trimmed.length > 1 && [trimmed hasSuffix:@"/"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    NSUInteger components = 0;
    for (NSString *part in [trimmed componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
        if (part.length) components++;
    }
    // A container always lives below the filesystem root; "/" cannot be one.
    if (components < 2) return nil;
    return WQCanonicalVarPath(trimmed);
}

static BOOL WQMBundleIDLooksValid(NSString *bundleID)
{
    if (![bundleID isKindOfClass:NSString.class] || bundleID.length == 0) return NO;
    if ([bundleID rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    return [bundleID rangeOfString:@"."].location != NSNotFound;
}

/// Bundle ids are hierarchical: an extension id starts with its host id plus a
/// dot. The separator matters - "com.a.bc" is not nested in "com.a.b".
static BOOL WQMBundleIDIsNestedIn(NSString *candidate, NSString *parent)
{
    if (candidate.length <= parent.length + 1) return NO;
    if (![candidate hasPrefix:parent]) return NO;
    return [candidate characterAtIndex:parent.length] == '.';
}

/// Well-known group identifiers whose owner the exact
/// "group.<bundle id>" rule cannot name: the group is shared by a
/// family, or named for a service rather than the app. Mapped groups
/// count as name-inferred, like the exact rule's matches.
NSString *WQMContainerMappedOwner(NSString *identifier)
{
    static NSDictionary<NSString *, NSString *> *owners;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        owners = @{
            @"group.com.apple.FileProvider.LocalStorage": @"com.apple.DocumentsApp",
            @"group.com.apple.FileProvider.DomainCaching": @"com.apple.DocumentsApp",
            @"group.com.apple.DocumentManager": @"com.apple.DocumentsApp",
            @"group.com.apple.safari": @"com.apple.mobilesafari",
            @"group.com.google.common": @"com.google.common",
            @"group.com.apple.notes": @"com.apple.mobilenotes",
            @"group.com.apple.notes.import": @"com.apple.mobilenotes",
            @"group.com.apple.mail": @"com.apple.mobilemail",
            @"group.com.apple.tips": @"com.apple.tips",
            @"group.com.apple.tipsnext": @"com.apple.tips",
            @"group.com.apple.iBooks": @"com.apple.iBooks",
            @"group.com.apple.mobileslideshow": @"com.apple.mobileslideshow",
            @"group.com.apple.mobileslideshow.PhotosFileProvider": @"com.apple.mobileslideshow",
            @"group.com.ss.iphone.ugc.Aweme.extension": @"com.ss.iphone.ugc.Aweme",
            @"group.ph.telegra.Telegraph": @"ph.telegra.Telegraph",
            @"group.com.apple.intelligenceflow": @"com.apple.intelligenceflow",
            @"group.com.apple.amsondevicestoraged": @"com.apple.amsondevicestoraged",
            @"group.com.apple.feedbacklogger": @"com.apple.feedbacklogger",
            @"group.com.apple.CoreSpeech": @"com.apple.CoreSpeech",
            @"group.com.apple.PegasusConfiguration": @"com.apple.PegasusConfiguration",
            @"group.com.apple.accessibility.voicebanking": @"com.apple.accessibility.voicebanking",
            @"group.com.apple.servicesintelligenced": @"com.apple.servicesintelligenced",
            @"group.com.alipay.wallet": @"com.alipay.iphoneclient",
            @"group.com.apple.storekit": @"com.apple.AppStore",
            @"group.com.apple.feedback": @"com.apple.feedback",
            @"group.com.apple.news": @"com.apple.news",
            @"group.com.apple.GenerativePlayground": @"com.apple.Image-Playground",
            @"group.com.apple.VoiceMemos.shared": @"com.apple.VoiceMemos",
            @"group.com.apple.tv.sharedcontainer": @"com.apple.tv",
            @"group.com.apple.gamecenter": @"com.apple.gamecenter",
            @"group.com.autonavi.amap.watch": @"com.autonavi.amap",
            @"group.com.apple.mlhost": @"com.apple.mlhost",
            @"group.com.apple.wifi.logs": @"com.apple.wifi.logs",
            @"group.com.apple.photolibraryd.private": @"com.apple.mobileslideshow",
            @"group.com.apple.sharingd": @"com.apple.sharingd",
            @"group.com.apple.sports": @"com.apple.sports",
            @"group.com.soda.music.widget": @"com.soda.music",
            @"group.com.soda.music.groups": @"com.soda.music",
            @"group.is.workflow.my.app": @"com.apple.shortcuts",
            @"group.is.workflow.shortcuts": @"com.apple.shortcuts",
            @"group.tvappservices.container": @"com.apple.tv",
            @"group.com.apple.fskit.settings": @"com.apple.fskit.settings",
            @"group.com.apple.icloud.findmydevice.magsafe": @"com.apple.findmy",
            @"group.com.apple.icloud.findmydevice.followup": @"com.apple.findmy",
            @"group.com.apple.icloud.findmydevice.shared-configuration": @"com.apple.findmy",
            @"group.com.apple.icloud.fm": @"com.apple.findmy",
            @"group.com.apple.BrowserKit": @"com.apple.mobilesafari",
            @"group.com.apple.siri.ASR.shared": @"com.apple.siri",
            @"group.com.apple.siri.userfeedbacklearning": @"com.apple.siri",
            @"group.com.apple.siri.GMSSELFIngestor": @"com.apple.siri",
            @"group.com.apple.siri.referenceResolution": @"com.apple.siri",
            @"group.com.apple.siri.sirisuggestions": @"com.apple.siri",
            @"group.com.apple.SiriTTS": @"com.apple.siri",
            @"group.com.apple.private.translation": @"com.apple.Translate",
            @"group.com.apple.contacts.private-access": @"com.apple.MobileAddressBook",
            @"group.com.google.gsuite": @"com.google.common",
            @"group.com.apple.rapportd": @"com.apple.rapportd",
            @"group.com.apple.stocks": @"com.apple.stocks",
            @"group.com.apple.poirot.MessagesAnalyticsWorker": @"com.apple.MobileSMS",
            @"group.com.apple.suggestions.mail-intelligence": @"com.apple.mobilemail",
            @"group.com.apple.VisualIntelligenceCameraAnalytics": @"com.apple.VisualIntelligenceCamera",
            @"group.com.apple.Photos.PhotosFileProvider": @"com.apple.mobileslideshow",
            @"group.com.apple.ScreenContinuityServices": @"com.apple.ScreenContinuityServices",
            @"group.com.apple.weather.internal": @"com.apple.weather",
            @"systemgroup.com.apple.accessorysetupkit": @"com.apple.accessorysetupkit",
            @"group.com.apple.dockKit.SecureTracking": @"com.apple.dockKit",
            @"group.com.apple.heartratecoordinatord": @"com.apple.Health",
            @"group.com.apple.replicatord": @"com.apple.replicatord",
            @"group.com.apple.seeding": @"com.apple.seeding",
            @"243LU875E5.groups.com.apple.podcasts": @"com.apple.podcasts",
            @"group.com.apple.hashtagImages": @"com.apple.hashtagImages",
            @"group.com.apple.ip.redirects": @"com.apple.mobilesafari",
            @"group.com.apple.ScreenTime": @"com.apple.ScreenTime",
            @"group.com.apple.lighthouse.quartz": @"com.apple.lighthouse.quartz",
            @"group.homedevicesetup.diagnostics": @"com.apple.Home",
            @"group.com.apple.callintelligence": @"com.apple.mobilephone",
            @"group.com.apple.ManagedSettings": @"com.apple.ManagedSettings",
            @"group.com.apple.calendar": @"com.apple.mobilecal",
            @"group.com.apple.uiunderstanding": @"com.apple.uiunderstanding",
            @"group.com.apple.Health": @"com.apple.Health",
            @"group.com.apple.pommes": @"com.apple.pommes",
            @"group.com.apple.filesystems": @"com.apple.filesystems",
            @"group.com.apple.iCloudDrive": @"com.apple.DocumentsApp",
            @"group.com.apple.energykit": @"com.apple.energykit",
            @"group.com.apple.FaceTime": @"com.apple.facetime",
            @"group.com.apple.Fitness": @"com.apple.Fitness",
            @"group.com.apple.people": @"com.apple.MobileAddressBook",
            @"group.com.apple.Music": @"com.apple.Music",
            @"com.apple.Home.group": @"com.apple.Home",
            @"com.apple.SonicKit": @"com.apple.SonicKit",
            @"com.apple.bird": @"com.apple.DocumentsApp",
            @"com.apple.icloudwebd": @"com.apple.DocumentsApp",
            @"com.apple.CoreODI": @"com.apple.CoreODI",
            @"com.apple.MailPersonaStorage": @"com.apple.mobilemail",
            @"com.apple.MusicUI.engagement": @"com.apple.Music",
            @"com.apple.PreviewLegacySignaturesConversion": @"com.apple.PreviewLegacySignaturesConversion",
            @"com.apple.siri.ODDExperimentationExtension": @"com.apple.siri",
            @"com.apple.siri.ODDIPoirotMetricsExtension": @"com.apple.siri",
            @"com.apple.poirot.SearchAnalyticsWorker": @"com.apple.MobileSMS",
            @"com.apple.poirot.poirot_tool": @"com.apple.MobileSMS",
        };
    });
    return owners[identifier];
}

NSString *WQMContainerSuspectedOwner(NSString *identifier,
                                     NSArray<NSString *> *knownBundleIdentifiers)
{
    NSString *mappedOwner = WQMContainerMappedOwner(identifier);
    if (mappedOwner.length) return mappedOwner;
    if (![identifier hasPrefix:@"group."]) return nil;
    NSString *remainder = [identifier substringFromIndex:@"group.".length];
    NSString *owner = nil;
    for (NSString *bundle in knownBundleIdentifiers) {
        if (!bundle.length) continue;
        if (![remainder isEqualToString:bundle] &&
            ![remainder hasPrefix:[bundle stringByAppendingString:@"."]]) continue;
        if (!owner || bundle.length > owner.length) owner = bundle;
    }
    return owner;
}

#pragma mark - Observation

@implementation WQMContainerObservation

+ (instancetype)observationWithPath:(NSString *)path
                         identifier:(NSString *)identifier
                          sizeBytes:(unsigned long long)sizeBytes
                          sizeKnown:(BOOL)sizeKnown
                           readable:(BOOL)readable
                             device:(unsigned long long)device
                              inode:(unsigned long long)inode
{
    WQMContainerObservation *observation = [self new];
    observation->_path = [path copy];
    observation->_identifier = [identifier copy];
    observation->_sizeBytes = sizeBytes;
    observation->_sizeKnown = sizeKnown;
    observation->_readable = readable;
    observation->_device = device;
    observation->_inode = inode;
    return observation;
}

@end

#pragma mark - Entry

@interface WQMContainerEntry ()
@property (nonatomic) WQMContainerKind kind;
@property (nonatomic, copy, nullable) NSString *identifier;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *canonicalPath;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL readable;
@property (nonatomic) BOOL probed;
@property (nonatomic) WQMContainerOwnership ownership;
@property (nonatomic) WQMContainerEvidence evidence;
@property (nonatomic, copy) NSArray<NSString *> *owners;
@property (nonatomic) WQMContainerUnknownReason unknownReason;
@property (nonatomic) BOOL identityConflict;
@property (nonatomic) BOOL duplicateIdentifier;
@property (nonatomic) NSUInteger duplicateContainerCount;
@property (nonatomic) NSUInteger pathCount;
@property (nonatomic) BOOL ownBuild;
@property (nonatomic) NSUInteger observationCount;
@end

@implementation WQMContainerEntry

- (instancetype)init
{
    if ((self = [super init])) {
        _owners = @[];
        _pathCount = 1;
        _duplicateContainerCount = 1;
    }
    return self;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@ %@ %@ %llu%s>",
            NSStringFromClass(self.class), self.identifier ?: @"(nil)", self.path,
            self.sizeBytes, self.sizeKnown ? "" : "?"];
}

@end

#pragma mark - Overview

@interface WQMContainerOverview ()
@property (nonatomic, copy) NSArray<WQMContainerEntry *> *entries;
@property (nonatomic) NSUInteger invalidObservationCount;
@property (nonatomic) NSUInteger unreadableCount;
@property (nonatomic) NSUInteger unknownSizeCount;
@end

/// Snapshot dictionaries are untrusted plist data: only NSNumber may
/// answer numeric questions, and enum fields outside their known range
/// fall back to the zero case instead of inventing a state.
static NSNumber *WQMOverviewNumber(id value)
{
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static NSInteger WQMOverviewEnum(id value, NSInteger maximum)
{
    NSInteger raw = WQMOverviewNumber(value).integerValue;
    return raw >= 0 && raw <= maximum ? raw : 0;
}

@implementation WQMContainerOverview

- (instancetype)init
{
    if ((self = [super init])) {
        _entries = @[];
    }
    return self;
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation
{
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray array];
    for (WQMContainerEntry *entry in self.entries) {
        [entries addObject:@{
            @"kind": @(entry.kind),
            @"identifier": entry.identifier ?: [NSNull null],
            @"path": entry.path ?: @"",
            @"canonicalPath": entry.canonicalPath ?: @"",
            @"sizeBytes": @(entry.sizeBytes),
            @"sizeKnown": @(entry.sizeKnown),
            @"readable": @(entry.readable),
            @"probed": @(entry.probed),
            @"ownership": @(entry.ownership),
            @"evidence": @(entry.evidence),
            @"owners": entry.owners ?: @[],
            @"unknownReason": @(entry.unknownReason),
            @"identityConflict": @(entry.identityConflict),
            @"duplicateIdentifier": @(entry.duplicateIdentifier),
            @"duplicateContainerCount": @(entry.duplicateContainerCount),
            @"pathCount": @(entry.pathCount),
            @"ownBuild": @(entry.ownBuild),
            @"observationCount": @(entry.observationCount),
        }];
    }
    return @{@"entries": entries,
             @"invalidObservationCount": @(self.invalidObservationCount),
             @"unreadableCount": @(self.unreadableCount),
             @"unknownSizeCount": @(self.unknownSizeCount)};
}

+ (instancetype)overviewWithDictionary:(NSDictionary<NSString *, id> *)dictionary
{
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSArray *rawEntries = dictionary[@"entries"];
    if (![rawEntries isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<WQMContainerEntry *> *entries = [NSMutableArray array];
    for (id raw in rawEntries) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        NSString *path = raw[@"path"];
        if (![path isKindOfClass:NSString.class] || !path.length) continue;
        WQMContainerEntry *entry = [WQMContainerEntry new];
        entry.kind = (WQMContainerKind)WQMOverviewEnum(raw[@"kind"],
                                                       WQMContainerKindSharedGroup);
        entry.identifier = [raw[@"identifier"] isKindOfClass:NSString.class]
            ? raw[@"identifier"] : nil;
        entry.path = path;
        entry.canonicalPath = [raw[@"canonicalPath"] isKindOfClass:NSString.class]
            && [raw[@"canonicalPath"] length] ? raw[@"canonicalPath"] : path;
        entry.sizeBytes = WQMOverviewNumber(raw[@"sizeBytes"]).unsignedLongLongValue;
        entry.sizeKnown = WQMOverviewNumber(raw[@"sizeKnown"]).boolValue;
        entry.readable = WQMOverviewNumber(raw[@"readable"]).boolValue;
        entry.probed = WQMOverviewNumber(raw[@"probed"]).boolValue;
        entry.ownership = (WQMContainerOwnership)WQMOverviewEnum(
            raw[@"ownership"], WQMContainerOwnershipShared);
        entry.evidence = (WQMContainerEvidence)WQMOverviewEnum(
            raw[@"evidence"], WQMContainerEvidenceNameConvention);
        NSMutableArray<NSString *> *owners = [NSMutableArray new];
        if ([raw[@"owners"] isKindOfClass:NSArray.class]) {
            for (id owner in raw[@"owners"]) {
                if ([owner isKindOfClass:NSString.class] && [owner length]) {
                    [owners addObject:owner];
                }
            }
        }
        entry.owners = owners;
        entry.unknownReason = (WQMContainerUnknownReason)WQMOverviewEnum(
            raw[@"unknownReason"], WQMContainerUnknownReasonIdentityConflict);
        entry.identityConflict = WQMOverviewNumber(raw[@"identityConflict"]).boolValue;
        entry.duplicateIdentifier = WQMOverviewNumber(raw[@"duplicateIdentifier"]).boolValue;
        entry.duplicateContainerCount =
            WQMOverviewNumber(raw[@"duplicateContainerCount"]).unsignedIntegerValue ?: 1;
        entry.pathCount = WQMOverviewNumber(raw[@"pathCount"]).unsignedIntegerValue ?: 1;
        entry.ownBuild = WQMOverviewNumber(raw[@"ownBuild"]).boolValue;
        entry.observationCount =
            WQMOverviewNumber(raw[@"observationCount"]).unsignedIntegerValue;
        [entries addObject:entry];
    }
    if (!entries.count) return nil;
    WQMContainerOverview *overview = [self new];
    overview.entries = entries;
    overview.invalidObservationCount =
        WQMOverviewNumber(dictionary[@"invalidObservationCount"]).unsignedIntegerValue;
    overview.unreadableCount =
        WQMOverviewNumber(dictionary[@"unreadableCount"]).unsignedIntegerValue;
    overview.unknownSizeCount =
        WQMOverviewNumber(dictionary[@"unknownSizeCount"]).unsignedIntegerValue;
    return overview;
}

- (NSArray<WQMContainerEntry *> *)entriesOfKind:(WQMContainerKind)kind
{
    return [self.entries filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMContainerEntry *entry, NSDictionary *bindings) {
            return entry.kind == kind;
        }]];
}

- (unsigned long long)knownBytesOfKind:(WQMContainerKind)kind
{
    unsigned long long total = 0;
    for (WQMContainerEntry *entry in self.entries) {
        if (entry.kind != kind || !entry.sizeKnown) continue;
        total += entry.sizeBytes;
    }
    return total;
}

- (WQMContainerEntry *)entryForPath:(NSString *)path
{
    NSString *canonical = WQMContainerCanonicalPath(path);
    if (!canonical) return nil;
    for (WQMContainerEntry *entry in self.entries) {
        if ([entry.canonicalPath isEqualToString:canonical]) return entry;
    }
    return nil;
}

@end

#pragma mark - Accumulator

/// One physical container while the builder is still merging observations.
@interface WQMContainerAccumulator : NSObject
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *paths;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *identifiers;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL readable;
@property (nonatomic) unsigned long long device;
@property (nonatomic) unsigned long long inode;
@property (nonatomic) NSUInteger observationCount;
/// YES once at least one observation was actually opened (size or listing).
@property (nonatomic) BOOL probed;
@end

@implementation WQMContainerAccumulator
- (instancetype)init
{
    if ((self = [super init])) {
        _paths = [NSMutableOrderedSet orderedSet];
        _identifiers = [NSMutableOrderedSet orderedSet];
    }
    return self;
}
@end

#pragma mark - Builder

@implementation WQMContainerOverviewBuilder

- (instancetype)init
{
    if ((self = [super init])) {
        _applicationContainers = @{};
        _extensionContainers = @{};
        _sharedGroupContainers = @[];
        _extensionObservations = @[];
        _ownGroupIdentifiers = @[];
        _membershipRecords = @{};
    }
    return self;
}

- (WQMContainerOverview *)build
{
    WQMContainerOverview *overview = [WQMContainerOverview new];
    NSMutableArray<WQMContainerEntry *> *entries = [NSMutableArray array];
    __block NSUInteger invalid = 0;

    NSMutableDictionary<NSString *, NSString *> *appsByCanonicalPath = [NSMutableDictionary dictionary];
    [self.applicationContainers enumerateKeysAndObjectsUsingBlock:
        ^(NSString *bundleID, NSString *path, BOOL *stop) {
            if (!WQMBundleIDLooksValid(bundleID)) { invalid++; return; }
            NSString *canonical = WQMContainerCanonicalPath(path);
            if (!canonical) { invalid++; return; }
            appsByCanonicalPath[canonical] = bundleID;
        }];

    NSMutableDictionary<NSString *, NSMutableArray<WQMContainerObservation *> *> *byPath =
        [NSMutableDictionary dictionary];
    for (WQMContainerObservation *observation in self.sharedGroupContainers) {
        NSString *canonical = WQMContainerCanonicalPath(observation.path);
        if (!canonical) { invalid++; continue; }
        NSMutableArray *list = byPath[canonical];
        if (!list) { list = [NSMutableArray array]; byPath[canonical] = list; }
        [list addObject:observation];
    }

    // 1. Collapse repeated observations of the same path, then merge paths that
    //    resolve to the same container identity (firmlinks, /var aliases).
    NSMutableArray<WQMContainerAccumulator *> *accumulators = [NSMutableArray array];
    NSMutableDictionary<NSString *, WQMContainerAccumulator *> *byIdentity = [NSMutableDictionary dictionary];
    for (NSString *canonical in [byPath.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        WQMContainerAccumulator *accumulator = [WQMContainerAccumulator new];
        for (WQMContainerObservation *observation in byPath[canonical]) {
            [accumulator.paths addObject:canonical];
            if (observation.identifier.length) [accumulator.identifiers addObject:observation.identifier];
            accumulator.observationCount += 1;
            if (observation.sizeBytes > accumulator.sizeBytes) {
                accumulator.sizeBytes = observation.sizeBytes;
            }
            accumulator.sizeKnown = accumulator.sizeKnown || observation.sizeKnown;
            accumulator.readable = accumulator.readable || observation.readable;
            accumulator.probed = accumulator.probed || observation.sizeKnown || observation.readable;
            if (!accumulator.device && observation.device) accumulator.device = observation.device;
            if (!accumulator.inode && observation.inode) accumulator.inode = observation.inode;
        }
        NSString *identity = (accumulator.device && accumulator.inode)
            ? [NSString stringWithFormat:@"%llu:%llu", accumulator.device, accumulator.inode] : nil;
        WQMContainerAccumulator *existing = identity ? byIdentity[identity] : nil;
        if (!existing) {
            [accumulators addObject:accumulator];
            if (identity) byIdentity[identity] = accumulator;
            continue;
        }
        for (NSString *path in accumulator.paths) [existing.paths addObject:path];
        for (NSString *identifier in accumulator.identifiers) [existing.identifiers addObject:identifier];
        existing.observationCount += accumulator.observationCount;
        if (accumulator.sizeBytes > existing.sizeBytes) {
            existing.sizeBytes = accumulator.sizeBytes;
        }
        existing.sizeKnown = existing.sizeKnown || accumulator.sizeKnown;
        existing.readable = existing.readable || accumulator.readable;
        existing.probed = existing.probed || accumulator.probed;
    }

    // Identifiers seen at more than one physical container. One id, two
    // containers is a real inconsistency and must not be summed as one.
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *pathsByIdentifier =
        [NSMutableDictionary dictionary];
    for (WQMContainerAccumulator *accumulator in accumulators) {
        NSString *identityKey = accumulator.paths.firstObject;
        for (NSString *identifier in accumulator.identifiers) {
            NSMutableSet *paths = pathsByIdentifier[identifier];
            if (!paths) { paths = [NSMutableSet set]; pathsByIdentifier[identifier] = paths; }
            [paths addObject:identityKey];
        }
    }

    // 2. Turn accumulators into entries with an ownership verdict.
    for (WQMContainerAccumulator *accumulator in accumulators) {
        WQMContainerEntry *entry = [WQMContainerEntry new];
        entry.kind = WQMContainerKindSharedGroup;
        entry.canonicalPath = accumulator.paths.firstObject ?: @"";
        entry.path = accumulator.paths.firstObject ?: @"";
        entry.pathCount = accumulator.paths.count;
        entry.observationCount = accumulator.observationCount;
        entry.sizeBytes = accumulator.sizeBytes;
        entry.sizeKnown = accumulator.sizeKnown;
        entry.readable = accumulator.readable;
        // A container nobody measured is "not measured", not "unreadable": the
        // two read very differently when a device has hundreds of groups.
        entry.probed = accumulator.probed;
        entry.identityConflict = accumulator.identifiers.count > 1;
        entry.identifier = accumulator.identifiers.firstObject;

        if (entry.identityConflict) {
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonIdentityConflict;
            entry.evidence = WQMContainerEvidenceNone;
        } else if (entry.identifier.length) {
            NSString *identifier = entry.identifier;
            NSUInteger containers = [pathsByIdentifier[identifier] count];
            entry.duplicateContainerCount = MAX(containers, (NSUInteger)1);
            entry.duplicateIdentifier = containers > 1;
            NSArray<NSString *> *members = self.membershipRecords[identifier];
            members = [members filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(NSString *member, NSDictionary *bindings) {
                    return WQMBundleIDLooksValid(member);
                }]];
            if (members.count) {
                entry.owners = members;
                entry.evidence = WQMContainerEvidenceMembershipRecord;
                entry.ownership = members.count == 1 ? WQMContainerOwnershipVerified
                                                     : WQMContainerOwnershipShared;
            } else if ([self.ownGroupIdentifiers containsObject:identifier] &&
                       WQMBundleIDLooksValid(self.ownBundleIdentifier)) {
                entry.owners = @[self.ownBundleIdentifier];
                entry.evidence = WQMContainerEvidenceOwnEntitlement;
                entry.ownership = WQMContainerOwnershipVerified;
                entry.ownBuild = YES;
            } else {
                // The same inference global search makes (mapping table,
                // then longest "group.<bundle id>" prefix): the name
                // agrees, but a name is not the system's statement of
                // membership. Record the hint, attribute nothing.
                NSString *suspectedOwner = WQMContainerSuspectedOwner(
                    identifier, self.applicationContainers.allKeys);
                if (suspectedOwner.length) {
                    entry.owners = @[suspectedOwner];
                    entry.evidence = WQMContainerEvidenceNameConvention;
                    entry.ownership = WQMContainerOwnershipSuspected;
                    entry.unknownReason = WQMContainerUnknownReasonNoMembershipSource;
                } else {
                    entry.evidence = WQMContainerEvidenceNone;
                    entry.ownership = WQMContainerOwnershipUnknown;
                    entry.unknownReason = WQMContainerUnknownReasonNoMembershipSource;
                }
            }
        } else {
            entry.evidence = WQMContainerEvidenceNone;
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonIdentifierUnavailable;
        }
        [entries addObject:entry];
    }

    // 3. Extensions. Host resolution uses the longest installed host id so a
    //    nested app id cannot be mistaken for its parent.
    NSArray<NSString *> *appIDs = [self.applicationContainers.allKeys
        sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            if (a.length != b.length) return a.length > b.length ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
    for (NSString *extensionID in [self.extensionContainers.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *path = self.extensionContainers[extensionID];
        NSString *canonical = WQMContainerCanonicalPath(path);
        if (!WQMBundleIDLooksValid(extensionID) || !canonical) { invalid++; continue; }
        WQMContainerEntry *entry = [WQMContainerEntry new];
        entry.kind = WQMContainerKindExtension;
        entry.identifier = extensionID;
        entry.path = canonical;
        entry.canonicalPath = canonical;
        entry.observationCount = 1;
        for (WQMContainerObservation *observation in self.extensionObservations) {
            if (![WQMContainerCanonicalPath(observation.path) isEqualToString:canonical]) continue;
            entry.probed = YES;
            entry.readable = observation.readable;
            entry.sizeBytes = observation.sizeBytes;
            entry.sizeKnown = observation.sizeKnown;
            break;
        }
        NSString *host = nil;
        for (NSString *appID in appIDs) {
            if (WQMBundleIDIsNestedIn(extensionID, appID)) { host = appID; break; }
        }
        if (host) {
            entry.owners = @[host];
            entry.evidence = WQMContainerEvidenceBundleHierarchy;
            entry.ownership = WQMContainerOwnershipVerified;
        } else {
            entry.evidence = WQMContainerEvidenceNone;
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonHostAppMissing;
        }
        if (WQMBundleIDLooksValid(self.ownBundleIdentifier) &&
            ([extensionID isEqualToString:self.ownBundleIdentifier] ||
             WQMBundleIDIsNestedIn(extensionID, self.ownBundleIdentifier))) {
            entry.ownBuild = YES;
        }
        [entries addObject:entry];
    }

    [entries sortUsingComparator:^NSComparisonResult(WQMContainerEntry *a, WQMContainerEntry *b) {
        if (a.kind != b.kind) return a.kind < b.kind ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeKnown != b.sizeKnown) return a.sizeKnown ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeKnown && a.sizeBytes != b.sizeBytes) {
            return a.sizeBytes > b.sizeBytes ? NSOrderedAscending : NSOrderedDescending;
        }
        NSComparisonResult byIdentifier = [a.identifier ?: @"" compare:b.identifier ?: @""];
        if (byIdentifier != NSOrderedSame) return byIdentifier;
        return [a.canonicalPath compare:b.canonicalPath];
    }];

    overview.entries = entries;
    overview.invalidObservationCount = invalid;
    NSUInteger unreadable = 0, unknownSize = 0;
    for (WQMContainerEntry *entry in entries) {
        if (!entry.probed) continue;
        if (!entry.readable) unreadable++;
        if (!entry.sizeKnown) unknownSize++;
    }
    overview.unreadableCount = unreadable;
    overview.unknownSizeCount = unknownSize;
    return overview;
}

@end
