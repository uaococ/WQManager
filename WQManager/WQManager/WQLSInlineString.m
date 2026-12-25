//
//  WQLSInlineString.m
//  WQManager
//

#import "WQLSInlineString.h"

static const uint32_t kWQLSInlineTag = 0x1;
enum { kWQLSInlineLength = 5 };

BOOL WQLSIsInlineString(uint32_t value)
{
    return (value & 0x3) == kWQLSInlineTag;
}

NSString *WQLSInlineString(uint32_t value)
{
    if (!WQLSIsInlineString(value)) return nil;
    uint32_t payload = value >> 2;
    unichar characters[kWQLSInlineLength];
    NSUInteger length = 0;
    for (NSInteger index = (NSInteger)kWQLSInlineLength - 1; index >= 0; index--) {
        uint32_t code = (payload >> (index * 6)) & 0x3F;
        if (code == 0) {
            // Zeros only pad the front of a short name; one after a character is unknown.
            if (length) return nil;
            continue;
        }
        if (code >= 2 && code <= 27) characters[length++] = (unichar)('a' + code - 2);
        else if (code >= 28 && code <= 53) characters[length++] = (unichar)('A' + code - 28);
        else return nil;   // 1 and 54–63: not confirmed yet.
    }
    return length ? [NSString stringWithCharacters:characters length:length] : nil;
}
