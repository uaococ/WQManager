#import "WQMTwoStepConfirmation.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMSafetyPolicy.h"

@implementation WQMTwoStepConfirmation {
    WQMConfirmationGate *_gate;
    NSString *_operation;
    dispatch_block_t _execute;
    // Held while an alert is up, so a caller need not keep the flow alive.
    WQMTwoStepConfirmation *_retainedSelf;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _continueStyle = UIAlertActionStyleDefault;
    }
    return self;
}

- (BOOL)beginForOperation:(NSString *)operation execute:(dispatch_block_t)execute
{
    _gate = [WQMConfirmationGate new];
    if (![_gate beginForOperation:operation]) return NO;
    _operation = [operation copy];
    _execute = [execute copy];
    _retainedSelf = self;

    UIAlertController *scope = [UIAlertController alertControllerWithTitle:self.scopeTitle
                                                                  message:self.scopeMessage
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:self.scopeCancelTitle ?: WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [weakSelf finishCancelled]; }]];
    [scope addAction:[UIAlertAction actionWithTitle:self.continueTitle ?: WQML(@"UNDERSTOOD_CONTINUE", @"我已了解，继续")
                                              style:self.continueStyle
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_gate acknowledgeScopeForOperation:self->_operation]) { [self finish]; return; }
        if (self.finalTitle) [self showFinal];
        else [self authorizeAndExecute];
    }]];
    [self present:scope];
    return YES;
}

- (void)showFinal
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:self.finalTitle
                                                                  message:self.finalMessage
                                                           preferredStyle:UIAlertControllerStyleAlert];
    NSString *required = self.requiredText;
    if (required) {
        NSString *placeholder = self.fieldPlaceholder ?: required;
        BOOL noCapitals = self.fieldDisablesAutocapitalization;
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = placeholder;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            if (noCapitals) field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        }];
    }
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [weakSelf finishCancelled]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:self.finalActionTitle
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (required) {
            NSString *typed = [weakAlert.textFields.firstObject.text
                               stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (![typed isEqualToString:required]) {
                void (^mismatch)(dispatch_block_t) = self.mismatchHandler;
                // Nothing runs. The flow stays alive only as long as a retry can
                // still be asked for: the retry block holds it, not the flow itself.
                self->_retainedSelf = nil;
                if (mismatch) {
                    WQMTwoStepConfirmation *flow = self;
                    mismatch(^{
                        flow->_retainedSelf = flow;
                        [flow showFinal];
                    });
                } else {
                    [self finish];
                }
                return;
            }
        }
        [self authorizeAndExecute];
    }]];
    [self present:alert];
}

- (void)authorizeAndExecute
{
    dispatch_block_t execute = _execute;
    BOOL authorized = [_gate authorizeExecutionForOperation:_operation];
    [self finish];
    if (authorized && execute) execute();
}

- (void)finishCancelled
{
    [_gate cancel];
    [self finish];
}

- (void)finish
{
    _execute = nil;
    _retainedSelf = nil;
}

- (void)present:(UIViewController *)alert
{
    UIViewController *host = self.host;
    if (host) [host presentViewController:alert animated:YES completion:nil];
    else [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

@end
