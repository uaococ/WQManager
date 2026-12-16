#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Asks for the user's word that apps are closed when the system will not say
/// whether they run. "Could not tell" is never read as "closed": the caller
/// only goes on with the bundle ids the user vouched for.
@interface WQMAppClosedPrompt : NSObject

/// `names` maps bundle ids to display names. Apps the system could check are
/// left alone: `proceed` runs at once when none of them is unknown, with an
/// empty set. Otherwise one alert lists the unknown apps; `proceed` gets their
/// bundle ids when the user says they are closed, and `cancel` runs when not.
/// An app seen running is not this prompt's business; the operation itself refuses it.
+ (void)confirmClosedForApps:(NSDictionary<NSString *, NSString *> *)names
                     proceed:(void (^)(NSSet<NSString *> *confirmedClosed))proceed
                      cancel:(nullable dispatch_block_t)cancel;

/// For the apps that use one container, as a whole. With apps listed it asks as
/// above, only when one of them cannot be checked. With none listed (a shared
/// container nobody claims) it always asks, since any app could be using it.
/// `proceed` gets YES when the user vouched for the apps, NO when nothing had
/// to be asked.
+ (void)confirmClosedForContainerApps:(NSDictionary<NSString *, NSString *> *)names
                              proceed:(void (^)(BOOL confirmedClosed))proceed
                               cancel:(nullable dispatch_block_t)cancel;

@end

NS_ASSUME_NONNULL_END
