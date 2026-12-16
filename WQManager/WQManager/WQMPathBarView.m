#import "WQMPathBarView.h"
#import "WQMLanguageManager.h"

/// The one gap used between the path and the copy button and between the
/// copy and favorite buttons, so the two distances match.
static const CGFloat WQMPathBarButtonGap = 12;

@implementation WQMPathBarView {
    UIScrollView *_scrollView;
    UIStackView *_contentStack;
    UIButton *_copyButton;
    UIButton *_favoriteButton;
    NSLayoutConstraint *_copyToFavorite;
    NSLayoutConstraint *_copyToEdge;
    NSLayoutConstraint *_favoriteToEdge;
    BOOL _needsScrollToEnd;
    NSInteger _locationIndex;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _scrollView = [UIScrollView new];
        _scrollView.showsHorizontalScrollIndicator = NO;
        _scrollView.showsVerticalScrollIndicator = NO;
        _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_scrollView];

        _contentStack = [UIStackView new];
        _contentStack.axis = UILayoutConstraintAxisHorizontal;
        _contentStack.alignment = UIStackViewAlignmentCenter;
        // Slashes tight against the segment text: no extra spacing.
        _contentStack.spacing = 0;
        _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
        [_scrollView addSubview:_contentStack];

        _copyButton = [self actionButtonWithSymbol:@"square.on.square"
                                              label:WQML(@"LENS_COPY_PATH", @"复制路径")
                                             action:@selector(copyTapped)];
        _favoriteButton = [self actionButtonWithSymbol:@"star"
                                                  label:WQML(@"LENS_FAVORITE_PATH", @"收藏路径")
                                                 action:@selector(favoriteTapped)];
        [self addSubview:_copyButton];
        [self addSubview:_favoriteButton];

        [NSLayoutConstraint activateConstraints:@[
            [_scrollView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_scrollView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_scrollView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_scrollView.trailingAnchor constraintEqualToAnchor:_copyButton.leadingAnchor
                                                       constant:-WQMPathBarButtonGap],
            [_contentStack.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
            [_contentStack.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
            [_contentStack.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
            [_contentStack.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
            [_contentStack.heightAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.heightAnchor],
            [_copyButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_copyButton.widthAnchor constraintEqualToConstant:20],
            [_favoriteButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_favoriteButton.widthAnchor constraintEqualToConstant:20],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:24],
        ]];
        _copyToFavorite = [_favoriteButton.leadingAnchor constraintEqualToAnchor:_copyButton.trailingAnchor
                                                                       constant:WQMPathBarButtonGap];
        _favoriteToEdge = [_favoriteButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor];
        _copyToEdge = [_copyButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor];
        [self updateButtonLayout];
        _needsScrollToEnd = YES;
        _locationIndex = -1;
        _segmentsTappable = YES;
    }
    return self;
}

- (void)setCopyAccessibilityIdentifier:(NSString *)copyID
              favoriteAccessibilityIdentifier:(NSString *)favoriteID
                      locationSegmentIndex:(NSInteger)locationIndex
{
    _copyButton.accessibilityIdentifier = copyID;
    _favoriteButton.accessibilityIdentifier = favoriteID;
    _locationIndex = locationIndex;
}

- (UIButton *)actionButtonWithSymbol:(NSString *)symbol label:(NSString *)label action:(SEL)action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13
            weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
    button.tintColor = UIColor.secondaryLabelColor;
    button.accessibilityLabel = label;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                            forAxis:UILayoutConstraintAxisHorizontal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)updateButtonLayout
{
    BOOL hasFavorite = _favoriteHandler != nil;
    _favoriteButton.hidden = !hasFavorite;
    _copyToFavorite.active = hasFavorite;
    _favoriteToEdge.active = hasFavorite;
    _copyToEdge.active = !hasFavorite;
}

- (void)setFavoriteHandler:(dispatch_block_t)favoriteHandler
{
    _favoriteHandler = [favoriteHandler copy];
    [self updateButtonLayout];
}

- (void)setCopyHandler:(dispatch_block_t)copyHandler
{
    _copyHandler = [copyHandler copy];
    _copyButton.hidden = copyHandler == nil;
}

- (void)setFavoriteSelected:(BOOL)favoriteSelected
{
    _favoriteSelected = favoriteSelected;
    NSString *symbol = favoriteSelected ? @"star.fill" : @"star";
    [_favoriteButton setImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13
            weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
    _favoriteButton.tintColor = favoriteSelected ? UIColor.systemYellowColor
                                                  : UIColor.secondaryLabelColor;
    _favoriteButton.accessibilityLabel = WQML(@"FAVORITE_ADD", @"收藏到常用路径");
}

- (void)setSegmentsTappable:(BOOL)segmentsTappable
{
    _segmentsTappable = segmentsTappable;
    for (UIView *view in _contentStack.arrangedSubviews) {
        if ([view isKindOfClass:UIButton.class]) view.userInteractionEnabled = segmentsTappable;
    }
}

- (void)setSegments:(NSArray<NSString *> *)segments rootIsBold:(BOOL)rootIsBold
{
    for (UIView *view in _contentStack.arrangedSubviews) {
        [_contentStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    for (NSUInteger i = 0; i < segments.count; i++) {
        if (i) {
            UILabel *separator = [UILabel new];
            separator.text = @"/";
            separator.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
            separator.textColor = UIColor.secondaryLabelColor;
            [separator setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisHorizontal];
            [separator setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                       forAxis:UILayoutConstraintAxisHorizontal];
            [_contentStack addArrangedSubview:separator];
        }
        UIButton *segment = [UIButton buttonWithType:UIButtonTypeSystem];
        segment.contentEdgeInsets = UIEdgeInsetsZero;
        [segment setTitle:segments[i] forState:UIControlStateNormal];
        segment.userInteractionEnabled = _segmentsTappable;
        BOOL current = i == segments.count - 1;
        BOOL bold = current || (rootIsBold && i == 0);
        segment.titleLabel.font = [UIFont systemFontOfSize:13
            weight:bold ? UIFontWeightSemibold : UIFontWeightMedium];
        [segment setTitleColor:current ? UIColor.labelColor : UIColor.secondaryLabelColor
                      forState:UIControlStateNormal];
        segment.tag = (NSInteger)i;
        if ((NSInteger)i == _locationIndex)
            segment.accessibilityIdentifier = @"space.lens.location";
        [segment setContentHuggingPriority:UILayoutPriorityRequired
                                   forAxis:UILayoutConstraintAxisHorizontal];
        [segment setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisHorizontal];
        [segment addTarget:self action:@selector(segmentTapped:)
          forControlEvents:UIControlEventTouchUpInside];
        [_contentStack addArrangedSubview:segment];
    }
    _needsScrollToEnd = YES;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (_needsScrollToEnd && _scrollView.bounds.size.width > 0) {
        _needsScrollToEnd = NO;
        [self scrollToEnd];
    }
}

- (void)scrollToEnd
{
    [self layoutIfNeeded];
    CGFloat overflow = _scrollView.contentSize.width - _scrollView.bounds.size.width;
    [_scrollView setContentOffset:CGPointMake(MAX(0, overflow), 0) animated:NO];
}

- (void)segmentTapped:(UIButton *)sender
{
    if (self.segmentHandler) self.segmentHandler(sender.tag);
}

- (void)copyTapped
{
    if (self.copyHandler) self.copyHandler();
}

- (void)favoriteTapped
{
    if (self.favoriteHandler) self.favoriteHandler();
}

@end
