#import "WQMCardListCell.h"
#import "WQMTheme.h"

@implementation WQMCardListCell {
    UIImageView *_accessoryView;
    UIView *_trailingSlot;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _cardView = [UIView new];
    _cardView.backgroundColor = WQMTheme.surfaceColor;
    _cardView.layer.cornerRadius = 30;
    _cardView.layer.cornerCurve = kCACornerCurveContinuous;
    _cardView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_cardView];

    _iconView = [UIImageView new];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _iconView.tintColor = WQMTheme.textSecondaryColor;
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [_iconView setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisHorizontal];
    [_iconView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];

    _titleLabel = [UILabel new];
    _titleLabel.font = WQMScaledFont(15, UIFontWeightMedium, UIFontTextStyleSubheadline, 26);
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.textColor = WQMTheme.textPrimaryColor;
    _titleLabel.numberOfLines = 0;
    _titleLabel.lineBreakMode = NSLineBreakByCharWrapping;

    _subtitleLabel = [UILabel new];
    _subtitleLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    _subtitleLabel.adjustsFontForContentSizeCategory = YES;
    _subtitleLabel.textColor = WQMTheme.textSecondaryColor;
    _subtitleLabel.numberOfLines = 0;
    _subtitleLabel.lineBreakMode = NSLineBreakByCharWrapping;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.alignment = UIStackViewAlignmentFill;
    texts.spacing = 2;
    [texts setContentHuggingPriority:UILayoutPriorityDefaultLow
                             forAxis:UILayoutConstraintAxisHorizontal];
    [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];

    _trailingSlot = [UIView new];
    _trailingSlot.hidden = YES;
    [_trailingSlot setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
    [_trailingSlot setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];

    _accessoryView = [UIImageView new];
    _accessoryView.contentMode = UIViewContentModeScaleAspectFit;
    _accessoryView.tintColor = WQMTheme.separatorColor;
    _accessoryView.translatesAutoresizingMaskIntoConstraints = NO;
    _accessoryView.hidden = YES;
    [_accessoryView setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
    [_accessoryView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[
        _iconView, texts, _trailingSlot, _accessoryView]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardView addSubview:row];

    // Card inset 5 top/bottom (10 between cards, like the home app list
    // and the trash) and 16 on each side; the row pinned inside the card
    // with real padding, so contentView height = 5 + 14 + text + 14 + 5.
    [NSLayoutConstraint activateConstraints:@[
        [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
        [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
        [_cardView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [_cardView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [row.topAnchor constraintEqualToAnchor:_cardView.topAnchor constant:14],
        [row.bottomAnchor constraintEqualToAnchor:_cardView.bottomAnchor constant:-14],
        [row.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor constant:20],
        [row.trailingAnchor constraintEqualToAnchor:_cardView.trailingAnchor constant:-20],
        [_iconView.widthAnchor constraintEqualToConstant:24],
        [_iconView.heightAnchor constraintEqualToConstant:24],
        [_accessoryView.widthAnchor constraintEqualToConstant:14],
        [_accessoryView.heightAnchor constraintEqualToConstant:20],
    ]];
    return self;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    for (UIView *view in @[self, self.contentView, _cardView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
    [self configureTitle:nil subtitle:nil image:nil];
    [self setAccessorySymbol:nil];
    [self setTrailingView:nil];
    self.titleLabel.textColor = WQMTheme.textPrimaryColor;
    self.subtitleLabel.textColor = WQMTheme.textSecondaryColor;
    self.iconView.tintColor = WQMTheme.textSecondaryColor;
    self.accessibilityIdentifier = nil;
    self.accessibilityTraits &= ~UIAccessibilityTraitSelected;
    self.userInteractionEnabled = YES;
}

- (void)configureTitle:(NSString *)title subtitle:(NSString *)subtitle image:(UIImage *)image
{
    self.titleLabel.text = title;
    self.subtitleLabel.text = subtitle;
    self.subtitleLabel.hidden = !subtitle.length;
    self.iconView.image = image;
    self.iconView.hidden = image == nil;
}

- (void)setAccessorySymbol:(NSString *)symbol
{
    _accessoryView.image = symbol.length ? [UIImage systemImageNamed:symbol] : nil;
    _accessoryView.hidden = !symbol.length;
    // A checkmark reads as state, in the accent; a chevron as furniture.
    _accessoryView.tintColor = [symbol isEqualToString:@"checkmark"]
        ? WQMTheme.accentColor : WQMTheme.separatorColor;
}

- (void)setTrailingView:(UIView *)view
{
    for (UIView *old in _trailingSlot.subviews) [old removeFromSuperview];
    _trailingSlot.hidden = view == nil;
    if (!view) return;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [_trailingSlot addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor constraintEqualToAnchor:_trailingSlot.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:_trailingSlot.bottomAnchor],
        [view.leadingAnchor constraintEqualToAnchor:_trailingSlot.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:_trailingSlot.trailingAnchor],
    ]];
}

- (UITargetedPreview *)targetedCardPreview
{
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:
        CGRectInset(self.bounds, 16, 5) cornerRadius:30];
    return [[UITargetedPreview alloc] initWithView:self parameters:parameters];
}

@end

void WQMCardListTableConfigure(UITableView *tableView)
{
    tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    tableView.sectionHeaderTopPadding = 0;
    tableView.sectionHeaderHeight = UITableViewAutomaticDimension;
    tableView.estimatedSectionHeaderHeight = 40;
    tableView.sectionFooterHeight = UITableViewAutomaticDimension;
    tableView.estimatedSectionFooterHeight = 40;
}

static UIView *WQMCardSectionTextView(NSString *text, BOOL header)
{
    if (!text.length) return nil;
    UIView *view = [UIView new];
    // Plain-style headers stick while scrolling: the canvas fill covers
    // the cards passing underneath.
    view.backgroundColor = WQMTheme.canvasColor;
    UILabel *label = [UILabel new];
    label.text = text;
    label.numberOfLines = 0;
    label.lineBreakMode = NSLineBreakByCharWrapping;
    label.font = header ? [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]
                        : [UIFont systemFontOfSize:13];
    label.textColor = WQMTheme.textSecondaryColor;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:32],
        [label.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-32],
        [label.topAnchor constraintEqualToAnchor:view.topAnchor constant:header ? 18 : 8],
        [label.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:header ? -8 : -18],
    ]];
    return view;
}

UIView *WQMCardSectionHeaderView(NSString *title)
{
    return WQMCardSectionTextView(title, YES);
}

UIView *WQMCardSectionFooterView(NSString *text)
{
    return WQMCardSectionTextView(text, NO);
}
