#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The bookkeeping of sandbox extension grants, kept apart from issuing them so
/// it can be tested: which paths hold a grant, in what order they were last
/// used, and how many pieces of work are borrowing each one.
///
/// - A borrowed grant is never released by -drop: and never evicted by
///   -makeRoom, so two pieces of work on the same container cannot take access
///   away from each other.
/// - The last -giveBack: of a borrowed grant releases it.
/// - When every grant is borrowed, -makeRoom leaves the table over its limit
///   rather than evict one in use.
///
/// Not synchronized: the caller holds its own lock around every call.
@interface WQGrantTable : NSObject

- (instancetype)initWithLimit:(NSUInteger)limit releaseHandler:(void (^)(int64_t handle))releaseHandler;

/// YES when `key` holds a grant; it becomes the most recently used.
- (BOOL)touch:(NSString *)key;
/// Releases the least recently used grants nobody borrows until a new one fits.
- (void)makeRoom;
/// Records a newly issued grant as the most recently used.
- (void)store:(int64_t)handle forKey:(NSString *)key;
/// Counts one more borrow of a held grant. NO when `key` holds none.
- (BOOL)borrow:(NSString *)key;
/// Ends one borrow; the last one releases the grant. No effect without a borrow.
- (void)giveBack:(NSString *)key;
/// Releases the grant unless it is borrowed.
- (void)drop:(NSString *)key;

- (BOOL)holds:(NSString *)key;
- (NSUInteger)borrowsForKey:(NSString *)key;
@property (nonatomic, readonly) NSUInteger count;

@end

NS_ASSUME_NONNULL_END
