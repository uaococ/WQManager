//
//  WQMTextDocumentViewController.h
//  WQManager
//
//  Shows one bundled plain-text document. Implemented in
//  WQMSettingsViewController.m; declared here so the consent screen can open it.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTextDocumentViewController : UIViewController

@property (nonatomic, copy) NSString *documentTitle;
@property (nonatomic, copy) NSString *documentText;

@end

NS_ASSUME_NONNULL_END
