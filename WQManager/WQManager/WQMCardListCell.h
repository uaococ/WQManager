#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One list row as its own white rounded card, the home / trash format:
/// the card leaves 5 above and 5 below itself, so cards sit 10 apart,
/// inset 16 on each side of a clear cell on the canvas. Built with own
/// subviews and a full constraint chain (contentView → card → row stack
/// → labels) so automatic row height always has a height to measure;
/// a bare card view dropped into a stock subtitle cell collapses rows
/// onto each other (see the trash cell's history).
///
/// The table must be plain style with separators off: grouped style
/// enforces its own section spacing around the cards. Call
/// WQMCardListTableConfigure on it, and return
/// WQMCardSectionHeaderView / WQMCardSectionFooterView from the
/// view-for-header/footer delegate methods instead of titles.
@interface WQMCardListCell : UITableViewCell

@property (nonatomic, strong, readonly) UIView *cardView;
@property (nonatomic, strong, readonly) UIImageView *iconView;
@property (nonatomic, strong, readonly) UILabel *titleLabel;
@property (nonatomic, strong, readonly) UILabel *subtitleLabel;

/// Title and subtitle wrap in full; a nil image hides the icon and a
/// nil subtitle hides its line, collapsing both out of the row.
- (void)configureTitle:(nullable NSString *)title
              subtitle:(nullable NSString *)subtitle
                 image:(nullable UIImage *)image;

/// A trailing symbol inside the card (@"chevron.right", @"checkmark"),
/// or nil for none. The cell's own accessory would sit outside the card.
- (void)setAccessorySymbol:(nullable NSString *)symbol;

/// A custom trailing view inside the card (a check button, a spinner),
/// or nil to clear it. The view keeps its own size.
- (void)setTrailingView:(nullable UIView *)view;

/// Long-press preview clipped to the card itself, so no second, larger
/// backing shows behind it. Return this from the table's
/// previewForHighlighting / previewForDismissing context-menu methods.
- (UITargetedPreview *)targetedCardPreview;

@end

/// Plain style, no separators, automatic section header/footer heights.
void WQMCardListTableConfigure(UITableView *tableView);

/// Section heading above the cards, on the canvas. Nil for no title.
UIView *_Nullable WQMCardSectionHeaderView(NSString *_Nullable title);

/// Section footnote below the cards, on the canvas. Nil for no text.
UIView *_Nullable WQMCardSectionFooterView(NSString *_Nullable text);

NS_ASSUME_NONNULL_END
