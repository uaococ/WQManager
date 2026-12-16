#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, WQMStructuredKind) {
    WQMStructuredKindUnknown = 0,
    WQMStructuredKindPropertyList,
    WQMStructuredKindDatabase,
};

/// Owns a bounded private workspace. Use on one serial worker queue.
/// Loading is separate from allocation so a caller can cancel a large copy
/// through the thread-safe `cancelled` flag; `loadWithError:` polls it while
/// copying and while reading pages or exporting.
@interface WQMStructuredFile : NSObject
@property (atomic) BOOL cancelled;
@property (nonatomic, copy, readonly, nullable) NSString *workspace;
@property (nonatomic, strong, readonly, nullable) id propertyList;
@property (nonatomic, copy, readonly) NSArray<NSDictionary *> *tables;
/// Decides by file header first (binary plist, SQLite) and falls back to the
/// extension, so extensionless databases and plists are still recognised.
+ (WQMStructuredKind)kindForPath:(NSString *)path;
- (instancetype)initWithPath:(NSString *)path;
/// Copies the file (or database plus WAL) and prepares the read-only view.
/// Returns NO and leaves no workspace behind when the input is rejected,
/// changes during the copy, or the load was cancelled.
- (BOOL)loadWithError:(NSError * _Nullable * _Nullable)error;
- (nullable instancetype)initWithPath:(NSString *)path error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<NSDictionary *> *)rowsForTable:(NSString *)table offset:(NSUInteger)offset error:(NSError * _Nullable * _Nullable)error;
- (nullable NSURL *)exportTable:(NSString *)table error:(NSError * _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
