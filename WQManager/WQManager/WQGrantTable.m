#import "WQGrantTable.h"

@implementation WQGrantTable {
    NSUInteger _limit;
    void (^_release)(int64_t);
    NSMutableDictionary<NSString *, NSNumber *> *_handles;
    NSMutableArray<NSString *> *_order;          // least recently used first
    NSMutableDictionary<NSString *, NSNumber *> *_borrows;
}

- (instancetype)initWithLimit:(NSUInteger)limit releaseHandler:(void (^)(int64_t))releaseHandler
{
    if ((self = [super init])) {
        _limit = limit;
        _release = [releaseHandler copy];
        _handles = [NSMutableDictionary new];
        _order = [NSMutableArray new];
        _borrows = [NSMutableDictionary new];
    }
    return self;
}

- (NSUInteger)count { return _order.count; }
- (BOOL)holds:(NSString *)key { return _handles[key] != nil; }
- (NSUInteger)borrowsForKey:(NSString *)key { return _borrows[key].unsignedIntegerValue; }

- (BOOL)touch:(NSString *)key
{
    if (_handles[key] == nil) return NO;
    [_order removeObject:key];
    [_order addObject:key];
    return YES;
}

- (void)makeRoom
{
    while (_order.count >= _limit) {
        NSUInteger victim = NSNotFound;
        for (NSUInteger index = 0; index < _order.count; index++) {
            if (!_borrows[_order[index]].unsignedIntegerValue) { victim = index; break; }
        }
        if (victim == NSNotFound) return;
        [self forget:_order[victim]];
    }
}

- (void)store:(int64_t)handle forKey:(NSString *)key
{
    if (_handles[key] != nil) [self forget:key];
    _handles[key] = @(handle);
    [_order addObject:key];
}

- (BOOL)borrow:(NSString *)key
{
    if (_handles[key] == nil) return NO;
    _borrows[key] = @(_borrows[key].unsignedIntegerValue + 1);
    return YES;
}

- (void)giveBack:(NSString *)key
{
    NSUInteger borrows = _borrows[key].unsignedIntegerValue;
    if (!borrows) return;
    if (borrows > 1) { _borrows[key] = @(borrows - 1); return; }
    [_borrows removeObjectForKey:key];
    [self forget:key];
}

- (void)drop:(NSString *)key
{
    if (_borrows[key].unsignedIntegerValue) return;
    [self forget:key];
}

- (void)forget:(NSString *)key
{
    NSNumber *handle = _handles[key];
    if (handle == nil) return;
    if (_release) _release(handle.longLongValue);
    [_handles removeObjectForKey:key];
    [_order removeObject:key];
}

@end
