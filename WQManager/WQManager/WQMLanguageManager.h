#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMLanguageManager : NSObject

+ (instancetype)sharedManager;

@property (nonatomic, strong, readonly) NSLocale *locale;

- (NSString *)formattedByteCount:(unsigned long long)byteCount;
/// `date` in the given styles, in the app's language rather than the system's.
- (NSString *)formattedDate:(NSDate *)date dateStyle:(NSDateFormatterStyle)dateStyle
                  timeStyle:(NSDateFormatterStyle)timeStyle;
/// `date` with a template such as "MMMd" or a fixed format, in the app's language.
- (NSString *)formattedDate:(NSDate *)date template:(nullable NSString *)dateTemplate
                     format:(nullable NSString *)dateFormat;

@end

/// Simplified Chinese only: the fallback is the string. The key is kept at
/// call sites as a stable identifier for the text.
static inline NSString *WQML(NSString *key, NSString *fallback)
{
    (void)key;
    return fallback;
}

static inline NSString *WQMFormatBytes(unsigned long long byteCount)
{
    return [[WQMLanguageManager sharedManager] formattedByteCount:byteCount];
}

/// A date in the app's language (it can differ from the system's).
static inline NSString *WQMFormatDate(NSDate *_Nullable date, NSDateFormatterStyle dateStyle,
                                      NSDateFormatterStyle timeStyle)
{
    return date ? [[WQMLanguageManager sharedManager] formattedDate:date dateStyle:dateStyle timeStyle:timeStyle] : @"";
}

NS_ASSUME_NONNULL_END

