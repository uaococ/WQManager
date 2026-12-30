#import "WQMCleanerOverviewView.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Overview card

@implementation WQMCleanerOverviewView {
    WQMCleanRingView *_ring;
    UILabel *_captionLabel;
    UILabel *_totalLabel;
    UILabel *_countLabel;
    UILabel *_selectionLabel;
    UIStackView *_tokens;
    UIStackView *_listHeader;
    NSString *_centerCaption;
    BOOL _cleaning;
    /// Which apps each segment of the ring stands for, and the bytes of the whole ring.
    NSArray<NSArray<WQMCleanItem *> *> *_segmentItems;
    unsigned long long _ringTotal;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        BOOL large = WQMCleanLargeText(self.traitCollection);
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 24;

        _ring = [[WQMCleanRingView alloc] initWithDiameter:92 lineWidth:11 showsCenter:YES];
        _ring.isAccessibilityElement = YES;
        _ring.accessibilityIdentifier = @"cleaner.ring";
        _captionLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _totalLabel = [self labelWithFont:WQMMotionTabularFont(WQMScaledFont(26, UIFontWeightBold, UIFontTextStyleTitle1, 44)) color:UIColor.labelColor];
        _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
        _countLabel = [self labelWithFont:WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26) color:UIColor.labelColor];
        UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _totalLabel, _countLabel]];
        summary.axis = UILayoutConstraintAxisVertical;
        summary.spacing = 3;
        [summary setCustomSpacing:6 afterView:_totalLabel];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, summary]];
        top.spacing = 18;
        top.alignment = UIStackViewAlignmentCenter;
        if (large) {
            top.axis = UILayoutConstraintAxisVertical;
            top.alignment = UIStackViewAlignmentLeading;
        }


        UIStackView *cardStack = [[UIStackView alloc] initWithArrangedSubviews:@[top]];
        cardStack.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:cardStack];

        UILabel *listTitle = [self labelWithFont:WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 32) color:UIColor.labelColor];
        listTitle.text = WQML(@"APP_CACHES", @"App 缓存");
        listTitle.accessibilityTraits = UIAccessibilityTraitHeader;
        _selectionLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _selectionLabel.textAlignment = NSTextAlignmentRight;
        _selectionLabel.accessibilityIdentifier = @"cleaner.selection";
        [_selectionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *listHeader = [[UIStackView alloc] initWithArrangedSubviews:@[listTitle, _selectionLabel]];
        listHeader.spacing = 8;
        listHeader.alignment = UIStackViewAlignmentFirstBaseline;
        _listHeader = listHeader;
        if (large) {
            listHeader.axis = UILayoutConstraintAxisVertical;
            listHeader.alignment = UIStackViewAlignmentLeading;
            _selectionLabel.textAlignment = NSTextAlignmentLeft;
        }

        _allButton = [self tokenWithTitle:WQML(@"SELECT_ALL", @"全选") identifier:@"cleaner.select.all" checked:YES];
        _largeButton = [self tokenWithTitle:WQML(@"CLEAN_SELECT_LARGE", @"50 MB 以上") identifier:@"cleaner.select.large" checked:NO];
        _tokens = [[UIStackView alloc] initWithArrangedSubviews:@[_allButton, _largeButton]];
        _tokens.spacing = 8;
        if (large) {
            _tokens.axis = UILayoutConstraintAxisVertical;
            _tokens.alignment = UIStackViewAlignmentLeading;
        } else {
            [_tokens addArrangedSubview:[UIView new]];
        }

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_card, listHeader, _tokens]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12;
        [stack setCustomSpacing:24 afterView:_card];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [cardStack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:14],
            [cardStack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:16],
            [cardStack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-16],
            [cardStack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-14],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
        ]];
    }
    return self;
}

- (UILabel *)labelWithFont:(UIFont *)font color:(UIColor *)color
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

/// A quick pick. `checked` ones carry a check mark while on: they are switches,
/// a second tap undoes them.
- (UIButton *)tokenWithTitle:(NSString *)title identifier:(NSString *)identifier checked:(BOOL)checked
{
    UIButtonConfiguration *token = [UIButtonConfiguration plainButtonConfiguration];
    token.title = title;
    token.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    token.contentInsets = NSDirectionalEdgeInsetsMake(7, 13, 7, 13);
    token.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 26);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:token primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *configuration = sender.configuration;
        BOOL on = sender.isSelected;
        configuration.baseForegroundColor = on ? WQMCleanAccentColor()
            : sender.isEnabled ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        configuration.background.backgroundColor = on
            ? [WQMCleanAccentColor() colorWithAlphaComponent:0.14] : WQMSoftFillColor();
        if (checked) {
            configuration.image = on ? [UIImage systemImageNamed:@"checkmark"] : nil;
            configuration.imagePadding = 4;
            configuration.preferredSymbolConfigurationForImage =
                [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
        }
        sender.configuration = configuration;
    };
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive
{
    if (_cleaning) return;   // The card is showing a clean in progress.
    NSArray<WQMCleanItem *> *eligible = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == YES"]];
    NSArray<WQMCleanItem *> *ringItems = eligible;
    unsigned long long total = 0, picked = 0;
    NSUInteger pickedCount = 0;
    for (WQMCleanItem *item in ringItems) {
        total += item.bytes;
        if (item.selected) {
            picked += item.selectedBytes;
            pickedCount++;
        }
    }
    BOOL hasAny = ringItems.count > 0;
    NSString *pickedText = WQMFormatBytes(picked);
    _captionLabel.text = WQML(@"RECLAIMABLE", @"可清理空间");
    if (scanning && !hasAny) {
        _totalLabel.text = WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…");
        _countLabel.text = status;
        [_ring setCenterText:@"—" caption:nil];
    } else if (!hasAny) {
        _totalLabel.text = WQMFormatBytes(0);
        _countLabel.text = status.length ? status : WQML(@"CLEAN_NO_ELIGIBLE_CACHES", @"没有可清理的 App 缓存");
        [_ring setCenterText:WQMFormatBytes(0) caption:WQML(@"CLEAN_PICKED", @"已选")];
    } else {
        _countLabel.text = [NSString stringWithFormat:WQML(@"CLEAN_PICKED_APPS", @"已选 %lu 个 App · 共 %lu 个"),
                            (unsigned long)pickedCount, (unsigned long)eligible.count];
        [_ring setCenterText:pickedText caption:_centerCaption];
        _totalLabel.text = WQMFormatBytes(total);
    }

    // The ring and legend: the three apps with the most to clean, then the rest.
    NSArray<WQMCleanItem *> *bySize = [ringItems sortedArrayUsingComparator:^NSComparisonResult(WQMCleanItem *a, WQMCleanItem *b) {
        if (a.bytes == b.bytes) return NSOrderedSame;
        return a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSArray<UIColor *> *palette = WQMCleanSegmentColors();
    NSMutableArray<NSNumber *> *fractions = [NSMutableArray new];
    NSMutableArray<UIColor *> *colors = [NSMutableArray new];
    NSMutableArray<NSNumber *> *pickedFlags = [NSMutableArray new];
    NSMutableArray<NSArray<WQMCleanItem *> *> *segmentItems = [NSMutableArray new];
    NSMutableArray<WQMCleanItem *> *rest = [NSMutableArray new];
    unsigned long long shown = 0;
    BOOL restPicked = NO;
    for (NSUInteger index = 0; index < bySize.count; index++) {
        WQMCleanItem *item = bySize[index];
        if (index < 3 && item.bytes > 0) [segmentItems addObject:@[item]];
        else [rest addObject:item];
        if (index < 3 && item.bytes > 0) {
            shown += item.bytes;
            [fractions addObject:@(total ? (double)item.bytes / total : 0)];
            [colors addObject:palette[index]];
            [pickedFlags addObject:@(item.selected)];
        } else if (item.selected) {
            restPicked = YES;
        }
    }
    if (total > shown) {
        [fractions addObject:@((double)(total - shown) / total)];
        [colors addObject:palette.lastObject];
        [pickedFlags addObject:@(restPicked)];
    }
    if (total > shown) [segmentItems addObject:rest];
    _segmentItems = segmentItems;
    _ringTotal = total;
    [_ring setFractions:fractions colors:colors picked:pickedFlags];
    _ring.accessibilityLabel = hasAny
        ? [NSString stringWithFormat:WQML(@"CLEAN_RING_A11Y", @"已选 %@，可清理 %@"), pickedText, WQMFormatBytes(total)]
        : _totalLabel.text;



    _selectionLabel.text = hasAny
        ? [NSString stringWithFormat:WQML(@"CLEAN_PICKED_SUMMARY", @"已选 %lu 个 · %@"),
           (unsigned long)pickedCount, pickedText]
        : nil;

    // Which quick pick matches the current selection.
    BOOL all = hasAny, largeOnly = hasAny, anyLarge = NO;
    for (WQMCleanItem *item in ringItems) {
        WQMCleanCheckState state = WQMCleanItemCheckState(item);
        BOOL isLarge = item.bytes >= kWQMCleanLargeBytes;
        anyLarge = anyLarge || isLarge;
        if (state != WQMCleanCheckOn) all = NO;
        if (isLarge ? state != WQMCleanCheckOn : state != WQMCleanCheckOff) largeOnly = NO;
    }
    _allButton.selected = all;
    _largeButton.selected = largeOnly && !all && anyLarge;
    for (UIButton *button in @[_allButton, _largeButton]) {
        button.enabled = interactive && hasAny;
        [button setNeedsUpdateConfiguration];
    }
    _allButton.accessibilityValue = _allButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
    _largeButton.accessibilityValue = _largeButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
}

#pragma mark Figures

- (void)playEntrance
{
    if (_cleaning || !self.window || WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionRiseIn(_listHeader, 0.56, 0.06);
    WQMMotionRiseIn(_tokens, 0.56, 0.12);
    [_ring drawIn];
}

#pragma mark Cleaning

- (void)setStageText:(NSString *)text ofLabel:(UILabel *)label
{
    if ([label.text isEqualToString:text]) return;
    WQMMotionSwapText(label, ^{ label.text = text; });
}

- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name
{
    _cleaning = YES;
    [_ring hideCompletion];
    // The centre turns from what is picked to what has been freed.
    _centerCaption = WQML(@"CLEAN_FREED", @"已释放");
    [_ring setCenterText:WQMFormatBytes(0) caption:_centerCaption];
    [self setStageText:WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理") ofLabel:_captionLabel];
    [self setStageText:[NSString stringWithFormat:@"1 / %lu", (unsigned long)count] ofLabel:_totalLabel];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
    _ring.accessibilityLabel = WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理");
}

- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name
{
    _totalLabel.text = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)(index + 1), (unsigned long)count];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
}

- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [self drainItems:@[item] freed:freed duration:duration];
}

- (void)drainItems:(NSArray<WQMCleanItem *> *)drained freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [_segmentItems enumerateObjectsUsingBlock:^(NSArray<WQMCleanItem *> *items, NSUInteger index, __unused BOOL *stop) {
        unsigned long long bytes = 0;
        for (WQMCleanItem *item in drained) {
            if ([items indexOfObjectIdenticalTo:item] != NSNotFound) bytes += item.selectedBytes;
        }
        if (!bytes || !self->_ringTotal) return;
        [self->_ring shrinkSegmentAtIndex:index byFraction:(CGFloat)bytes / (CGFloat)self->_ringTotal duration:duration];
    }];
    [_ring setCenterText:WQMFormatBytes(freed) caption:_centerCaption];
}

- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed
{
    [_ring showCompletionAnimated:YES];
    [self setStageText:WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成") ofLabel:_captionLabel];
    [self setStageText:WQMFormatBytes(freed) ofLabel:_totalLabel];
    [self setStageText:[NSString stringWithFormat:WQML(@"CLEAN_STAGE_COUNTS", @"成功 %lu 个 · 失败 %lu 个"),
                        (unsigned long)cleaned, (unsigned long)failed] ofLabel:_countLabel];
    _ring.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成"), WQMFormatBytes(freed)];
}

- (void)endCleaning
{
    if (!_cleaning) return;
    _cleaning = NO;
    [_ring hideCompletion];
    _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
}

@end
