#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The two confirmations every destructive operation goes through: a scope
/// alert ("this is what will happen"), then a final alert, optionally asking
/// for a word to be typed, before `execute` runs. It holds its own
/// WQMConfirmationGate, so the operation runs only after both steps were
/// passed in order, and it keeps itself alive while its alerts are up.
@interface WQMTwoStepConfirmation : NSObject

/// The page the alerts are presented from. Nil presents them from whatever
/// page is on screen (WQMAlertPresenter), for flows that outlive their page.
@property (nonatomic, weak, nullable) UIViewController *host;

@property (nonatomic, copy) NSString *scopeTitle;
@property (nonatomic, copy, nullable) NSString *scopeMessage;
/// Defaults to 取消.
@property (nonatomic, copy, nullable) NSString *scopeCancelTitle;
/// Defaults to 我已了解，继续.
@property (nonatomic, copy, nullable) NSString *continueTitle;
@property (nonatomic) UIAlertActionStyle continueStyle;

/// Nil skips the final alert: passing the scope alert is enough.
@property (nonatomic, copy, nullable) NSString *finalTitle;
@property (nonatomic, copy, nullable) NSString *finalMessage;
@property (nonatomic, copy, nullable) NSString *finalActionTitle;
/// Set: the final alert has a text field, and `execute` runs only when what
/// was typed (trimmed) equals it.
@property (nonatomic, copy, nullable) NSString *requiredText;
/// Placeholder of the text field; defaults to `requiredText`.
@property (nonatomic, copy, nullable) NSString *fieldPlaceholder;
@property (nonatomic) BOOL fieldDisablesAutocapitalization;
/// Called when the typed text does not match; nothing runs. `retry` shows the
/// final alert again. Without a handler the flow just ends.
@property (nonatomic, copy, nullable) void (^mismatchHandler)(dispatch_block_t retry);

/// Starts the flow for `operation`. Returns NO, showing nothing, when the gate
/// refuses to begin.
- (BOOL)beginForOperation:(NSString *)operation execute:(dispatch_block_t)execute;

@end

NS_ASSUME_NONNULL_END
