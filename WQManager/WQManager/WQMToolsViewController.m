#import "WQMToolsViewController.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMSparklineView.h"
#import "WQMTheme.h"

/// A round disc with a monochrome symbol, as at the head of the Apps rows.
static UIImageView *WQMToolsChevron(UIFontTextStyle style)
{
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:style scale:UIImageSymbolScaleMedium]]];
    chevron.tintColor = UIColor.tertiaryLabelColor;
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return chevron;
}

/// "+1.20 GB" / "−300 MB" / "0 KB".
static NSString *WQMToolsSignedBytes(long long change)
{
    NSString *sign = change > 0 ? @"+" : change < 0 ? @"−" : @"";
    return [sign stringByAppendingString:WQMFormatBytes((unsigned long long)(change < 0 ? -change : change))];
}

/// Anything tappable on the page: dips under the finger and remembers its tool.
@interface WQMToolControl : UIControl
@property (nonatomic) WQMTool tool;
@end

@implementation WQMToolControl

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

/// One tool on a soft grey capsule: a white disc, its name, a line on what it
/// does, an optional figure in a white capsule and a chevron.
@interface WQMToolRow : WQMToolControl
@end

@implementation WQMToolRow

- (instancetype)initWithTool:(WQMTool)tool
                       title:(NSString *)title
                    subtitle:(NSString *)subtitle
                      symbol:(NSString *)symbol
                       value:(nullable NSString *)value
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.tool = tool;
        self.backgroundColor = WQMSoftFillColor();
        self.layer.cornerRadius = 30;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityLabel = title;
        self.accessibilityValue = value.length ? [NSString stringWithFormat:@"%@，%@", value, subtitle] : subtitle;

        UILabel *name = WQMMakeLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28), UIColor.labelColor, 0);
        name.text = title;
        UILabel *detail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
        detail.text = subtitle;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, detail]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3;
        // The words take the spare width; the figure's capsule stays as tight as its text.
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];

        NSMutableArray<UIView *> *parts = [@[WQMMakeSymbolDisc(48, UIColor.systemBackgroundColor, symbol, 17, UIImageSymbolWeightMedium, NULL), text] mutableCopy];
        if (value.length) {
            UILabel *figure = WQMMakeLabel(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24),
                                            UIColor.labelColor, 1);
            figure.text = value;
            figure.translatesAutoresizingMaskIntoConstraints = NO;
            UIView *pill = [UIView new];
            pill.backgroundColor = UIColor.systemBackgroundColor;
            pill.layer.cornerRadius = 16;
            pill.layer.cornerCurve = kCACornerCurveContinuous;
            [pill addSubview:figure];
            [NSLayoutConstraint activateConstraints:@[
                [figure.topAnchor constraintEqualToAnchor:pill.topAnchor constant:6],
                [figure.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-6],
                [figure.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:11],
                [figure.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-11],
                [pill.heightAnchor constraintGreaterThanOrEqualToConstant:32],
            ]];
            [figure setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [figure setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [pill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [pill setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [parts addObject:pill];
        }
        [parts addObject:WQMToolsChevron(UIFontTextStyleFootnote)];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:parts];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.userInteractionEnabled = NO;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:9],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:9],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:66],
        ]];
    }
    return self;
}

@end

@implementation WQMToolsViewController {
    NSNumber *_change;
    NSArray<NSNumber *> *_samples;
    NSString *_growthName;
    long long _growthAmount;
    NSUInteger _backupCount;
    void (^_handler)(WQMTool tool);
}

- (instancetype)initWithChange:(NSNumber *)change
                       samples:(NSArray<NSNumber *> *)samples
                    growthName:(NSString *)growthName
                  growthAmount:(long long)growthAmount
                   backupCount:(NSUInteger)backupCount
                       handler:(void (^)(WQMTool))handler
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _change = change;
        _samples = [samples copy];
        _growthName = [growthName copy];
        _growthAmount = growthAmount;
        _backupCount = backupCount;
        _handler = [handler copy];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"APP_TOOLS_MENU", @"工具");
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    WQMInstallLeadingTitle(self);

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.accessibilityIdentifier = @"tools.page";
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    UILayoutGuide *content = scroll.contentLayoutGuide;
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],
        [stack.centerXAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
        fill,
    ]];

    [stack addArrangedSubview:[self changesCard]];

    [stack addArrangedSubview:[self sectionLabel:WQML(@"TOOLS_SECTION_SPACE", @"找空间")]];
    [self addRow:[[WQMToolRow alloc] initWithTool:WQMToolLargeFiles
        title:WQML(@"APP_TOOL_LARGE_FILES", @"大文件")
        subtitle:WQML(@"TOOLS_LARGE_FILES_DETAIL", @"找最占地方的文件")
        symbol:@"doc.on.doc" value:nil] to:stack identifier:@"tools.large-files"];
    [self addRow:[[WQMToolRow alloc] initWithTool:WQMToolSearchFiles
        title:WQML(@"APP_TOOL_SEARCH_FILES", @"搜索文件")
        subtitle:WQML(@"TOOLS_SEARCH_DETAIL", @"按文件名搜所有 App")
        symbol:@"magnifyingglass" value:nil] to:stack identifier:@"tools.search"];

    [stack addArrangedSubview:[self sectionLabel:WQML(@"TOOLS_SECTION_DATA", @"管数据")]];
    NSString *backups = _backupCount
        ? [NSString stringWithFormat:WQML(@"TOOLS_BACKUP_COUNT", @"%lu 份"), (unsigned long)_backupCount] : nil;
    [self addRow:[[WQMToolRow alloc] initWithTool:WQMToolBatchBackup
        title:WQML(@"BATCH_BACKUP", @"批量备份")
        subtitle:WQML(@"TOOLS_BATCH_DETAIL", @"一次备份多个 App")
        symbol:@"square.stack.3d.up" value:backups] to:stack identifier:@"tools.batch-backup"];
    [self addRow:[[WQMToolRow alloc] initWithTool:WQMToolSharedData
        title:WQML(@"APP_TOOL_SHARED_DATA", @"App共享容器")
        subtitle:WQML(@"TOOLS_SHARED_DETAIL", @"多个 App 共用的容器")
        symbol:@"shippingbox" value:nil] to:stack identifier:@"tools.shared-data"];
}

#pragma mark Storage changes card

/// One row high: disc, name and "较上次扫描", a small trend line and the
/// change; under it, when an app grew, a line naming it.
- (UIView *)changesCard
{
    WQMToolControl *card = [WQMToolControl new];
    card.tool = WQMToolStorageChanges;
    card.accessibilityIdentifier = @"tools.changes";
    WQMHeroCardView *surface = [WQMHeroCardView new];
    surface.layer.cornerRadius = 24;
    surface.userInteractionEnabled = NO;
    surface.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:surface];

    long long change = _change.longLongValue;
    UIColor *tone = !_change || change == 0 ? UIColor.labelColor
        : change > 0 ? UIColor.systemRedColor : UIColor.systemGreenColor;

    UILabel *name = WQMMakeLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28), UIColor.labelColor, 0);
    name.text = WQML(@"SPACE_CHANGES", @"空间变化");
    UILabel *detail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
    detail.text = _change ? WQML(@"SPACE_CHANGES_SINCE_LAST", @"较上次扫描")
                          : WQML(@"TOOLS_CHANGES_EMPTY", @"再扫描一次就能看到变化");
    name.numberOfLines = 1;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, detail]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 3;
    [text setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh + 1 forAxis:UILayoutConstraintAxisHorizontal];
    [name setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh + 1 forAxis:UILayoutConstraintAxisHorizontal];

    NSMutableArray<UIView *> *parts = [@[WQMMakeSymbolDisc(48, WQMSoftFillColor(), @"chart.line.uptrend.xyaxis", 17, UIImageSymbolWeightMedium, NULL), text] mutableCopy];
    if (_change && _samples.count >= 2) {
        WQMSparklineView *line = [WQMSparklineView new];
        [line setValues:_samples color:change == 0 ? UIColor.secondaryLabelColor : tone];
        line.translatesAutoresizingMaskIntoConstraints = NO;
        // The line gives way first when the row is tight: it may shrink, the words may not.
        NSLayoutConstraint *lineWidth = [line.widthAnchor constraintEqualToConstant:56];
        lineWidth.priority = UILayoutPriorityDefaultLow;
        [NSLayoutConstraint activateConstraints:@[lineWidth, [line.widthAnchor constraintGreaterThanOrEqualToConstant:0],
                                                  [line.heightAnchor constraintEqualToConstant:28]]];
        [line setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [parts addObject:line];
    }
    UILabel *value = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(18, UIFontWeightBold, UIFontTextStyleTitle3, 30)), tone, 1);
    value.adjustsFontSizeToFitWidth = YES;
    value.minimumScaleFactor = 0.75;
    value.text = _change ? WQMToolsSignedBytes(change) : @"—";
    [value setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [value setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [parts addObject:value];
    [parts addObject:WQMToolsChevron(UIFontTextStyleFootnote)];
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:parts];
    head.spacing = 12;
    head.alignment = UIStackViewAlignmentCenter;
    head.userInteractionEnabled = NO;

    UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[head]];
    body.axis = UILayoutConstraintAxisVertical;
    body.spacing = 8;
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:body];
    card.isAccessibilityElement = YES;
    card.accessibilityTraits = UIAccessibilityTraitButton;
    card.accessibilityLabel = name.text;
    card.accessibilityValue = _change ? [NSString stringWithFormat:@"%@ %@", detail.text, value.text] : detail.text;
    if (_growthName.length && _growthAmount > 0) {
        UIView *growth = [self growthLine];
        [body addArrangedSubview:growth];
        // VoiceOver reads the card as one button; the growth line is an action on it.
        __weak typeof(self) weakSelf = self;
        card.accessibilityValue = [NSString stringWithFormat:@"%@，%@", card.accessibilityValue, growth.accessibilityValue];
        card.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
            initWithName:WQML(@"APP_RECENT_GROWTH", @"最近变大")
           actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self && self->_handler) self->_handler(WQMToolRecentGrowth);
            return YES;
        }]];
    }

    [NSLayoutConstraint activateConstraints:@[
        [surface.topAnchor constraintEqualToAnchor:card.topAnchor],
        [surface.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [surface.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [surface.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [body.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [body.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:10],
        [body.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [body.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
    ]];
    [card addTarget:self action:@selector(toolTapped:) forControlEvents:UIControlEventTouchUpInside];
    return card;
}

/// "社交 变大最多  +820 MB ›" on a soft grey capsule inside the card.
- (UIView *)growthLine
{
    WQMToolControl *line = [WQMToolControl new];
    line.tool = WQMToolRecentGrowth;
    line.accessibilityIdentifier = @"tools.recent-growth";
    line.backgroundColor = WQMSoftFillColor();
    line.layer.cornerRadius = 19;
    line.layer.cornerCurve = kCACornerCurveContinuous;

    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightBold]]];
    arrow.tintColor = UIColor.systemRedColor;
    arrow.contentMode = UIViewContentModeCenter;
    arrow.backgroundColor = UIColor.systemBackgroundColor;
    arrow.layer.cornerRadius = 13;
    arrow.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[arrow.widthAnchor constraintEqualToConstant:26],
                                              [arrow.heightAnchor constraintEqualToConstant:26]]];
    UILabel *who = WQMMakeLabel(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24), UIColor.labelColor, 1);
    who.text = [NSString stringWithFormat:WQML(@"SPACE_CHANGES_TOP_APP", @"%@ 变大最多"), _growthName];
    who.lineBreakMode = NSLineBreakByTruncatingMiddle;
    UILabel *amount = WQMMakeLabel(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24),
                                    UIColor.systemRedColor, 1);
    amount.text = WQMToolsSignedBytes(_growthAmount);
    [amount setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [amount setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[arrow, who, amount, WQMToolsChevron(UIFontTextStyleCaption1)]];
    stack.spacing = 8;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.userInteractionEnabled = NO;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [line addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:line.topAnchor constant:6],
        [stack.leadingAnchor constraintEqualToAnchor:line.leadingAnchor constant:6],
        [stack.trailingAnchor constraintEqualToAnchor:line.trailingAnchor constant:-12],
        [stack.bottomAnchor constraintEqualToAnchor:line.bottomAnchor constant:-6],
        [line.heightAnchor constraintGreaterThanOrEqualToConstant:38],
    ]];
    line.isAccessibilityElement = YES;
    line.accessibilityTraits = UIAccessibilityTraitButton;
    line.accessibilityLabel = WQML(@"APP_RECENT_GROWTH", @"最近变大");
    line.accessibilityValue = [NSString stringWithFormat:@"%@ %@", who.text, amount.text];
    [line addTarget:self action:@selector(toolTapped:) forControlEvents:UIControlEventTouchUpInside];
    return line;
}

#pragma mark Rows

- (void)addRow:(WQMToolRow *)row to:(UIStackView *)stack identifier:(NSString *)identifier
{
    row.accessibilityIdentifier = identifier;
    [row addTarget:self action:@selector(toolTapped:) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:row];
}

/// Same size and weight as "工具" and "应用列表" on the Apps screen, flush with the cards.
- (UIView *)sectionLabel:(NSString *)text
{
    UILabel *label = WQMMakeLabel(WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34), UIColor.labelColor, 0);
    label.text = text;
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
    wrap.layoutMarginsRelativeArrangement = YES;
    wrap.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(18, 0, 4, 0);
    return wrap;
}

- (void)toolTapped:(WQMToolControl *)control
{
    if (_handler) _handler(control.tool);
}

@end
