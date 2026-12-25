#import "WQMLegalViewController.h"
#import "WQMConsentStore.h"
#import "WQMLanguageManager.h"
#import "WQMTextDocumentViewController.h"
#import "WQMTheme.h"

/// Secondary text on these screens is a little darker than the app-wide gray so
/// it meets 4.5:1 on the light canvas (0.42 on 0.95 ≈ 4.8:1; dark stays at 0.64).
static UIColor *WQMLegalSecondaryColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [UIColor colorWithWhite:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.64 : 0.42 alpha:1.0];
    }];
}

static UIColor *WQMLegalToneColor(WQMDisclaimerPointTone tone)
{
    switch (tone) {
        case WQMDisclaimerPointToneRed: return UIColor.systemRedColor;
        case WQMDisclaimerPointToneOrange: return UIColor.systemOrangeColor;
        case WQMDisclaimerPointToneBlue: return UIColor.systemBlueColor;
        case WQMDisclaimerPointToneIndigo: return UIColor.systemIndigoColor;
        case WQMDisclaimerPointToneGreen: return UIColor.systemGreenColor;
        case WQMDisclaimerPointToneTeal: return UIColor.systemTealColor;
        case WQMDisclaimerPointTonePurple: return UIColor.systemPurpleColor;
    }
    return UIColor.systemGrayColor;
}

static BOOL WQMLegalAccessibilitySize(UITraitCollection *traits)
{
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

/// The text style's current size at another weight. Callers rebuild on
/// text-size changes, so the size follows Dynamic Type.
static UIFont *WQMLegalFont(UIFontTextStyle style, UIFontWeight weight)
{
    UIFont *base = [UIFont preferredFontForTextStyle:style];
    return [UIFont systemFontOfSize:base.pointSize weight:weight];
}

/// Plain text with **marked** phrases set semibold.
static NSAttributedString *WQMLegalMarkedText(NSString *text, UIFont *font, UIColor *color)
{
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    UIFont *bold = [UIFont systemFontOfSize:font.pointSize weight:UIFontWeightSemibold];
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@"**"];
    for (NSUInteger index = 0; index < parts.count; index++) {
        if (!parts[index].length) continue;
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:parts[index] attributes:@{
            NSFontAttributeName: index % 2 == 1 ? bold : font,
            NSForegroundColorAttributeName: color,
        }]];
    }
    return result;
}

static NSString *WQMLegalPlainText(NSString *text)
{
    return [text stringByReplacingOccurrencesOfString:@"**" withString:@""];
}

/// Fades from clear at the top to the canvas color, so text that scrolls under
/// the pinned agreement does not compete with it. The system's soft scroll
/// edge alone leaves the points readable through the small print.
@interface WQMLegalFadeView : UIView
@end

@implementation WQMLegalFadeView

+ (Class)layerClass
{
    return CAGradientLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        ((CAGradientLayer *)self.layer).locations = @[@0, @0.26];
        [self updateColors];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withTarget:self action:@selector(updateColors)];
    }
    return self;
}

- (void)updateColors
{
    UIColor *canvas = [WQMTheme.canvasColor resolvedColorWithTraitCollection:self.traitCollection];
    ((CAGradientLayer *)self.layer).colors = @[(id)[canvas colorWithAlphaComponent:0].CGColor, (id)canvas.CGColor];
}

@end

#pragma mark - Full terms

/// Every item of the disclaimer, grouped like Settings. Shown in a sheet from
/// the consent screen, which itself only lists the key points.
@interface WQMLegalTermsViewController : UITableViewController
@end

@implementation WQMLegalTermsViewController {
    NSArray<WQMDisclaimerSection *> *_sections;
    NSString *_note;
}

static NSString *const kWQMLegalTermsCell = @"cell";

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"LEGAL_TERMS_TITLE", @"完整条款");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                           target:self action:@selector(close)];
    close.accessibilityIdentifier = @"legal.terms.close";
    self.navigationItem.rightBarButtonItem = close;
    self.tableView.accessibilityIdentifier = @"legal.terms";
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:kWQMLegalTermsCell];

    NSMutableArray<WQMDisclaimerSection *> *sections = [NSMutableArray new];
    NSMutableArray<NSString *> *notes = [NSMutableArray new];
    for (WQMDisclaimerSection *section in [WQMConsentStore disclaimerSections]) {
        if (section.kind == WQMDisclaimerSectionKindNote) {
            for (NSString *item in section.items) [notes addObject:WQMLegalPlainText(item)];
        } else {
            [sections addObject:section];
        }
    }
    _sections = sections;
    _note = [notes componentsJoinedByString:@"\n"];
    // Cells carry attributed text resolved at a given size.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class, UITraitUserInterfaceStyle.class]
                       withTarget:self.tableView
                           action:@selector(reloadData)];
}

- (void)close
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)isLinkSection:(NSInteger)section
{
    return section == (NSInteger)_sections.count;
}

- (NSInteger)numberOfSectionsInTableView:(__unused UITableView *)tableView
{
    return (NSInteger)_sections.count + 1;
}

- (NSInteger)tableView:(__unused UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return [self isLinkSection:section] ? 1 : (NSInteger)_sections[(NSUInteger)section].items.count;
}

- (NSString *)tableView:(__unused UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if ([self isLinkSection:section]) return nil;
    WQMDisclaimerSection *group = _sections[(NSUInteger)section];
    return group.kind == WQMDisclaimerSectionKindWarning ? WQML(@"LEGAL_RISK", @"重要风险") : group.title;
}

- (NSString *)tableView:(__unused UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return section == (NSInteger)_sections.count - 1 ? _note : nil;
}

/// A white symbol on a rounded square, like the icons in Settings.
- (UIImage *)badgeWithSymbol:(NSString *)symbol color:(UIColor *)color
{
    CGFloat side = 30;
    UIColor *fill = [color resolvedColorWithTraitCollection:self.traitCollection];
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    UIImage *glyph = [[UIImage systemImageNamed:symbol withConfiguration:configuration]
                      imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [fill setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, side, side) cornerRadius:7.5] fill];
        CGSize size = glyph.size;
        [glyph drawInRect:CGRectMake((side - size.width) / 2, (side - size.height) / 2, size.width, size.height)];
    }];
}

- (UIImage *)badgeForSection:(WQMDisclaimerSection *)section row:(NSUInteger)row
{
    NSArray<NSArray *> *badges = nil;
    if (section.kind == WQMDisclaimerSectionKindUserDuty) {
        badges = @[@[@"archivebox.fill", UIColor.systemBlueColor], @[@"xmark.app.fill", UIColor.systemIndigoColor],
                   @[@"checklist", UIColor.systemGreenColor], @[@"square.stack.3d.up.fill", UIColor.systemTealColor]];
    } else {
        badges = @[@[@"key.fill", UIColor.systemPurpleColor], @[@"nosign", UIColor.systemGrayColor]];
    }
    NSArray *badge = row < badges.count ? badges[row] : @[@"circle.fill", UIColor.systemGrayColor];
    return [self badgeWithSymbol:badge[0] color:badge[1]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kWQMLegalTermsCell forIndexPath:indexPath];
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    UIBackgroundConfiguration *background = [UIBackgroundConfiguration listCellConfiguration];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessibilityIdentifier = nil;
    cell.accessibilityLabel = nil;
    UIFont *body = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];

    if ([self isLinkSection:indexPath.section]) {
        content.text = WQML(@"LEGAL_LICENSE_LINK", @"GPL-3.0 开源许可");
        content.image = [self badgeWithSymbol:@"checkmark.shield.fill"
                                        color:UIColor.systemGrayColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"legal.link.license";
    } else {
        WQMDisclaimerSection *section = _sections[(NSUInteger)indexPath.section];
        NSString *item = section.items[(NSUInteger)indexPath.row];
        content.attributedText = WQMLegalMarkedText(item, body, UIColor.labelColor);
        cell.accessibilityLabel = WQMLegalPlainText(item);
        if (section.kind == WQMDisclaimerSectionKindWarning) {
            content.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
            content.imageProperties.tintColor = UIColor.systemRedColor;
            background.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.12];
        } else {
            content.image = [self badgeForSection:section row:(NSUInteger)indexPath.row];
        }
        content.imageProperties.maximumSize = CGSizeMake(30, 30);
    }
    cell.contentConfiguration = content;
    cell.backgroundConfiguration = background;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (![self isLinkSection:indexPath.section]) return;
    [self openDocument:@"LICENSE" title:@"GNU GPL v3"];
}

- (void)openDocument:(NSString *)resource title:(NSString *)title
{
    NSString *path = [NSBundle.mainBundle pathForResource:resource ofType:@"md"];
    NSString *text = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    WQMTextDocumentViewController *controller = [WQMTextDocumentViewController new];
    controller.documentTitle = title;
    controller.documentText = text.length ? text : WQML(@"DOC_NOT_FOUND", @"文档资源未找到。");
    [self.navigationController pushViewController:controller animated:YES];
}

@end

#pragma mark - Consent screen

/// A welcome page: the app icon, the key points with a symbol each, and the
/// agreement at the bottom. Tapping Agree and Continue is the agreement; the
/// full wording is one tap away in a sheet.
/// The in-text link to the full terms; handled in place, never opened.
static NSURL *kWQMLegalTermsURL;

@interface WQMLegalViewController () <UITextViewDelegate>
@end

@implementation WQMLegalViewController {
    UIScrollView *_scrollView;
    UIStackView *_content;
    UIView *_dock;
    UIStackView *_dockStack;
    NSArray<NSLayoutConstraint *> *_dockConstraints;
}

#pragma mark Lifecycle

+ (void)initialize
{
    if (self == WQMLegalViewController.class) kWQMLegalTermsURL = [NSURL URLWithString:@"wqmanager-legal:terms"];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"DISCLAIMER", @"免责协议");
    self.view.backgroundColor = WQMTheme.canvasColor;

    _scrollView = [UIScrollView new];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.accessibilityIdentifier = @"legal.scroll";
    _scrollView.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
    _scrollView.bottomEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
    [self.view addSubview:_scrollView];

    _content = [UIStackView new];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.alignment = UIStackViewAlignmentFill;
    _content.layoutMarginsRelativeArrangement = YES;
    _content.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:_content];

    [self buildDock];

    UILayoutGuide *readable = self.view.readableContentGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_content.leadingAnchor constraintEqualToAnchor:readable.leadingAnchor],
        [_content.trailingAnchor constraintEqualToAnchor:readable.trailingAnchor],
        [_content.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor constant:8],
        [_content.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor constant:-24],
    ]];

    [self rebuildContent];
    // Symbols, fonts and resolved colors are fixed when built: rebuild when
    // the text size or appearance changes.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class, UITraitUserInterfaceStyle.class]
                       withTarget:self
                           action:@selector(rebuildContent)];
    [WQMTheme animateEntrance:_content delay:0.04];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // The page carries its own title; a navigation bar would only repeat it.
    [self.navigationController setNavigationBarHidden:YES animated:animated];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // The content scrolls under the pinned agreement; at rest it ends above
    // it. It grows with the text size, so the inset follows its measured height.
    CGFloat bottom = _dock.hidden ? 0 : MAX(0, CGRectGetHeight(_dock.bounds) - self.view.safeAreaInsets.bottom);
    UIEdgeInsets insets = _scrollView.contentInset;
    if (fabs(insets.bottom - bottom) > 0.5) {
        insets.bottom = bottom;
        _scrollView.contentInset = insets;
        _scrollView.verticalScrollIndicatorInsets = insets;
    }
}

#pragma mark Content

- (void)rebuildContent
{
    for (UIView *view in _content.arrangedSubviews) {
        [_content removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    BOOL large = WQMLegalAccessibilitySize(self.traitCollection);
    // A narrower column than the margins, like Apple's welcome screens; at the
    // accessibility sizes the width goes to the text.
    CGFloat side = large ? 0 : 12;
    _content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, side, 0, side);

    if ([WQMConsentStore acceptedOlderDisclaimer]) {
        UIView *notice = [self updateNotice];
        [_content addArrangedSubview:notice];
        [_content setCustomSpacing:20 afterView:notice];
    }
    UIView *icon = [self iconView];
    if (icon) {
        [_content addArrangedSubview:icon];
        [_content setCustomSpacing:20 afterView:icon];
    }

    UILabel *title = [self labelWithFont:WQMLegalFont(UIFontTextStyleLargeTitle, UIFontWeightBold)
                                   color:WQMTheme.textPrimaryColor];
    title.text = WQML(@"LEGAL_WELCOME", @"欢迎使用 WQManager");
    title.textAlignment = NSTextAlignmentCenter;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    title.accessibilityIdentifier = @"legal.title";
    [_content addArrangedSubview:title];
    [_content setCustomSpacing:32 afterView:title];

    NSArray<WQMDisclaimerPoint *> *points = [WQMConsentStore disclaimerPoints];
    for (NSUInteger index = 0; index < points.count; index++) {
        UIView *row = [self rowForPoint:points[index]];
        row.accessibilityIdentifier = [NSString stringWithFormat:@"legal.point.%lu", (unsigned long)index];
        [_content addArrangedSubview:row];
        [_content setCustomSpacing:large ? 28 : 22 afterView:row];
    }
    [_content addArrangedSubview:[self footnoteRow]];

    [self rebuildDock];
    [self placeDock];
    [self.view setNeedsLayout];
}

- (CGFloat)symbolColumnWidth
{
    return ceil([[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1] scaledValueForValue:40
                                                                  compatibleWithTraitCollection:self.traitCollection]);
}

- (UIView *)rowForPoint:(WQMDisclaimerPoint *)point
{
    BOOL large = WQMLegalAccessibilitySize(self.traitCollection);
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle1 scale:UIImageSymbolScaleMedium];
    UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:point.symbolName
                                                                    withConfiguration:configuration]];
    symbol.tintColor = WQMLegalToneColor(point.tone);
    symbol.contentMode = UIViewContentModeCenter;
    [symbol setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    if (!large) [symbol.widthAnchor constraintEqualToConstant:[self symbolColumnWidth]].active = YES;

    UILabel *title = [self labelWithFont:WQMLegalFont(UIFontTextStyleCallout, UIFontWeightSemibold)
                                   color:WQMTheme.textPrimaryColor];
    title.text = point.title;
    UILabel *detail = [self labelWithFont:[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]
                                    color:WQMLegalSecondaryColor()];
    detail.text = point.detail;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, detail]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 3;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, text]];
    row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentTop;
    row.spacing = large ? 8 : 16;
    // One element per point for VoiceOver: title, then the sentence.
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@\n%@", point.title, point.detail];
    return row;
}

- (UIView *)footnoteRow
{
    UILabel *note = [self labelWithFont:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]
                                  color:WQMLegalSecondaryColor()];
    note.text = [WQMConsentStore disclaimerFootnote];
    note.accessibilityIdentifier = @"legal.footnote";
    if (WQMLegalAccessibilitySize(self.traitCollection)) return note;
    // Starts on the text column of the points above.
    UIView *gap = [UIView new];
    [gap.widthAnchor constraintEqualToConstant:[self symbolColumnWidth]].active = YES;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[gap, note]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentTop;
    row.spacing = 16;
    return row;
}

- (nullable UIView *)iconView
{
    UIImage *icon = [self appIcon];
    if (!icon) return nil;
    CGFloat side = 88;
    UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.contentMode = UIViewContentModeScaleAspectFill;
    iconView.clipsToBounds = YES;
    iconView.layer.cornerRadius = 20;
    iconView.layer.cornerCurve = kCACornerCurveContinuous;
    // The light icon is nearly the canvas color; a hairline keeps its edge.
    iconView.layer.borderWidth = 1.0 / self.traitCollection.displayScale;
    iconView.layer.borderColor = [WQMTheme.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    iconView.isAccessibilityElement = NO;

    // The shadow lives on a holder: the icon itself clips.
    UIView *holder = [UIView new];
    holder.translatesAutoresizingMaskIntoConstraints = NO;
    holder.layer.shadowColor = UIColor.blackColor.CGColor;
    // Just enough lift to separate the icon from the canvas.
    holder.layer.shadowOpacity = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.25 : 0.08;
    holder.layer.shadowRadius = 5;
    holder.layer.shadowOffset = CGSizeMake(0, 2);
    [holder addSubview:iconView];

    UIView *row = [UIView new];
    [row addSubview:holder];
    [NSLayoutConstraint activateConstraints:@[
        [iconView.widthAnchor constraintEqualToConstant:side],
        [iconView.heightAnchor constraintEqualToConstant:side],
        [iconView.topAnchor constraintEqualToAnchor:holder.topAnchor],
        [iconView.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor],
        [iconView.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor],
        [iconView.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor],
        [holder.topAnchor constraintEqualToAnchor:row.topAnchor],
        [holder.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [holder.centerXAnchor constraintEqualToAnchor:row.centerXAnchor],
    ]];
    return row;
}

- (UIView *)updateNotice
{
    UIFont *font = WQMLegalFont(UIFontTextStyleFootnote, UIFontWeightMedium);
    NSString *text = [NSString stringWithFormat:WQML(@"LEGAL_UPDATED", @"免责协议已于 %@ 更新，请重新阅读。"),
                      [WQMConsentStore currentDisclaimerDate]];
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithFont:font];
    UIImage *symbol = [[UIImage systemImageNamed:@"info.circle.fill" withConfiguration:configuration]
                       imageWithTintColor:[WQMTheme.textPrimaryColor resolvedColorWithTraitCollection:self.traitCollection]
                       renderingMode:UIImageRenderingModeAlwaysOriginal];
    NSTextAttachment *attachment = [NSTextAttachment textAttachmentWithImage:symbol];
    attachment.bounds = CGRectMake(0, (font.capHeight - symbol.size.height) / 2, symbol.size.width, symbol.size.height);
    NSMutableAttributedString *string = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
    [string appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:text]
                                                                   attributes:@{NSFontAttributeName: font}]];
    UILabel *label = [self labelWithFont:font color:WQMTheme.textPrimaryColor];
    label.attributedText = string;
    label.textAlignment = NSTextAlignmentCenter;
    label.accessibilityLabel = text;
    label.accessibilityIdentifier = @"legal.updated";
    label.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *capsule = [UIView new];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.backgroundColor = [WQMTheme.textPrimaryColor colorWithAlphaComponent:0.07];
    capsule.layer.cornerRadius = 16;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    [capsule addSubview:label];

    UIView *row = [UIView new];
    [row addSubview:capsule];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:capsule.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor constant:-8],
        [label.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:14],
        [label.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-14],
        [capsule.topAnchor constraintEqualToAnchor:row.topAnchor],
        [capsule.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [capsule.centerXAnchor constraintEqualToAnchor:row.centerXAnchor],
        [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:row.leadingAnchor],
    ]];
    return row;
}

#pragma mark Agreement

- (void)buildDock
{
    _dock = [UIView new];
    _dock.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_dock];

    WQMLegalFadeView *fade = [WQMLegalFadeView new];
    fade.translatesAutoresizingMaskIntoConstraints = NO;
    [_dock addSubview:fade];
    [NSLayoutConstraint activateConstraints:@[
        // Starts a little above the dock so the fade has room to finish.
        [fade.topAnchor constraintEqualToAnchor:_dock.topAnchor constant:-24],
        [fade.leadingAnchor constraintEqualToAnchor:_dock.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:_dock.trailingAnchor],
        [fade.bottomAnchor constraintEqualToAnchor:_dock.bottomAnchor],
    ]];

    _dockStack = [UIStackView new];
    _dockStack.axis = UILayoutConstraintAxisVertical;
    _dockStack.alignment = UIStackViewAlignmentFill;
    _dockStack.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollEdgeElementContainerInteraction *edge = [UIScrollEdgeElementContainerInteraction new];
    edge.scrollView = _scrollView;
    edge.edge = UIRectEdgeBottom;
    [_dock addInteraction:edge];

    // A hidden dock collapses instead of leaving an ambiguous height.
    NSLayoutConstraint *collapsed = [_dock.heightAnchor constraintEqualToConstant:0];
    collapsed.priority = UILayoutPriorityDefaultLow;
    [NSLayoutConstraint activateConstraints:@[
        [_dock.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_dock.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_dock.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        collapsed,
    ]];
}

- (void)rebuildDock
{
    for (UIView *view in _dockStack.arrangedSubviews) {
        [_dockStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    UIImageSymbolConfiguration *handConfiguration =
        [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle2 scale:UIImageSymbolScaleMedium];
    UIImageView *hand = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hand.raised"
                                                                  withConfiguration:handConfiguration]];
    hand.tintColor = UIColor.systemBlueColor;
    hand.contentMode = UIViewContentModeCenter;
    hand.isAccessibilityElement = NO;
    [_dockStack addArrangedSubview:hand];
    [_dockStack setCustomSpacing:10 afterView:hand];

    // The small print ends with the link to the full terms, so both take the
    // height of the text alone.
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = NSTextAlignmentCenter;
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:[WQML(@"LEGAL_AGREE_NOTE", @"点按「同意并继续」，即表示你已了解上述风险，并自行承担相关后果。")
                        stringByAppendingString:@" "]
            attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: WQMLegalSecondaryColor(),
                         NSParagraphStyleAttributeName: paragraph}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:WQML(@"LEGAL_FULL_TERMS", @"查看完整条款")
                                                                 attributes:@{
        NSFontAttributeName: WQMLegalFont(UIFontTextStyleFootnote, UIFontWeightSemibold),
        NSLinkAttributeName: kWQMLegalTermsURL,
        NSParagraphStyleAttributeName: paragraph,
    }]];
    UITextView *note = [UITextView new];
    note.attributedText = text;
    note.linkTextAttributes = @{NSForegroundColorAttributeName: UIColor.systemBlueColor};
    note.editable = NO;
    note.scrollEnabled = NO;
    note.backgroundColor = UIColor.clearColor;
    note.textContainerInset = UIEdgeInsetsZero;
    note.textContainer.lineFragmentPadding = 0;
    note.delegate = self;
    note.accessibilityIdentifier = @"legal.agree.note";
    [_dockStack addArrangedSubview:note];
    [_dockStack setCustomSpacing:18 afterView:note];

    UIButtonConfiguration *agreeConfiguration = [UIButtonConfiguration prominentGlassButtonConfiguration];
    agreeConfiguration.attributedTitle = [[NSAttributedString alloc] initWithString:WQML(@"LEGAL_AGREE", @"同意并继续")
                                                                         attributes:@{
        NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline],
    }];
    agreeConfiguration.baseForegroundColor = WQMTheme.inverseTextColor;
    agreeConfiguration.titleLineBreakMode = NSLineBreakByWordWrapping;
    agreeConfiguration.contentInsets = NSDirectionalEdgeInsetsMake(16, 20, 16, 20);
    UIButton *agree = [UIButton buttonWithConfiguration:agreeConfiguration primaryAction:nil];
    // The monochrome brand: an ink-colored glass capsule.
    agree.tintColor = WQMTheme.inverseSurfaceColor;
    agree.accessibilityIdentifier = @"legal.agree";
    [agree addTarget:self action:@selector(agree) forControlEvents:UIControlEventTouchUpInside];
    [agree.heightAnchor constraintGreaterThanOrEqualToConstant:54].active = YES;
    [_dockStack addArrangedSubview:agree];
}

- (UIAction *)textView:(__unused UITextView *)textView
primaryActionForTextItem:(UITextItem *)textItem
         defaultAction:(UIAction *)defaultAction
{
    if (textItem.contentType == UITextItemContentTypeLink && [textItem.link isEqual:kWQMLegalTermsURL]) {
        __weak typeof(self) weakSelf = self;
        return [UIAction actionWithHandler:^(__unused UIAction *action) { [weakSelf showTerms]; }];
    }
    return defaultAction;
}

/// Normally the agreement stays pinned under the scrolling points. At the
/// accessibility text sizes a pinned dock would take most of the screen, so it
/// follows the points inside the scroll view instead.
- (void)placeDock
{
    BOOL inlineDock = WQMLegalAccessibilitySize(self.traitCollection);
    if (_dockConstraints) [NSLayoutConstraint deactivateConstraints:_dockConstraints];
    _dockConstraints = nil;
    [_dockStack removeFromSuperview];
    _dock.hidden = inlineDock;
    if (inlineDock) {
        UIView *last = _content.arrangedSubviews.lastObject;
        [_content addArrangedSubview:_dockStack];
        if (last) [_content setCustomSpacing:32 afterView:last];
        return;
    }
    [_dock addSubview:_dockStack];
    UILayoutGuide *readable = self.view.readableContentGuide;
    _dockConstraints = @[
        [_dockStack.topAnchor constraintEqualToAnchor:_dock.topAnchor constant:20],
        [_dockStack.leadingAnchor constraintEqualToAnchor:readable.leadingAnchor],
        [_dockStack.trailingAnchor constraintEqualToAnchor:readable.trailingAnchor],
        [_dockStack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8],
    ];
    [NSLayoutConstraint activateConstraints:_dockConstraints];
}

- (void)agree
{
    [WQMConsentStore acceptCurrentDisclaimer];
    if (self.acceptanceHandler) self.acceptanceHandler();
}

- (void)showTerms
{
    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:[WQMLegalTermsViewController new]];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    navigation.sheetPresentationController.prefersGrabberVisible = YES;
    [self presentViewController:navigation animated:YES completion:nil];
}

#pragma mark Building blocks

- (UILabel *)labelWithFont:(UIFont *)font color:(UIColor *)color
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentNatural;
    return label;
}

- (nullable UIImage *)appIcon
{
    NSDictionary *icons = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"];
    NSDictionary *primary = icons[@"CFBundlePrimaryIcon"];
    NSArray<NSString *> *files = primary[@"CFBundleIconFiles"];
    for (NSString *name in files.reverseObjectEnumerator) {
        UIImage *image = [UIImage imageNamed:name];
        if (image) return image;
    }
    NSString *iconName = primary[@"CFBundleIconName"];
    return iconName.length ? [UIImage imageNamed:iconName] : nil;
}

@end
