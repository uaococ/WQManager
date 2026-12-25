#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMDisclaimerSectionKind) {
    /// The one thing every user must take away. Shown first, emphasized.
    WQMDisclaimerSectionKindWarning = 0,
    /// What the user has to do.
    WQMDisclaimerSectionKindUserDuty,
    /// What WQManager cannot do.
    WQMDisclaimerSectionKindLimitation,
    /// Closing statement.
    WQMDisclaimerSectionKindNote,
};

/// One block of the disclaimer. Item text may mark key phrases with **double
/// asterisks**; the consent screen renders them bold, plain text drops them.
@interface WQMDisclaimerSection : NSObject
@property (nonatomic, readonly) WQMDisclaimerSectionKind kind;
@property (nonatomic, copy, readonly, nullable) NSString *title;
@property (nonatomic, copy, readonly) NSArray<NSString *> *items;
@end

/// The color family of a point's symbol; the consent screen maps it to a system color.
typedef NS_ENUM(NSInteger, WQMDisclaimerPointTone) {
    WQMDisclaimerPointToneRed = 0,
    WQMDisclaimerPointToneOrange,
    WQMDisclaimerPointToneBlue,
    WQMDisclaimerPointToneIndigo,
    WQMDisclaimerPointToneGreen,
    WQMDisclaimerPointToneTeal,
    WQMDisclaimerPointTonePurple,
};

/// One key point of the disclaimer, written to be scanned on the consent
/// screen: a short title and one sentence. The full wording stays in
/// disclaimerSections.
@interface WQMDisclaimerPoint : NSObject
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *detail;
/// An SF Symbols name.
@property (nonatomic, copy, readonly) NSString *symbolName;
@property (nonatomic, readonly) WQMDisclaimerPointTone tone;
@end

@interface WQMConsentStore : NSObject

+ (NSString *)currentDisclaimerVersion;
/// The date the current text took effect, as shown to the user (yyyy-MM-dd).
+ (NSString *)currentDisclaimerDate;
/// The disclaimer in the current language, in reading order.
+ (NSArray<WQMDisclaimerSection *> *)disclaimerSections;
/// The key points shown on the consent screen, in the current language.
/// Together with disclaimerFootnote they cover every item of disclaimerSections.
+ (NSArray<WQMDisclaimerPoint *> *)disclaimerPoints;
/// Small print under the key points: the scope limit and the non-affiliation note.
+ (NSString *)disclaimerFootnote;
/// Plain-text rendering of disclaimerSections, without emphasis markers.
+ (BOOL)hasAcceptedCurrentDisclaimer;
/// YES when the user accepted an older version: the text changed since.
+ (BOOL)acceptedOlderDisclaimer;
+ (void)acceptCurrentDisclaimer;

@end

NS_ASSUME_NONNULL_END
