#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMBackupScope) {
    WQMBackupScopeQuick = 0,
    WQMBackupScopeFull,
    WQMBackupScopeCustom,
};

/// Raw values are stored in user defaults: only ever append.
typedef NS_ENUM(NSInteger, WQMAppSortOrder) {
    WQMAppSortOrderDefault = 0,
    /// A → Z.
    WQMAppSortOrderName,
    /// Largest first.
    WQMAppSortOrderSizeDescending,
    /// Z → A.
    WQMAppSortOrderNameDescending,
    /// Smallest first.
    WQMAppSortOrderSizeAscending,
};

@interface WQMAppModel : NSObject

@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *containerPath;
@property (nonatomic) unsigned long long dataSize;
@property (nonatomic) BOOL accessAvailable;
@property (nonatomic) BOOL identityKnown;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) dev_t containerDevice;
@property (nonatomic) ino_t containerInode;
/// WQManager's own container: shown in the list, but backup/restore/clear
/// on itself is blocked (the backup library lives inside its data).
@property (nonatomic, readonly) BOOL isSelf;
- (WQMAppModel *)snapshotCopy;
- (NSString *)formattedSize;
- (NSString *)statusText;

/// Lowercase pinyin initials of `displayName` so searching "sj" finds 社交.
/// Latin names keep their first letter ("Social" → "s").
@property (nonatomic, copy, readonly) NSString *searchInitials;

+ (NSString *)searchInitialsForName:(NSString *)name;

/// Returns `apps` unchanged for WQMAppSortOrderDefault so the scan order survives.
+ (NSArray<WQMAppModel *> *)apps:(NSArray<WQMAppModel *> *)apps sortedByOrder:(WQMAppSortOrder)order;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier
                             displayName:(NSString *)displayName
                           containerPath:(NSString *)containerPath
                                dataSize:(unsigned long long)dataSize NS_DESIGNATED_INITIALIZER;

@end

@interface WQMBackupScopeDescriptor : NSObject

@property (nonatomic, readonly) WQMBackupScope scope;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *detail;
@property (nonatomic, copy, readonly) NSArray<NSString *> *relativePaths;

+ (NSArray<WQMBackupScopeDescriptor *> *)allDescriptors;
+ (nullable instancetype)descriptorForScope:(WQMBackupScope)scope;
+ (nullable instancetype)descriptorForPaths:(NSArray<NSString *> *)paths;

@end

NS_ASSUME_NONNULL_END

