//
//  WQLSRecordChoice.h
//  WQManager
//  GPL-3.0-or-later.
//
//  Choosing between LaunchServices bundle records that share a bundle id.
//
//  The store keeps records of earlier installs: installing a different app
//  under an id that was used before leaves both records behind. Taking the
//  first record met shows the earlier app's name forever, so records are
//  ranked by whether what they point at is still there: a bundle (.app) path
//  that exists beats a data container path that exists, which beats a record
//  whose paths are both gone. Between records of equal rank the first one
//  met wins, unless it carries no name and a later one does.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQLSRecordRank) {
    WQLSRecordRankGone = 0,
    WQLSRecordRankContainerExists = 1,
    WQLSRecordRankBundleExists = 2,
};

static inline WQLSRecordRank WQLSRecordRankFor(BOOL bundleExists, BOOL containerExists)
{
    if (bundleExists) return WQLSRecordRankBundleExists;
    if (containerExists) return WQLSRecordRankContainerExists;
    return WQLSRecordRankGone;
}

/// Whether a newly met record replaces the one chosen so far for its id.
static inline BOOL WQLSShouldTakeRecord(BOOL hasCurrent, WQLSRecordRank currentRank,
                                        WQLSRecordRank newRank,
                                        BOOL currentHasName, BOOL newHasName)
{
    if (!hasCurrent) return YES;
    if (newRank != currentRank) return newRank > currentRank;
    return !currentHasName && newHasName;
}

NS_ASSUME_NONNULL_END
