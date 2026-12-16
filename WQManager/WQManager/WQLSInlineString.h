//
//  WQLSInlineString.h
//  WQManager
//
//  Short names stored inside a LaunchServices store reference.
//
//  A string field of a bundle record normally holds a string id shifted left
//  by 2 (low bits 00). Short ASCII names (five letters or fewer) are not in the
//  string table at all: the field holds the characters themselves, tagged 01
//  in the low 2 bits, five 6-bit characters above them, most significant
//  first, with leading zeros for shorter names:
//
//      value = (c1·64⁴ + c2·64³ + c3·64² + c4·64 + c5) << 2 | 0b01
//
//  Codes, worked out from seven system app records of an iOS 26.5.2 store:
//  2–27 are a–z, 28–53 are A–Z. Other codes (0 inside a name,
//  1, 54–63) have not been seen yet, so a value that uses them is refused
//  rather than guessed.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The name held in `value`, or nil when it is not an inline name (low bits
/// other than 01) or uses a code that has not been confirmed.
FOUNDATION_EXPORT NSString *_Nullable WQLSInlineString(uint32_t value);

/// Whether `value` is tagged as an inline name, decodable or not.
FOUNDATION_EXPORT BOOL WQLSIsInlineString(uint32_t value);

NS_ASSUME_NONNULL_END
