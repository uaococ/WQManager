#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The one way to show an app's icon. Given an app, it shows what is cached (or the letter tile),
/// asks the icon service for the real icon when it is not ready yet, and fades it in when it
/// arrives — a page neither asks for icons nor listens for them. While the first lookup runs it
/// can show a shimmering placeholder instead of the letter tile.
@interface WQMAppIconView : UIView

/// A rounded square `side` points wide (0: sized by the caller's constraints).
- (instancetype)initWithSide:(CGFloat)side;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// Corner radius as a share of the side; 0.235 unless set.
@property (nonatomic) CGFloat cornerRatio;
/// A shimmering placeholder while the icon is first looked up (default NO: the letter tile).
@property (nonatomic) BOOL showsLoadingPlaceholder;
/// A ring around the icon (0 none); its colour follows light and dark.
@property (nonatomic) CGFloat borderWidth;
@property (nonatomic, strong, nullable) UIColor *borderColor;
/// The image shown now (for a snapshot, an accessibility check).
@property (nonatomic, readonly, nullable) UIImage *image;

/// Shows this app's icon and keeps it up to date. Nil or empty: nothing. The icon service is
/// asked only while the icon is still being looked up (never again for one in memory).
- (void)showBundleIdentifier:(nullable NSString *)bundleIdentifier displayName:(nullable NSString *)displayName;
/// Something other than an app (an empty state's symbol): shown as it is, nothing followed.
- (void)showImage:(nullable UIImage *)image contentMode:(UIViewContentMode)contentMode;

@end

NS_ASSUME_NONNULL_END
