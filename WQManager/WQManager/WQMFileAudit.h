#import <Foundation/Foundation.h>
#import "WQMFileCatalog.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMFileCategory) {
    WQMFileCategoryAll = 0,
    WQMFileCategoryIPA,
    WQMFileCategoryImage,
    WQMFileCategoryVideo,
    WQMFileCategoryAudio,
    WQMFileCategoryDocument,
    WQMFileCategoryArchive,
    WQMFileCategoryOther,
};

typedef NS_ENUM(NSInteger, WQMFileSortOrder) {
    WQMFileSortOrderPath = 0,
    WQMFileSortOrderSizeDescending,
    WQMFileSortOrderNewest,
};

@interface WQMAuditFile : NSObject

@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *containerPath;
/// Set only for a file in a shared (App Group) container: that container's
/// group identifier. `bundleIdentifier` then names the owning app when one
/// is known, and the group identifier itself when none is.
@property (nonatomic, copy, nullable) NSString *groupIdentifier;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic, strong) NSDate *modifiedAt;
@property (nonatomic, strong) WQMFileEntry *entry;

@property (nonatomic, readonly) NSString *absolutePath;
@property (nonatomic, readonly) WQMFileCategory category;

@end

@interface WQMFileAudit : NSObject

+ (WQMFileCategory)categoryForPath:(NSString *)path;
+ (BOOL)isUserDataRelativePath:(NSString *)relativePath;
+ (NSArray<WQMAuditFile *> *)filesFromCatalog:(WQMFileCatalog *)catalog
                                     appName:(NSString *)appName
                            bundleIdentifier:(NSString *)bundleIdentifier
                               containerPath:(NSString *)containerPath
                                includeCaches:(BOOL)includeCaches;



/// Case- and diacritic-insensitive match over the app name and relative path.
/// Every whitespace-separated token must appear somewhere in that combined text,
/// so "photo documents" matches "Documents/photo.jpg".
+ (BOOL)file:(WQMAuditFile *)file matchesQuery:(nullable NSString *)query;

/// Filters, sorts and caps a flat list for the global file search. `limit` of 0
/// returns every match. `WQMFileCategoryAll` and a zero `minimumBytes` disable
/// the corresponding filter.
+ (NSArray<WQMAuditFile *> *)searchFiles:(NSArray<WQMAuditFile *> *)files
                                   query:(nullable NSString *)query
                                category:(WQMFileCategory)category
                            minimumBytes:(unsigned long long)minimumBytes
                                    sort:(WQMFileSortOrder)sort
                                   limit:(NSUInteger)limit;

@end

NS_ASSUME_NONNULL_END
