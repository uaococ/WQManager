#import "WQMAppsSummaryView.h"
#import "WQMLanguageManager.h"
#import "WQMSegmentBarView.h"
#import "WQMTheme.h"

/// Colours of the bar segments: the three largest apps, the other apps, and
/// everything else in use.
static NSArray<UIColor *> *WQMAppsSegmentColors(void)
{
    return @[
        [UIColor colorWithRed:1.00 green:0.35 blue:0.12 alpha:1],
        [UIColor colorWithRed:0.69 green:0.29 blue:1.00 alpha:1],
        [UIColor colorWithRed:0.24 green:0.55 blue:1.00 alpha:1],
        [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            return traits.userInterfaceStyle == UIUserInterfaceStyleDark
                ? [UIColor colorWithWhite:0.78 alpha:1] : [UIColor colorWithWhite:0.17 alpha:1];
        }],
        UIColor.systemGray3Color,
    ];
}

/// "39.44 GB" as a bold number and a grey unit.
static NSAttributedString *WQMAppsSizeText(NSString *formatted, UIFont *numberFont, UIFont *unitFont)
{
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: UIColor.labelColor,
        NSKernAttributeName: @(-0.6)}]];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
            attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    return text;
}

/// "440.29 / 994.66 GB": the unit once when both share it.
static NSString *WQMAppsUsedOfTotal(unsigned long long used, unsigned long long total)
{
    NSString *usedText = WQMFormatBytes(used), *totalText = WQMFormatBytes(total);
    NSRange usedSpace = [usedText rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSRange totalSpace = [totalText rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    if (usedSpace.location != NSNotFound && totalSpace.location != NSNotFound &&
        [[usedText substringFromIndex:usedSpace.location] isEqualToString:[totalText substringFromIndex:totalSpace.location]]) {
        usedText = [usedText substringToIndex:usedSpace.location];
    }
    return [NSString stringWithFormat:@"%@ / %@", usedText, totalText];
}

/// A tappable chip in the Tools row: an icon on a disc, a headline and a line
/// under it, on the plain white surface.
@implementation WQMAppsTile {
    UIImageView *_disc;
}

- (instancetype)initWithSymbol:(NSString *)symbol
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.layer.cornerRadius = 20;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;


        _disc = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]]];
        _disc.tintColor = UIColor.labelColor;
        _disc.contentMode = UIViewContentModeCenter;
        _disc.layer.cornerRadius = 16;
        _disc.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_disc.widthAnchor constraintEqualToConstant:32],
                                                  [_disc.heightAnchor constraintEqualToConstant:32]]];
        [_disc setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_disc setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _titleLabel = [UILabel new];
        _titleLabel.textColor = UIColor.labelColor;
        // No shrink-to-fit: every tile's title and detail show at the same
        // size. The left column is wider so the long titles fit as-is.
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel = [UILabel new];
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts]];
        row.spacing = 6;
        row.alignment = UIStackViewAlignmentCenter;
        row.userInteractionEnabled = NO;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        ]];
        [self updateFonts];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMAppsTile *tile, __unused UITraitCollection *previous) { [tile updateColors]; }];
        [self updateColors];
    }
    return self;
}

- (void)updateFonts
{
    _titleLabel.font = WQMMotionTabularFont(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
    _detailLabel.font = WQMScaledFont(10.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
}

- (void)updateColors
{
    self.layer.borderColor = [WQMHairlineColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    self.backgroundColor = UIColor.systemBackgroundColor;
    _disc.backgroundColor = WQMSoftFillColor();
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

@implementation WQMAppsSummaryView {
    UIStackView *_outer;
    UIView *_card;
    UILabel *_captionLabel;
    UILabel *_usedLabel;
    WQMSegmentBarView *_storageBar;
    UILabel *_statusLabel;
    NSString *_deviceText;
    UIStackView *_figureRow;
    UIImageView *_changeIcon;
    UILabel *_changeLabel;
    UIStackView *_tiles;
    WQMStorageSplit _split;
    BOOL _entered;
    WQMMotionCounter *_usedCounter;
    double _usedShown;
    double _usedTarget;
    unsigned long long _appDataTotal;
    NSUInteger _appCount;
    CFTimeInterval _statusSwappedAt;
    BOOL _scanMotion;
    CAGradientLayer *_glint;
    NSUInteger _glintGeneration;
    BOOL _cardCollapsed;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _continuousScanMotion = YES;
        _usedCounter = [WQMMotionCounter new];
        _usedTarget = -1;
        [self buildStorageCard];
        [self buildTools];

        _outer = [[UIStackView alloc] initWithArrangedSubviews:@[_card, _tiles]];
        _outer.axis = UILayoutConstraintAxisVertical;
        _outer.spacing = 12;
        [_outer setCustomSpacing:12 afterView:_card];
        [_outer setCustomSpacing:22 afterView:_tiles];
        _outer.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_outer];
        NSLayoutConstraint *fill = [_outer.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_outer.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [_outer.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_outer.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
        ]];
        [self updateForContentSize];
    }
    return self;
}

#pragma mark Storage card

- (void)buildStorageCard
{
    _card = [WQMHeroCardView new];
    _card.layer.cornerRadius = 24;

    _captionLabel = [UILabel new];
    _captionLabel.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    _captionLabel.textColor = UIColor.secondaryLabelColor;
    _captionLabel.numberOfLines = 0;
    _captionLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _usedLabel = [UILabel new];
    _usedLabel.numberOfLines = 0;
    _usedLabel.accessibilityIdentifier = @"apps.storage.usage";
    [_usedLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];

    // Storage changes: the chart icon and signed figure sit right behind
    // the big number instead of in their own tile below.
    _changeButton = [UIControl new];
    _changeButton.isAccessibilityElement = YES;
    _changeButton.accessibilityTraits = UIAccessibilityTraitButton;
    _changeButton.accessibilityIdentifier = @"apps.tile.app-data";
    _changeIcon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"chart.line.uptrend.xyaxis"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15
                                                                             weight:UIImageSymbolWeightSemibold]]];
    _changeIcon.tintColor = UIColor.labelColor;
    _changeIcon.contentMode = UIViewContentModeCenter;
    [_changeIcon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_changeIcon setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    _changeLabel = [UILabel new];
    _changeLabel.font = WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
    _changeLabel.adjustsFontSizeToFitWidth = YES;
    _changeLabel.minimumScaleFactor = 0.7;
    // Manual layout, not a stack: the red figure aligns by baseline with
    // the big figure, and the icon's bottom sits on that baseline. Frame
    // bottoms do not work here — a label's frame extends below its
    // baseline by the font's descender, more for the big figure than
    // for the small one, so bottom-aligned frames put the red figure
    // visibly below the big number.
    UIView *changeRow = [UIView new];
    changeRow.userInteractionEnabled = NO;
    changeRow.translatesAutoresizingMaskIntoConstraints = NO;
    _changeIcon.translatesAutoresizingMaskIntoConstraints = NO;
    _changeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [changeRow addSubview:_changeIcon];
    [changeRow addSubview:_changeLabel];
    [_changeButton addSubview:changeRow];
    [NSLayoutConstraint activateConstraints:@[
        [_changeIcon.leadingAnchor constraintEqualToAnchor:changeRow.leadingAnchor],
        [_changeIcon.bottomAnchor constraintEqualToAnchor:_changeLabel.firstBaselineAnchor],
        [_changeIcon.topAnchor constraintGreaterThanOrEqualToAnchor:changeRow.topAnchor],
        [_changeLabel.leadingAnchor constraintEqualToAnchor:_changeIcon.trailingAnchor constant:6],
        [_changeLabel.trailingAnchor constraintEqualToAnchor:changeRow.trailingAnchor],
        [_changeLabel.topAnchor constraintEqualToAnchor:changeRow.topAnchor],
        [_changeLabel.bottomAnchor constraintEqualToAnchor:changeRow.bottomAnchor],
        [changeRow.topAnchor constraintGreaterThanOrEqualToAnchor:_changeButton.topAnchor],
        [changeRow.bottomAnchor constraintLessThanOrEqualToAnchor:_changeButton.bottomAnchor],
        [changeRow.leadingAnchor constraintEqualToAnchor:_changeButton.leadingAnchor],
        [changeRow.trailingAnchor constraintEqualToAnchor:_changeButton.trailingAnchor],
    ]];

    // The big figure itself is a button: tapping it opens Large Files.
    _usedButton = [UIControl new];
    _usedButton.isAccessibilityElement = YES;
    _usedButton.accessibilityTraits = UIAccessibilityTraitButton;
    _usedButton.accessibilityIdentifier = @"apps.large-files";
    _usedButton.accessibilityLabel = WQML(@"APP_TOOL_LARGE_FILES", @"大文件");
    _usedLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _usedLabel.userInteractionEnabled = NO;
    [_usedButton addSubview:_usedLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_usedLabel.topAnchor constraintEqualToAnchor:_usedButton.topAnchor],
        [_usedLabel.leadingAnchor constraintEqualToAnchor:_usedButton.leadingAnchor],
        [_usedLabel.trailingAnchor constraintEqualToAnchor:_usedButton.trailingAnchor],
        [_usedLabel.bottomAnchor constraintEqualToAnchor:_usedButton.bottomAnchor],
    ]];
    UIStackView *usedRow = [[UIStackView alloc] initWithArrangedSubviews:@[_usedButton, _changeButton]];
    usedRow.spacing = 12;
    // The change figure sits on the big figure's baseline row, bottom
    // aligned with it instead of centred against it.
    usedRow.alignment = UIStackViewAlignmentBottom;
    UIStackView *figure = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, usedRow]];
    figure.axis = UILayoutConstraintAxisVertical;

    _figureRow = [[UIStackView alloc] initWithArrangedSubviews:@[figure]];
    _figureRow.alignment = UIStackViewAlignmentCenter;

    _storageBar = [WQMSegmentBarView new];
    // One small line under the bar: how full the device is, then where the index stands.
    _statusLabel = [UILabel new];
    _statusLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    _statusLabel.textColor = UIColor.tertiaryLabelColor;
    _statusLabel.numberOfLines = 0;
    _statusLabel.accessibilityIdentifier = @"apps.storage.status";

    UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[_figureRow, _storageBar, _statusLabel]];
    body.axis = UILayoutConstraintAxisVertical;
    body.spacing = 8;
    [body setCustomSpacing:7 afterView:_storageBar];
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [_card addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [body.topAnchor constraintEqualToAnchor:_card.topAnchor constant:14],
        [body.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:16],
        [body.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-16],
        [body.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-14],
        // Baseline to baseline, so the red figure's visible bottom is
        // level with the big number's. Activated here, once both labels
        // share the card as a common ancestor.
        [_changeLabel.firstBaselineAnchor constraintEqualToAnchor:_usedLabel.firstBaselineAnchor],
    ]];
}

- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    BOOL first = !_split.valid && split.valid;
    _split = split;
    _deviceText = split.valid
        ? [NSString stringWithFormat:WQML(@"APP_DEVICE_USED_SHORT", @"%@ 已用 %@"),
           UIDevice.currentDevice.model, WQMAppsUsedOfTotal(split.used, split.total)]
        : WQML(@"APP_STORAGE_UNKNOWN", @"存储容量未知");
    NSString *deviceSpoken = split.valid
        ? [NSString stringWithFormat:@"%@，%@",
           [NSString stringWithFormat:WQML(@"APP_STORAGE_USED", @"已用 %@，共 %@"),
            WQMFormatBytes(split.used), WQMFormatBytes(split.total)],
           [NSString stringWithFormat:WQML(@"APP_STORAGE_PERCENT_A11Y", @"已使用 %ld%%"), (long)split.percentUsed]]
        : _deviceText;
    [self updateAppDataText];
    [_storageBar setFractions:fractions colors:WQMAppsSegmentColors()];
    if (animated && first) WQMMotionReveal(_storageBar, 0.9, 0);

    NSString *line = status ?: @"";
    if (stale && line.length) {
        line = [NSString stringWithFormat:WQML(@"APP_INDEX_STALE_HINT_FORMAT", @"%@ · 下拉可重试"), line];
    }
    UILabel *statusLabel = _statusLabel;
    UIColor *statusColor = stale ? WQMTheme.dangerColor : UIColor.tertiaryLabelColor;
    // "iPhone 已用 434.76 / 994.66 GB · App 索引 · 2 分钟前更新": the device part a step darker.
    NSMutableAttributedString *merged = [[NSMutableAttributedString alloc] initWithString:_deviceText ?: @""
        attributes:@{NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    if (line.length) {
        [merged appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:line]
            attributes:@{NSForegroundColorAttributeName: statusColor}]];
    }
    [merged addAttribute:NSFontAttributeName value:statusLabel.font range:NSMakeRange(0, merged.length)];
    NSString *spoken = line.length ? [NSString stringWithFormat:@"%@，%@", deviceSpoken, line] : deviceSpoken;
    void (^apply)(void) = ^{
        statusLabel.attributedText = merged;
        statusLabel.accessibilityLabel = spoken;
    };
    // A scan reports many times a second: the text slides only when the last slide has had its time.
    BOOL slides = animated && !statusLabel.isHidden && line.length && statusLabel.text.length &&
        ![merged.string isEqualToString:statusLabel.text] && CACurrentMediaTime() - _statusSwappedAt > 0.35;
    if (slides) {
        _statusSwappedAt = CACurrentMediaTime();
        WQMMotionSwapText(statusLabel, apply);
    } else {
        apply();
    }
    _statusLabel.hidden = merged.length == 0;

    [self setScanMotion:scanning && animated && self.continuousScanMotion];
}

#pragma mark Scan motion

/// A glint crosses the storage bar for as long as a scan runs.
- (void)setScanMotion:(BOOL)on
{
    if (on) {
        _scanMotion = YES;
        [self startGlint];
        return;
    }
    if (!_scanMotion) return;
    _scanMotion = NO;
    [self stopGlint];
}

- (void)startGlint
{
    if (_glint.superlayer && [_glint animationForKey:@"wqm.sweep"]) return;
    CGRect bounds = _storageBar.bounds;
    if (bounds.size.width <= 0) return;
    _glintGeneration++;
    if (!_glint) {
        _glint = [CAGradientLayer layer];
        _glint.startPoint = CGPointMake(0, 0.5);
        _glint.endPoint = CGPointMake(1, 0.5);
        _glint.zPosition = 10;
    }
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *light = [UIColor colorWithWhite:1 alpha:dark ? 0.35 : 0.8];
    _glint.colors = @[(id)[light colorWithAlphaComponent:0].CGColor, (id)light.CGColor,
                      (id)[light colorWithAlphaComponent:0].CGColor];
    CGFloat width = bounds.size.width * 0.4;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glint.frame = CGRectMake(-width, 0, width, bounds.size.height);
    _glint.opacity = 1;
    [_glint removeAllAnimations];
    [_storageBar.layer addSublayer:_glint];
    [CATransaction commit];
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"position.x"];
    sweep.fromValue = @(-width / 2);
    sweep.toValue = @(bounds.size.width + width / 2);
    sweep.duration = 1.1;
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_glint addAnimation:sweep forKey:@"wqm.sweep"];
}

- (void)stopGlint
{
    CAGradientLayer *glint = _glint;
    if (!glint.superlayer) return;
    NSUInteger generation = _glintGeneration;
    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && self->_glintGeneration != generation) return;   // A new scan took it back.
        [glint removeAllAnimations];
        [glint removeFromSuperlayer];
    }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.duration = 0.25;
    glint.opacity = 0;
    [glint addAnimation:fade forKey:@"wqm.fade"];
    [CATransaction commit];
}

#pragma mark Figures

/// All app data: straight to its value, or counting there from what is on screen.
- (void)showUsedAnimated:(BOOL)animated
{
    double target = (double)_appDataTotal;
    if (target == _usedTarget && _usedCounter.running) return;   // Already on its way there.
    _usedTarget = target;
    if (!animated || target <= 0 || target == _usedShown) {
        [_usedCounter stop];
        _usedShown = target;
        [self showUsedBytes:target];
        return;
    }
    double from = _usedShown;
    __weak typeof(self) weakSelf = self;
    [_usedCounter countFrom:from to:target duration:from > 0 ? 0.65 : 0.9 update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_usedShown = value;
        [self showUsedBytes:value];
    }];
}

- (void)updateUsedText
{
    [self showUsedBytes:_usedCounter.running ? _usedShown : (double)_appDataTotal];
}

- (void)showUsedBytes:(double)bytes
{
    if (bytes >= 1) {
        _usedLabel.attributedText = WQMAppsSizeText(WQMFormatBytes((unsigned long long)bytes),
            WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56)),
            WQMScaledFont(24, UIFontWeightSemibold, UIFontTextStyleTitle2, 40));
    } else {
        _usedLabel.attributedText = [[NSAttributedString alloc] initWithString:@"—" attributes:@{
            NSFontAttributeName: WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56),
            NSForegroundColorAttributeName: UIColor.labelColor}];
    }
}

/// "6 个 App · 占已用 7%" over the figure, and what VoiceOver reads for it.
- (void)updateAppDataText
{
    NSString *caption;
    if (_appCount && _split.valid && _split.used) {
        long percent = MAX(1L, (long)llround((double)_split.apps * 100.0 / (double)_split.used));
        caption = [NSString stringWithFormat:WQML(@"APP_DATA_CAPTION", @"%lu 个 App · 占已用 %ld%%"),
                   (unsigned long)_appCount, percent];
    } else if (_appCount) {
        caption = [NSString stringWithFormat:WQML(@"APP_DATA_CAPTION_COUNT", @"%lu 个 App"), (unsigned long)_appCount];
    } else {
        caption = WQML(@"APP_DATA_CAPTION_EMPTY", @"还没有扫描结果");
    }
    // "App 数据 · 5 个 App · 占已用 8%": the card's name leads its own caption.
    UIFont *captionFont = _captionLabel.font;
    NSMutableAttributedString *captionText = [[NSMutableAttributedString alloc]
        initWithString:WQML(@"APP_DATA_TILE", @"App 数据")
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:captionFont.pointSize weight:UIFontWeightSemibold],
                         NSForegroundColorAttributeName: UIColor.labelColor}];
    [captionText appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:caption]
        attributes:@{NSFontAttributeName: captionFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _captionLabel.attributedText = captionText;
    _usedLabel.accessibilityLabel = WQML(@"APP_DATA_TILE", @"App 数据");
    _usedLabel.accessibilityValue = [NSString stringWithFormat:@"%@，%@",
                                     _appDataTotal ? WQMFormatBytes(_appDataTotal) : @"—", caption];
    _usedButton.accessibilityValue = _usedLabel.accessibilityValue;
}

#pragma mark Tools

- (void)buildTools
{
    _appSharedTile = [[WQMAppsTile alloc] initWithSymbol:@"shippingbox"];
    _appSharedTile.accessibilityIdentifier = @"apps.tile.app-shared";
    _appSharedTile.titleLabel.text = WQML(@"APP_TOOL_SHARED_DATA_HOME", @"应用共享容器");
    _appSharedTile.detailLabel.text = @"AppGroup";
    _appSharedTile.accessibilityLabel = WQML(@"APP_TOOL_SHARED_DATA_HOME", @"应用共享容器");
    _appSharedTile.accessibilityValue = @"AppGroup";
    _searchFilesTile = [[WQMAppsTile alloc] initWithSymbol:@"magnifyingglass"];
    _searchFilesTile.accessibilityIdentifier = @"apps.tile.search-files";
    _searchFilesTile.titleLabel.text = WQML(@"APP_TOOL_SEARCH_FILES", @"搜索文件");
    _searchFilesTile.detailLabel.text = WQML(@"SEARCH_FILES_DETAIL", @"按文件名搜索");
    _searchFilesTile.accessibilityLabel = WQML(@"APP_TOOL_SEARCH_FILES", @"搜索文件");
    _searchFilesTile.accessibilityValue = WQML(@"SEARCH_FILES_DETAIL", @"按文件名搜索");
    _favoritesTile = [[WQMAppsTile alloc] initWithSymbol:@"star"];
    _favoritesTile.accessibilityIdentifier = @"apps.tile.favorites";
    _favoritesTile.titleLabel.text = WQML(@"FAVORITE_PATHS", @"常用路径");
    _favoritesTile.detailLabel.text = WQML(@"FAVORITE_PATHS_DETAIL", @"收藏的文件夹");
    _favoritesTile.accessibilityLabel = WQML(@"FAVORITE_PATHS", @"常用路径");
    _favoritesTile.accessibilityValue = WQML(@"FAVORITE_PATHS_DETAIL", @"收藏的文件夹");

    _systemGroupTile = [[WQMAppsTile alloc] initWithSymbol:@"lock.shield"];
    _systemGroupTile.accessibilityIdentifier = @"apps.tile.system-group";
    _systemGroupTile.titleLabel.text = WQML(@"SYSTEM_GROUP", @"系统共享容器");
    _systemGroupTile.detailLabel.text = @"SystemGroup";
    _systemGroupTile.accessibilityLabel = WQML(@"SYSTEM_GROUP", @"系统共享容器");
    _systemGroupTile.accessibilityValue = @"SystemGroup";
    _goToPathTile = [[WQMAppsTile alloc] initWithSymbol:@"folder"];
    _goToPathTile.accessibilityIdentifier = @"apps.tile.go-to-path";
    _goToPathTile.titleLabel.text = WQML(@"GO_TO_PATH", @"前往路径");
    _goToPathTile.detailLabel.text = WQML(@"GO_TO_PATH_DETAIL", @"输入路径打开");
    _goToPathTile.accessibilityLabel = WQML(@"GO_TO_PATH", @"前往路径");
    _goToPathTile.accessibilityValue = WQML(@"GO_TO_PATH_DETAIL", @"输入路径打开");
    _batchBackupTile = [[WQMAppsTile alloc] initWithSymbol:@"square.stack.3d.up"];
    _batchBackupTile.accessibilityIdentifier = @"apps.tile.batch-backup";
    _batchBackupTile.titleLabel.text = WQML(@"BATCH_BACKUP", @"批量备份");
    _batchBackupTile.detailLabel.text = WQML(@"BATCH_BACKUP_DETAIL", @"一次备份多个");
    _batchBackupTile.accessibilityLabel = WQML(@"BATCH_BACKUP", @"批量备份");
    _batchBackupTile.accessibilityValue = WQML(@"BATCH_BACKUP_DETAIL", @"一次备份多个");

    // Two rows of three, in the order chosen on the home screen. The
    // left column (应用共享容器 / 系统共享容器, the long titles) is only
    // slightly wider than the other two, so the right-hand details fit
    // whole and no tile is left with a band of empty space.
    UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_appSharedTile, _searchFilesTile, _favoritesTile]];
    topRow.spacing = 8;
    topRow.alignment = UIStackViewAlignmentCenter;
    UIStackView *bottomRow = [[UIStackView alloc] initWithArrangedSubviews:@[_systemGroupTile, _batchBackupTile, _goToPathTile]];
    bottomRow.spacing = 8;
    bottomRow.alignment = UIStackViewAlignmentCenter;
    _tiles = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, bottomRow]];
    _tiles.axis = UILayoutConstraintAxisVertical;
    _tiles.spacing = 8;
    _tiles.alignment = UIStackViewAlignmentFill;
    [_systemGroupTile.widthAnchor constraintEqualToAnchor:_appSharedTile.widthAnchor].active = YES;
    for (WQMAppsTile *tile in @[_searchFilesTile, _favoritesTile, _goToPathTile, _batchBackupTile]) {
        // 0.96 / 1.08 of the left column: left ~8% wider than an equal
        // third, the rest ~4% narrower.
        [tile.widthAnchor constraintEqualToAnchor:_appSharedTile.widthAnchor
                                       multiplier:0.96 / 1.08].active = YES;
    }
    for (WQMAppsTile *tile in @[_searchFilesTile, _favoritesTile, _systemGroupTile, _goToPathTile, _batchBackupTile]) {
        [tile.heightAnchor constraintEqualToAnchor:_appSharedTile.heightAnchor].active = YES;
    }
    [self setAppData:0 appCount:0];
    [self setChange:nil];
}

- (void)setAppData:(unsigned long long)total appCount:(NSUInteger)count
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    _appDataTotal = total;
    _appCount = count;
    [self showUsedAnimated:animated];
    [self updateAppDataText];
}

- (void)setChange:(NSNumber *)delta
{
    long long change = delta.longLongValue;
    // Only the figure: no "空间变化 · …" line under it. The name stays as the
    // accessibility label, and no comparable scan yet reads as a dash.
    NSString *headline;
    UIColor *tone = UIColor.labelColor;
    if (!delta) {
        headline = @"—";
    } else if (change == 0) {
        headline = WQMFormatBytes(0);
    } else {
        NSString *sign = change > 0 ? @"+" : @"−";
        headline = [sign stringByAppendingString:WQMFormatBytes((unsigned long long)(change < 0 ? -change : change))];
        tone = change > 0 ? UIColor.systemRedColor : UIColor.systemGreenColor;
    }
    _changeLabel.text = headline;
    _changeLabel.textColor = tone;
    _changeButton.accessibilityLabel = WQML(@"SPACE_CHANGES", @"空间变化");
    _changeButton.accessibilityValue = !delta ? WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描")
                                              : headline;
}

- (void)playEntrance
{
    if (_entered) return;
    _entered = YES;
    if (!self.window || WQMTheme.shouldReduceMotion) return;
    NSMutableArray<UIView *> *pieces = [@[_card, _tiles] mutableCopy];
    [pieces enumerateObjectsUsingBlock:^(UIView *piece, NSUInteger index, __unused BOOL *stop) {
        WQMMotionRiseIn(piece, 0.56, MIN(index, 4) * 0.06);
    }];
    if (_appDataTotal) {
        _usedShown = 0;
        _usedTarget = -1;
        [self showUsedAnimated:YES];
    }
    if (_split.valid) WQMMotionReveal(_storageBar, 0.9, 0.12);
}

- (void)updateForContentSize
{
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    for (UIView *row in _tiles.arrangedSubviews) {
        if ([row isKindOfClass:UIStackView.class])
            ((UIStackView *)row).axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    }
    _tiles.alignment = UIStackViewAlignmentFill;
    // Fonts built from UIFontMetrics are fixed at creation: rebuild them.
    _captionLabel.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    _statusLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    [_systemGroupTile updateFonts];
    [_favoritesTile updateFonts];
    [_appSharedTile updateFonts];
    _changeLabel.font = WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
    [_goToPathTile updateFonts];
    [self updateAppDataText];
    [self updateUsedText];
    [self setNeedsLayout];
}

- (BOOL)isCardCollapsed
{
    return _cardCollapsed;
}

- (void)setCardCollapsed:(BOOL)collapsed
{
    if (_cardCollapsed == collapsed) return;
    _cardCollapsed = collapsed;
    // Hidden arranged subviews drop out of the stack's layout but stay in place,
    // so coming back from a search shows the same card without rebuilding it.
    for (UIView *view in @[_card, _tiles]) {
        view.hidden = collapsed;
        view.accessibilityElementsHidden = collapsed;
    }
    [self setNeedsLayout];
}

@end
