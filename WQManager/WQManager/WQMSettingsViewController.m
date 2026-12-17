#import "WQMSettingsViewController.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMAppIconService.h"
#import "WQMLanguageManager.h"
#import "WQMStorageViewController.h"
#import "WQMTrashViewController.h"
#import "WQMTrashStore.h"
#import "WQMTheme.h"
#import "WQMAccessViewController.h"
#import "WQMTextDocumentViewController.h"
#import "WQMExtraTools.h"
#import "WQMAlertPresenter.h"
#import "WQMStorageService.h"
#import "WQMRestoreService.h"
#import "WQMLongOperationBanner.h"

@implementation WQMTextDocumentViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = self.documentTitle;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = WQMTheme.canvasColor;

    UITextView *textView = [UITextView new];
    textView.editable = NO;
    textView.selectable = YES;
    textView.backgroundColor = WQMTheme.surfaceColor;
    textView.textColor = WQMTheme.textPrimaryColor;
    textView.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    textView.dataDetectorTypes = UIDataDetectorTypeLink;
    textView.linkTextAttributes = @{
        NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
    };
    textView.attributedText = [self reflowedLicenseText:self.documentText];
    textView.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    textView.textContainerInset = UIEdgeInsetsMake(18, 16, 22, 16);
    textView.layer.cornerRadius = WQMTheme.mediumRadius;
    textView.layer.cornerCurve = kCACornerCurveContinuous;
    textView.layer.borderWidth = 1;
    textView.layer.borderColor = WQMTheme.separatorColor.CGColor;
    // A CGColor is fixed when it is read: take it again when the appearance changes.
    [textView registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(UITextView *view, __unused UITraitCollection *previous) {
        view.layer.borderColor = [WQMTheme.separatorColor resolvedColorWithTraitCollection:view.traitCollection].CGColor;
    }];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:textView];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:guide.topAnchor
                                      constant:16],
        [textView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [textView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [textView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-16],
    ]];
}

- (NSAttributedString *)reflowedLicenseText:(NSString *)text
{
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    NSArray<NSString *> *paragraphs = [text componentsSeparatedByString:@"\n\n"];
    NSMutableParagraphStyle *bodyStyle = [NSMutableParagraphStyle new];
    bodyStyle.paragraphSpacing = 12;
    bodyStyle.lineSpacing = 4;
    for (NSString *raw in paragraphs) {
        NSString *paragraph = [[raw componentsSeparatedByCharactersInSet:
                                NSCharacterSet.whitespaceAndNewlineCharacterSet]
                               componentsJoinedByString:@" "];
        paragraph = [paragraph stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!paragraph.length) continue;
        BOOL heading = (paragraph.length < 100 && [paragraph isEqualToString:paragraph.uppercaseString]) ||
            [paragraph isEqualToString:@"Preamble"] ||
            [paragraph hasPrefix:@"How to Apply"] ||
            [paragraph rangeOfString:@"^\\d+\\. [A-Z]" options:NSRegularExpressionSearch].location != NSNotFound;
        NSDictionary *attributes = @{
            NSFontAttributeName: heading
                ? [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]
                : [UIFont preferredFontForTextStyle:UIFontTextStyleBody],
            NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
            NSParagraphStyleAttributeName: bodyStyle,
        };
        if (result.length) [result appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:paragraph
                                                                       attributes:attributes]];
    }
    return result;
}

@end

typedef NS_ENUM(NSInteger, WQMSettingsRow) {
    WQMSettingsRowAccess = 0,
    WQMSettingsRowIconSource,
    WQMSettingsRowIndex,
    WQMSettingsRowStorage,
    WQMSettingsRowCleanInvalid,
    WQMSettingsRowPruneSafety,
    WQMSettingsRowTrash,
};

#pragma mark - Icon subscription sources

/// The user's icon subscription sources: AltStore/SideStore source JSON
/// links, matched by bundle identifier in list order for app icons the
/// system will not hand out. In the app's original style: a large title and
/// one white rounded card (the add row
/// on top, then the links, thin separators between), with the explanation
/// under the card. Rows swipe to delete, long-press copies the link, and
/// no row carries a chevron. The refresh arrow at the top right re-reads
/// the sources now (they also re-read on cold launch): it turns while the
/// download runs, then a toast says whether it landed.
@interface WQMIconSourceViewController : UITableViewController
@end

@implementation WQMIconSourceViewController {
    NSMutableArray<NSString *> *_urls;
    UIButton *_refreshButton;
    BOOL _refreshing;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _urls = [[WQMAppIconService iconSourceURLs] mutableCopy];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"ICON_SOURCE_TITLE", @"图标订阅源");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorColor = WQMTheme.separatorColor;
    // Inset-grouped first-section padding is the offset; top up to the
    // shared large-title distance.
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 16);
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"iconSource"];

    _refreshButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_refreshButton setImage:[UIImage systemImageNamed:@"arrow.clockwise"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16
                                                                          weight:UIImageSymbolWeightSemibold]]
                    forState:UIControlStateNormal];
    _refreshButton.tintColor = UIColor.labelColor;
    _refreshButton.frame = CGRectMake(0, 0, 44, 44);
    _refreshButton.accessibilityLabel =
        WQML(@"ICON_SOURCE_REFRESH", @"刷新图标订阅源");
    _refreshButton.accessibilityIdentifier = @"settings.iconSource.refresh";
    [_refreshButton addTarget:self action:@selector(refreshIconSources)
             forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithCustomView:_refreshButton];
}

/// The arrow turns for as long as the re-read runs, then finishes its turn.
- (void)setRefreshing:(BOOL)refreshing
{
    _refreshing = refreshing;
    CALayer *arrow = _refreshButton.imageView.layer;
    _refreshButton.enabled = !refreshing;
    if (!arrow) return;
    if (refreshing) {
        if (WQMTheme.shouldReduceMotion || [arrow animationForKey:@"wqm.turn"]) return;
        CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        turn.fromValue = @0;
        turn.toValue = @(2 * M_PI);
        turn.duration = 0.9;
        turn.repeatCount = HUGE_VALF;
        [arrow addAnimation:turn forKey:@"wqm.turn"];
        return;
    }
    if (![arrow animationForKey:@"wqm.turn"]) return;
    CGFloat angle = [[arrow.presentationLayer valueForKeyPath:@"transform.rotation.z"] doubleValue];
    if (angle < 0) angle += 2 * M_PI;
    [arrow removeAnimationForKey:@"wqm.turn"];
    CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    settle.fromValue = @(angle);
    settle.toValue = @(2 * M_PI);
    settle.duration = 0.5;
    settle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [arrow addAnimation:settle forKey:@"wqm.settle"];
}

- (void)refreshIconSources
{
    if (_refreshing) return;
    if (!_urls.count) {
        [WQMAlertPresenter showToast:WQML(@"ICON_SOURCE_EMPTY", @"没有订阅源")];
        return;
    }
    [self setRefreshing:YES];
    __weak typeof(self) weakSelf = self;
    [WQMAppIconService refreshIconSourcesManuallyWithCompletion:^(BOOL success) {
        typeof(self) strongSelf = weakSelf;
        [strongSelf setRefreshing:NO];
        if (success) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:success
            ? WQML(@"ICON_SOURCE_REFRESHED", @"已刷新")
            : WQML(@"ICON_SOURCE_REFRESH_FAILED", @"刷新失败")];
    }];
}

- (void)save
{
    [WQMAppIconService setIconSourceURLs:_urls];
    [self.tableView reloadData];
}

/// "GitHub · user / repo / file" for GitHub links (user bold, file name
/// included so two links from one repo can be told apart), "host / file"
/// else. A little smaller than body so the whole line fits.
- (NSAttributedString *)displayTextForURL:(NSString *)urlString
{
    NSURL *url = [NSURL URLWithString:urlString];
    NSString *host = url.host.lowercaseString ?: @"";
    NSArray<NSString *> *parts = [url.pathComponents filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"SELF != '/'"]];
    UIFont *font = WQMScaledFont(15, UIFontWeightRegular, UIFontTextStyleBody, 28);
    UIFont *bold = [UIFont boldSystemFontOfSize:font.pointSize];
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    void (^append)(NSString *, UIFont *, UIColor *) =
        ^(NSString *piece, UIFont *pieceFont, UIColor *color) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:piece
                attributes:@{NSFontAttributeName: pieceFont,
                             NSForegroundColorAttributeName: color}]];
    };
    if (([host isEqualToString:@"raw.githubusercontent.com"] ||
         [host isEqualToString:@"github.com"]) && parts.count >= 2) {
        append(@"GitHub · ", font, WQMTheme.textSecondaryColor);
        append(parts[0], bold, WQMTheme.textPrimaryColor);
        append([NSString stringWithFormat:@" / %@", parts[1]],
               font, WQMTheme.textSecondaryColor);
        if (parts.count > 2) {
            append([NSString stringWithFormat:@" / %@", parts.lastObject],
                   font, WQMTheme.textSecondaryColor);
        }
    } else {
        append(host.length ? host : urlString, bold, WQMTheme.textPrimaryColor);
        if (parts.count) {
            append([NSString stringWithFormat:@" / %@", parts.lastObject],
                   font, WQMTheme.textSecondaryColor);
        }
    }
    return text;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return 1 + (NSInteger)_urls.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return WQML(@"ICON_SOURCE_FOOTER",
                @"按列表顺序匹配：没有图标的 App 用第一个源里同 Bundle ID 的图标；源里写了 matchName 的按名称匹配。打开 App 时自动更新，也可点右上角刷新。左滑删除，长按复制链接。");
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"iconSource" forIndexPath:indexPath];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 58, 0, 0);
    WQMSettingsApplyMinimumRowHeight(cell);
    cell.textLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
    if (indexPath.row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.imageView.image = [UIImage systemImageNamed:@"plus.circle.fill"];
        cell.imageView.tintColor = WQMTheme.accentColor;
        cell.textLabel.attributedText = nil;
        cell.textLabel.text = WQML(@"ICON_SOURCE_ADD", @"添加订阅源链接");
        cell.textLabel.textColor = WQMTheme.accentColor;
        return cell;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.imageView.image = [UIImage systemImageNamed:@"link"];
    cell.imageView.tintColor = WQMTheme.textSecondaryColor;
    cell.textLabel.text = nil;
    cell.textLabel.attributedText =
        [self displayTextForURL:_urls[(NSUInteger)indexPath.row - 1]];
    cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row != 0) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"ICON_SOURCE_ADD", @"添加订阅源链接")
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"https://…/apps.json";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"ADD", @"添加")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSString *value = [alert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:value];
        BOOL valid = url.host.length &&
            ([url.scheme isEqualToString:@"https"] || [url.scheme isEqualToString:@"http"]);
        typeof(self) strongSelf = weakSelf;
        if (!valid || [strongSelf->_urls containsObject:value]) return;
        [strongSelf->_urls addObject:value];
        [strongSelf save];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
    return indexPath.row > 0;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row == 0) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:WQML(@"DELETE", @"删除")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        typeof(self) strongSelf = weakSelf;
        [strongSelf->_urls removeObjectAtIndex:(NSUInteger)indexPath.row - 1];
        [strongSelf save];
        completion(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[delete]];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
    if (indexPath.row == 0) return nil;
    NSString *urlString = _urls[(NSUInteger)indexPath.row - 1];
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil previewProvider:nil
                     actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
        UIAction *copy = [UIAction actionWithTitle:WQML(@"COPY_LINK", @"复制链接")
                                             image:[UIImage systemImageNamed:@"doc.on.doc"]
                                        identifier:nil
                                           handler:^(__unused UIAction *action) {
            UIPasteboard.generalPasteboard.string = urlString;
        }];
        return [UIMenu menuWithChildren:@[copy]];
    }];
}

@end

/// The rows, top to bottom, each its own card. Version, signing and the
/// update check live on the card above the list.
static NSArray<NSNumber *> *WQMSettingsRows(void)
{
    static NSArray<NSNumber *> *rows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rows = @[@(WQMSettingsRowAccess), @(WQMSettingsRowIconSource),
                 @(WQMSettingsRowIndex), @(WQMSettingsRowStorage),
                 @(WQMSettingsRowCleanInvalid), @(WQMSettingsRowPruneSafety),
                 @(WQMSettingsRowTrash)];
    });
    return rows;
}

#pragma mark - Row

/// One setting: a symbol on a white disc, a title and what it is set to.
@interface WQMSettingsCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *titleLabel;
- (void)setSymbol:(nullable NSString *)symbol image:(nullable UIImage *)image animated:(BOOL)animated;
/// Animated, a new value slides in where the old one was.
- (void)setDetail:(nullable NSString *)detail animated:(BOOL)animated;
/// The chevron inside the card: the row leads somewhere or offers a choice.
- (void)setShowsChevron:(BOOL)shows;
@end

@implementation WQMSettingsCell {
    UIView *_card;
    UIImageView *_icon;
    UIImageView *_chevron;
    UILabel *_detailLabel;
    NSString *_symbol;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        UIView *pressed = [UIView new];
        pressed.backgroundColor = UIColor.clearColor;
        self.selectedBackgroundView = pressed;

        // Each setting its own card, separated like the home app list:
        // 5 above and below (10 between cards), 16 on each side.
        _card = [UIView new];
        _card.backgroundColor = WQMSoftFillColor();
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        UIView *disc = [UIView new];
        disc.backgroundColor = UIColor.systemBackgroundColor;
        disc.layer.cornerRadius = 18;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.tintColor = UIColor.labelColor;
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:_icon];

        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        _chevron = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"chevron.right"]];
        _chevron.tintColor = UIColor.tertiaryLabelColor;
        _chevron.contentMode = UIViewContentModeScaleAspectFit;
        [_chevron setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
        [_chevron setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow
                                 forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, _chevron]];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:stack];
        NSLayoutConstraint *height = [_card.heightAnchor constraintGreaterThanOrEqualToConstant:58];
        height.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:36],
            [disc.heightAnchor constraintEqualToConstant:36],
            [_icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [_icon.widthAnchor constraintLessThanOrEqualToConstant:24],
            [_icon.heightAnchor constraintLessThanOrEqualToConstant:24],
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_chevron.widthAnchor constraintEqualToConstant:14],
            [_chevron.heightAnchor constraintEqualToConstant:20],
            [stack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:10],
            [stack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-12],
            [stack.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
            [stack.topAnchor constraintGreaterThanOrEqualToAnchor:_card.topAnchor constant:9],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:_card.bottomAnchor constant:-9],
            height,
        ]];
    }
    return self;
}

- (void)setShowsChevron:(BOOL)shows
{
    _chevron.hidden = !shows;
}

// The press highlight covers the card only, keeping its rounded corners.
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    _card.backgroundColor = highlighted ? UIColor.tertiarySystemFillColor
                                        : WQMSoftFillColor();
}

- (void)setSelected:(BOOL)selected animated:(BOOL)animated
{
    [super setSelected:selected animated:animated];
    _card.backgroundColor = selected ? UIColor.tertiarySystemFillColor
                                     : WQMSoftFillColor();
}

- (void)setSymbol:(NSString *)symbol image:(UIImage *)image animated:(BOOL)animated
{
    NSString *name = symbol ?: @"";
    UIImage *picture = image ?: (symbol.length ? [UIImage systemImageNamed:symbol] : nil);
    BOOL changed = ![name isEqualToString:_symbol ?: @""];
    _symbol = name;
    if (!animated || !changed || !self.window || WQMTheme.shouldReduceMotion) {
        _icon.image = picture;
        return;
    }
    // The old symbol shrinks away and the new one pops in its place.
    UIImageView *icon = _icon;
    [UIView animateWithDuration:0.12 delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        icon.alpha = 0;
        icon.transform = CGAffineTransformMakeScale(0.5, 0.5);
    } completion:^(__unused BOOL finished) {
        icon.image = picture;
        icon.alpha = 1;
        icon.transform = CGAffineTransformIdentity;
        WQMMotionPopIn(icon, 0.5, 0);
    }];
}

- (void)setDetail:(NSString *)detail animated:(BOOL)animated
{
    NSString *text = detail ?: @"";
    BOOL changed = ![text isEqualToString:_detailLabel.text ?: @""];
    BOOL wasHidden = _detailLabel.hidden;
    _detailLabel.hidden = text.length == 0;
    if (!changed) return;
    if (animated && !wasHidden && text.length && self.window) {
        UILabel *label = _detailLabel;
        WQMMotionSwapText(label, ^{ label.text = text; });
    } else {
        _detailLabel.text = text;
    }
}

@end

#pragma mark - Overview

static UIImage *WQMSettingsAppIcon(NSString *name)
{
    NSDictionary *primary = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"][@"CFBundlePrimaryIcon"];
    NSArray<NSString *> *files = [primary[@"CFBundleIconFiles"] isKindOfClass:NSArray.class] ? primary[@"CFBundleIconFiles"] : nil;
    UIImage *image = files.lastObject.length ? [UIImage imageNamed:files.lastObject] : nil;
    NSString *catalogName = [primary[@"CFBundleIconName"] isKindOfClass:NSString.class] ? primary[@"CFBundleIconName"] : nil;
    if (!image && catalogName.length) image = [UIImage imageNamed:catalogName];
    return image ?: [WQMAppIconService iconForBundleIdentifier:NSBundle.mainBundle.bundleIdentifier displayName:name];
}

/// The white card over the settings: the app and its version.
@interface WQMSettingsOverviewView : UIView
- (void)setVersionText:(NSString *)text;
- (void)playEntrance;
@end

@implementation WQMSettingsOverviewView {
    WQMHeroCardView *_card;
    UIImageView *_iconView;
    UILabel *_versionLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 24;

        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"WQManager";
        _iconView = [[UIImageView alloc] initWithImage:WQMSettingsAppIcon(name)];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 18;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.clipsToBounds = YES;
        _iconView.isAccessibilityElement = NO;
        UILabel *nameLabel = [UILabel new];
        nameLabel.font = WQMScaledFont(25, UIFontWeightBold, UIFontTextStyleTitle3, 32);
        nameLabel.adjustsFontForContentSizeCategory = YES;
        nameLabel.textColor = UIColor.labelColor;
        nameLabel.numberOfLines = 0;
        nameLabel.text = name;
        nameLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        _versionLabel = [UILabel new];
        _versionLabel.font = WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.textColor = UIColor.secondaryLabelColor;
        _versionLabel.numberOfLines = 0;
        _versionLabel.accessibilityIdentifier = @"settings.version";
        [_versionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        // The spacer absorbs the row's extra width. Without it the
        // version label's required hugging wins over the card's fill
        // constraint and the whole card shrinks to its content.
        UIView *rest = [UIView new];
        [rest setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *versionRow = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, rest]];
        versionRow.spacing = 6;
        versionRow.alignment = UIStackViewAlignmentCenter;
        UIStackView *names = [[UIStackView alloc] initWithArrangedSubviews:@[nameLabel, versionRow]];
        names.axis = UILayoutConstraintAxisVertical;
        names.spacing = 1;
        UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, names]];
        head.spacing = 13;
        head.alignment = UIStackViewAlignmentCenter;


        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[head]];
        content.axis = UILayoutConstraintAxisVertical;
        content.spacing = 13;
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:content];
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_card];
        NSLayoutConstraint *fill = [_card.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        NSLayoutConstraint *cardLeading = [_card.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16];
        cardLeading.priority = 999;
        NSLayoutConstraint *cardTrailing = [_card.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16];
        cardTrailing.priority = 999;
        NSLayoutConstraint *bottom = [_card.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-2];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:72],
            [_iconView.heightAnchor constraintEqualToConstant:72],
            [content.topAnchor constraintEqualToAnchor:_card.topAnchor constant:24],
            [content.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:16],
            [content.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-16],
            [content.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-24],
            [_card.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [_card.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill, cardLeading, cardTrailing, bottom,
        ]];
    }
    return self;
}

- (void)setVersionText:(NSString *)text
{
    _versionLabel.text = text;
}


- (void)playEntrance
{
    if (WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionPopIn(_iconView, 0.7, 0.16);
}

@end

#pragma mark - Controller

@implementation WQMSettingsViewController {
    NSString *_versionText;
    BOOL _presentedFixtureTrash;
    WQMSettingsOverviewView *_overview;
    BOOL _stateLoaded;
    BOOL _didEnter;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_SETTINGS", @"设置");
    [self installNavigationBar];
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 70;
    [self.tableView registerClass:WQMSettingsCell.class forCellReuseIdentifier:@"setting"];

    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *version = info[@"CFBundleShortVersionString"] ?: @"0.1";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    _versionText = [NSString stringWithFormat:@"%@ (%@)", version, build];

    _overview = [[WQMSettingsOverviewView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 190)];
    [_overview setVersionText:[NSString stringWithFormat:@"%@ %@", WQML(@"VERSION", @"版本"), _versionText]];
    self.tableView.tableHeaderView = _overview;
    [self reloadState];
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMScaledFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;
    item.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGSize fitting = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - fitting.height) > 0.5 || fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, fitting.height);
        self.tableView.tableHeaderView = header;
    }
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    if (WQMTheme.shouldReduceMotion) return;
    // The card first, then the rows one after another.
    [_overview playEntrance];
    UITableView *table = self.tableView;
    [table layoutIfNeeded];
    for (NSIndexPath *indexPath in table.indexPathsForVisibleRows) {
        UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
        WQMMotionRiseIn(cell, 0.52, 0.14 + indexPath.row * 0.015);
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadState];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_TRASH"] boolValue] && !_presentedFixtureTrash) {
        _presentedFixtureTrash = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if ([NSProcessInfo.processInfo.environment[@"WQM_UI_TRASH_EMPTY"] boolValue]) {
                [WQMTrashStore emptyAll];
            }
            UIViewController *trash = [WQMTrashViewController new];
            trash.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:trash animated:NO];
        });
    }
#endif
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_SETTINGS_SCROLL"] boolValue]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CGFloat bottom = self.tableView.contentSize.height - self.tableView.bounds.size.height
                           + self.tableView.adjustedContentInset.bottom + 96;
            if (bottom > 0) [self.tableView setContentOffset:CGPointMake(0, bottom) animated:NO];
        });
    }
#endif
}

- (void)reloadState
{
    BOOL animated = _stateLoaded;
    _stateLoaded = YES;
    [self refreshVisibleRowsAnimated:animated];
}

- (WQMSettingsRow)rowAtIndexPath:(NSIndexPath *)indexPath
{
    return WQMSettingsRows()[(NSUInteger)indexPath.row].integerValue;
}


- (void)refreshVisibleRowsAnimated:(BOOL)animated
{
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        if ([cell isKindOfClass:WQMSettingsCell.class]) {
            [self configureCell:(WQMSettingsCell *)cell row:[self rowAtIndexPath:indexPath] animated:animated];
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)WQMSettingsRows().count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    return 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"setting" forIndexPath:indexPath];
    [self configureCell:cell row:[self rowAtIndexPath:indexPath] animated:NO];
    return cell;
}

- (void)configureCell:(WQMSettingsCell *)cell row:(WQMSettingsRow)row animated:(BOOL)animated
{
    NSString *title = nil, *detail = nil, *symbol = nil;
    UIImage *image = nil;
    BOOL opens = YES;      // A chevron: the row leads somewhere or offers a choice.
    BOOL selectable = YES;
    cell.accessibilityIdentifier = nil;
    // A line under the title only where the title alone does not say what the row is for.
    switch (row) {
        case WQMSettingsRowAccess:
            title = WQML(@"ACCESS_TITLE", @"访问能力");
            detail = WQML(@"SETTINGS_ACCESS_DESC", @"检查能读取哪些数据、为什么受限");
            symbol = @"stethoscope";
            cell.accessibilityIdentifier = @"settings.access";
            break;
        case WQMSettingsRowIconSource: {
            title = WQML(@"ICON_SOURCE_TITLE", @"图标订阅源");
            NSUInteger count = [WQMAppIconService iconSourceURLs].count;
            detail = count
                ? [NSString stringWithFormat:
                      WQML(@"ICON_SOURCE_COUNT", @"已添加 %lu 个"), (unsigned long)count]
                : WQML(@"ICON_SOURCE_NONE", @"未添加");
            symbol = @"link";
            cell.accessibilityIdentifier = @"settings.iconSource";
            break;
        }
        case WQMSettingsRowIndex:
            title = @"清除索引和缓存";
            detail = @"清除应用索引和图标缓存";
            symbol = @"bolt.horizontal.circle";
            opens = NO;
            break;
        case WQMSettingsRowStorage:
            title = WQML(@"SETTINGS_STORAGE", @"存储占用");
            symbol = @"internaldrive";
            break;
        case WQMSettingsRowCleanInvalid:
            title = WQML(@"STORAGE_CLEAN_INVALID_TEMP", @"清理无效备份与临时文件");
            symbol = @"trash";
            opens = NO;
            break;
        case WQMSettingsRowPruneSafety:
            title = WQML(@"STORAGE_PRUNE_SAFETY", @"只保留最近一份安全备份");
            symbol = @"clock.badge.checkmark";
            opens = NO;
            break;
        case WQMSettingsRowTrash:
            title = WQML(@"SETTINGS_TRASH", @"回收站");
            symbol = @"arrow.up.trash";
            cell.accessibilityIdentifier = @"settings.trash";
            break;
    }
    cell.titleLabel.text = title;
    [cell setDetail:detail animated:animated];
    [cell setSymbol:symbol image:image animated:animated];
    cell.selectionStyle = selectable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    [cell setShowsChevron:opens];
}

- (void)clearIndexTapped
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清除应用索引和图标缓存？"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确认清除" style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [WQMAppCache clear];
        [WQMAppIconService clearCache];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQMSettingsRow row = [self rowAtIndexPath:indexPath];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    switch (row) {
        case WQMSettingsRowAccess:
            [self.navigationController pushViewController:[WQMAccessViewController new] animated:YES];
            return;
        case WQMSettingsRowIconSource:
            [self.navigationController pushViewController:[WQMIconSourceViewController new]
                                                 animated:YES];
            return;
        case WQMSettingsRowStorage: {
            // This page has a compact title; the ones it opens keep their large one.
            UIViewController *controller = [WQMStorageViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowTrash: {
            UIViewController *controller = [WQMTrashViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowCleanInvalid:
        case WQMSettingsRowPruneSafety:
            [self storageCleanupTapped:row];
            return;
        case WQMSettingsRowIndex:
            [self clearIndexTapped];
            return;
    }
}

#pragma mark - Storage cleanup

/// The cleanup actions under 存储占用 on this page.
- (void)storageCleanupTapped:(WQMSettingsRow)row
{
    if (WQMLongOperationBanner.shared.isBusy) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    if (row == WQMSettingsRowPruneSafety) {
        [self confirmPruneSafety];
        return;
    }
    [self confirmCleanupWithTitle:WQML(@"STORAGE_CLEAN_INVALID_TEMP", @"清理无效备份与临时文件")
                          message:WQML(@"STORAGE_CLEAN_INVALID_TEMP_CONFIRM",
                                       @"将删除校验失败、未完成的备份和导入导出临时目录，正常备份不受影响。")
                             options:WQMStorageCleanupInvalid | WQMStorageCleanupIncomplete | WQMStorageCleanupTemporary];
}

- (void)confirmCleanupWithTitle:(NSString *)title
                        message:(NSString *)message
                        options:(WQMStorageCleanupOptions)options
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAN", @"清理")
                                              style:UIAlertActionStyleDestructive
                                              handler:^(__unused UIAlertAction *action) {
        [self runCleanupWithOptions:options title:title];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmPruneSafety
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"STORAGE_PRUNE_SAFETY", @"只保留最近一份安全备份")
                         message:WQML(@"STORAGE_PRUNE_SAFETY_CONFIRM",
                                      @"按 App 保留最新的一份「恢复前自动安全备份」，删除更早的。普通备份不受影响。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAN", @"清理")
                                              style:UIAlertActionStyleDestructive
                                              handler:^(__unused UIAlertAction *action) {
        [self runPruneSafety];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSSet<NSString *> *)protectedPaths
{
    return [NSSet setWithArray:[WQMRestoreService pendingRecoveryBackupPaths]];
}

- (void)runCleanupWithOptions:(WQMStorageCleanupOptions)options title:(NSString *)title
{
    if (![WQMLongOperationBanner startOperationWithTitle:title status:nil cancelHandler:nil]) return;
    NSSet<NSString *> *protectedPaths = [self protectedPaths];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        unsigned long long freed = 0;
        NSError *cleanupError = nil;
        BOOL cleaned = [WQMStorageService cleanupWithOptions:options
                                                    excluding:protectedPaths
                                                   freedBytes:&freed
                                                        error:&cleanupError];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (cleaned) {
                    [WQMAlertPresenter presentAlertWithTitle:WQML(@"STORAGE_CLEANED_TITLE", @"已清理")
                                                     message:[NSString stringWithFormat:
                                                              WQML(@"STORAGE_CLEANED_MESSAGE", @"已释放 %@"),
                                                              WQMFormatBytes(freed)]];
                } else {
                    [WQMAlertPresenter presentAlertWithTitle:WQML(@"STORAGE_CLEAN_FAILED_TITLE", @"清理未完成")
                                                     message:[NSString stringWithFormat:
                                                              WQML(@"STORAGE_CLEAN_FAILED_MESSAGE", @"已释放 %@，其余未能删除：%@"),
                                                              WQMFormatBytes(freed),
                                                              cleanupError.localizedDescription ?: @""]];
                }
            }];
        });
    });
}

- (void)runPruneSafety
{
    NSString *title = WQML(@"STORAGE_PRUNE_SAFETY", @"只保留最近一份安全备份");
    if (![WQMLongOperationBanner startOperationWithTitle:title status:nil cancelHandler:nil]) return;
    NSSet<NSString *> *protectedPaths = [self protectedPaths];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        unsigned long long freed = 0;
        NSUInteger removed = [WQMStorageService pruneSafetyBackupsKeeping:1
                                                                excluding:protectedPaths
                                                              deletedBytes:&freed];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                NSString *message = removed > 0
                    ? [NSString stringWithFormat:WQML(@"STORAGE_PRUNED_MESSAGE", @"删除 %lu 份，释放 %@"),
                       (unsigned long)removed, WQMFormatBytes(freed)]
                    : WQML(@"STORAGE_NOTHING_TO_CLEAN", @"没有需要清理的内容");
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"STORAGE_PRUNED_TITLE", @"已处理")
                                                 message:message];
            }];
        });
    });
}

@end

