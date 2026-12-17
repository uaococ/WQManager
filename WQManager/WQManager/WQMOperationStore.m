#import "WQMOperationStore.h"

NSNotificationName const WQMOperationStoreDidChangeNotification = @"WQMOperationStoreDidChangeNotification";
NSString *const WQMOperationStoreRecordKey = @"record";

@implementation WQMOperationRecord
@end

static void WQMPostOperationChange(WQMOperationRecord *record)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMOperationStoreDidChangeNotification
                                                            object:nil
                                                          userInfo:@{WQMOperationStoreRecordKey: record}];
    });
}

@implementation WQMOperationStore

+ (WQMOperationRecord *)beginOperation:(WQMOperationKind)kind
                      bundleIdentifier:(NSString *)bundleIdentifier
{
    WQMOperationRecord *record = [WQMOperationRecord new];
    record.identifier = NSUUID.UUID.UUIDString;
    record.kind = kind;
    record.status = WQMOperationStatusRunning;
    record.bundleIdentifier = bundleIdentifier ?: @"";
    WQMPostOperationChange(record);
    return record;
}

+ (void)updateRecord:(WQMOperationRecord *)record
{
    if (!record.identifier.length) return;
    WQMPostOperationChange(record);
}

@end
