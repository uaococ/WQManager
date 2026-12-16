#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMWiFiShareSession : NSObject

/// Owns the selected file for HTTP reads. The caller removes its staged copy after stop.
- (instancetype)initWithFile:(NSURL *)file;
/// Delivers a download link when ready, or a message if the session ends. Called on the main queue.
- (void)startWithUpdate:(void (^)(NSURL *_Nullable link, NSString *_Nullable message))update;
/// Cancels active transfers and closes the selected file before returning.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
