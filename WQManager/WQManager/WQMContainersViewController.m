//
//  WQMContainersViewController.m
//  WQManager
//

#import "WQMContainersViewController.h"
#import "WQMAlertPresenter.h"
#import "WQMSpaceLensViewController.h"
#import "WQMContainerOverview.h"
#import "WQMContainerOverviewService.h"
#import "WQMBackupListCells.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMPathBarView.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"
#import "WQMFileAccessMark.h"

#import <math.h>

typedef NS_ENUM(NSInteger, WQMContainerSection) {
    /// Name-inferred, verified and shared owners together.
    WQMContainerSectionInferred = 0,
    WQMContainerSectionUnidentified,
    WQMContainerSectionCount,
};

#pragma mark - Look

static NSString *WQMContainersSectionTitle(NSInteger section)
{
    switch ((WQMContainerSection)section) {
        case WQMContainerSectionInferred: return WQML(@"CONTAINERS_SECTION_INFERRED", @"名称推断");
        case WQMContainerSectionUnidentified: return WQML(@"CONTAINERS_SECTION_UNIDENTIFIED", @"未识别");
        default: return @"";
    }
}

/// "2.43 GB" as a large number and a grey unit.
static NSAttributedString *WQMContainersSizeText(NSString *formatted, CGFloat scale)
{
    UIFont *numberFont = WQMMotionTabularFont(WQMScaledFont(34 * scale, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *unitFont = WQMScaledFont(22 * scale, UIFontWeightSemibold, UIFontTextStyleTitle2, 38);
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: UIColor.labelColor, NSKernAttributeName: @(-0.6)}];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
                attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.tertiaryLabelColor}]];
    }
    return text;
}

#pragma mark - Section header

/// A group's name and count, with an ⓘ that opens the group's long explanation underneath.
@interface WQMContainerSectionHeader : UIView
@property (nonatomic) NSInteger section;
@property (nonatomic, copy, nullable) void (^infoHandler)(NSInteger section);
@property (nonatomic, readonly) BOOL expanded;
- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count note:(nullable NSString *)note;
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated;
@end

@implementation WQMContainerSectionHeader {
    UILabel *_titleLabel;
    UILabel *_countLabel;
    UIButton *_infoButton;
    UILabel *_noteLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(18, UIFontWeightSemibold, UIFontTextStyleTitle3, 30);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        _countLabel = [UILabel new];
        _countLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _countLabel.adjustsFontForContentSizeCategory = YES;
        _countLabel.textColor = UIColor.secondaryLabelColor;
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIView *spacer = [UIView new];
        [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];

        _infoButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_infoButton setImage:[UIImage systemImageNamed:@"info"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]]
                     forState:UIControlStateNormal];
        _infoButton.tintColor = UIColor.secondaryLabelColor;
        _infoButton.backgroundColor = WQMSoftFillColor();
        _infoButton.layer.cornerRadius = 13;
        _infoButton.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_infoButton.widthAnchor constraintEqualToConstant:26],
                                                  [_infoButton.heightAnchor constraintEqualToConstant:26]]];
        [_infoButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_infoButton addTarget:self action:@selector(infoTapped) forControlEvents:UIControlEventTouchUpInside];
        _infoButton.accessibilityLabel = WQML(@"CONTAINERS_INFO", @"说明");

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _countLabel, spacer, _infoButton]];
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;

        _noteLabel = [UILabel new];
        _noteLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _noteLabel.adjustsFontForContentSizeCategory = YES;
        _noteLabel.textColor = UIColor.secondaryLabelColor;
        _noteLabel.numberOfLines = 0;
        _noteLabel.hidden = YES;
        _noteLabel.alpha = 0;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[row, _noteLabel]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *bottom = [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:20],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
            bottom,
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count note:(NSString *)note
{
    _titleLabel.text = title;
    _countLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    _countLabel.accessibilityLabel = [NSString stringWithFormat:WQML(@"CONTAINERS_COUNT", @"%lu 个"), (unsigned long)count];
    _noteLabel.text = note;
    _infoButton.hidden = note.length == 0;
}

- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated
{
    // No expand animation: the note appears and disappears at once, so
    // it never overlaps the rows below (ucoooa 2026-12-15).
    (void)animated;
    _expanded = expanded;
    _infoButton.accessibilityValue = expanded ? WQML(@"HISTORY_EXPANDED", @"已展开") : WQML(@"HISTORY_COLLAPSED", @"已收起");
    _noteLabel.hidden = !expanded;
    _noteLabel.alpha = expanded ? 1 : 0;
    _infoButton.transform = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI * 0.999) : CGAffineTransformIdentity;
}

- (void)infoTapped
{
    if (self.infoHandler) self.infoHandler(self.section);
}

/// The ⓘ is drawn as a 26pt disc; its touch target is 44pt square.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (!_infoButton.hidden && _infoButton.userInteractionEnabled) {
        CGRect frame = [_infoButton convertRect:_infoButton.bounds toView:self];
        CGRect target = CGRectInset(frame,
                                    -MAX(0, (44 - CGRectGetWidth(frame)) / 2),
                                    -MAX(0, (44 - CGRectGetHeight(frame)) / 2));
        if (CGRectContainsPoint(target, point)) return _infoButton;
    }
    return [super hitTest:point withEvent:event];
}

@end

#pragma mark - Row

/// One container in the home app-list style: the owning app's icon on a
/// round disc at the left, its name over the container identifier, the
/// size and a chevron on the right.
@interface WQMContainerRowCell : UITableViewCell
@property (nonatomic, strong, readonly) UIView *capsule;
- (void)configureWithIdentifier:(NSString *)identifier
                         owners:(NSArray<NSString *> *)owners
                           size:(NSString *)size
                       readable:(BOOL)readable
                       noAccess:(BOOL)noAccess;
@end

@implementation WQMContainerRowCell {
    WQMBackupIconDisc *_iconDisc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIImageView *_chevron;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _capsule = [UIView new];
        _capsule.backgroundColor = WQMSoftFillColor();
        _capsule.layer.cornerRadius = 30;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_capsule];

        // Same disc as the home app list: 48pt white circle, 30pt icon.
        _iconDisc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _iconDisc.iconView.cornerRatio = 8.0 / 30;
        [_iconDisc setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_iconDisc setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];

        // Name over identifier, as on the home app list: 16pt semibold
        // over 12pt monospaced secondary, each on one line, cut in the
        // middle so the head and the tail stay readable.
        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _detailLabel = [UILabel new];
        _detailLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]
            maximumPointSize:22];
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.numberOfLines = 1;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        for (UILabel *label in @[_nameLabel, _detailLabel]) {
            [label setContentHuggingPriority:UILayoutPriorityDefaultLow
                                     forAxis:UILayoutConstraintAxisHorizontal];
            [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        }
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.alignment = UIStackViewAlignmentFill;
        texts.spacing = 4;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow
                                 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];

        _sizeLabel = [UILabel new];
        _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
        _sizeLabel.adjustsFontForContentSizeCategory = YES;
        _sizeLabel.textColor = UIColor.labelColor;
        _sizeLabel.textAlignment = NSTextAlignmentRight;
        _sizeLabel.numberOfLines = 2;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel.widthAnchor constraintLessThanOrEqualToConstant:96].active = YES;
        _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleMedium]]];
        _chevron.tintColor = UIColor.tertiaryLabelColor;
        [_chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *lead = [[UIStackView alloc] initWithArrangedSubviews:@[_iconDisc, texts]];
        lead.spacing = 12;
        lead.alignment = UIStackViewAlignmentCenter;
        [lead setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [lead setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *stack = [[UIStackView alloc]
            initWithArrangedSubviews:@[lead, _sizeLabel, _chevron]];
        stack.spacing = 10;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:stack];

        // Home app-list geometry: card 5pt above and below the row,
        // content inset 9pt inside the card.
        [NSLayoutConstraint activateConstraints:@[
            [_capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:_capsule.topAnchor constant:9],
            [stack.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:9],
            [stack.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-9],
            [stack.bottomAnchor constraintEqualToAnchor:_capsule.bottomAnchor constant:-9],
        ]];
    }
    return self;
}

- (void)configureWithIdentifier:(NSString *)identifier
                         owners:(NSArray<NSString *> *)owners
                           size:(NSString *)size
                       readable:(BOOL)readable
                       noAccess:(BOOL)noAccess
{
    // The name on top: every owner the row used to list, joined on the
    // one line; unidentified containers say so. The first owner's icon
    // stands for the row at the left.
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSString *owner in owners) [names addObject:wq_display_name(owner) ?: owner];
    NSString *name = names.count
        ? [names componentsJoinedByString:@"、"]
        : WQML(@"CONTAINERS_SECTION_UNIDENTIFIED", @"未识别");
    _nameLabel.text = name;
    [_iconDisc setBundleIdentifier:owners.firstObject displayName:name];
    _iconDisc.alpha = noAccess ? 0.45 : 1;
    // The identifier underneath; the no-access mark rides at its tail,
    // where middle truncation keeps it visible.
    _detailLabel.text = noAccess
        ? [NSString stringWithFormat:@"%@ · %@", identifier, WQMNoAccessText()]
        : identifier;
    _sizeLabel.text = size;
    _chevron.hidden = !readable;
    _nameLabel.textColor = noAccess ? UIColor.secondaryLabelColor : UIColor.labelColor;
    _sizeLabel.textColor = noAccess ? UIColor.secondaryLabelColor : UIColor.labelColor;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", name, identifier, size];
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_capsule, highlighted);
}

- (UITargetedPreview *)targetedCardPreview
{
    [self layoutIfNeeded];
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:_capsule.frame
                                                        cornerRadius:_capsule.layer.cornerRadius];
    return [[UITargetedPreview alloc] initWithView:self parameters:parameters];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _capsule]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - Controller

@interface WQMContainersViewController ()
@property (nonatomic, strong, nullable) WQMContainerOverview *overview;
@property (nonatomic, strong, nullable) WQMContainerOverviewResult *result;
@property (nonatomic, copy) NSArray<NSArray<WQMContainerEntry *> *> *sections;
@property (nonatomic, strong, nullable) WQScanCancellation *cancellation;
@property (nonatomic) BOOL loading;
@property (nonatomic) CGFloat lastHeaderWidth;
@property (nonatomic, strong, nullable) UIView *summaryHeader;
@end

/// The last completed result, kept across page instances so re-entering
/// shows the previous list at once while a fresh read runs behind it.
/// The disk snapshot covers the first entry after a relaunch.
static WQMContainerOverview *WQMLastContainersOverview;
static WQMContainerOverviewResult *WQMLastContainersResult;

static NSString *WQMContainersCachePath(void)
{
    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [[caches stringByAppendingPathComponent:@"WQManager"]
        stringByAppendingPathComponent:@"containers-overview-v1.json"];
}

static WQMContainerOverview *WQMContainersCachedOverview(void)
{
    if (WQMLastContainersOverview) return WQMLastContainersOverview;
    NSData *data = [NSData dataWithContentsOfFile:WQMContainersCachePath()];
    if (!data.length) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    WQMLastContainersOverview =
        [WQMContainerOverview overviewWithDictionary:json];
    return WQMLastContainersOverview;
}

static void WQMContainersSaveCache(WQMContainerOverview *overview,
                                   WQMContainerOverviewResult *result)
{
    WQMLastContainersOverview = overview;
    WQMLastContainersResult = result;
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:overview.dictionaryRepresentation options:0 error:nil];
    if (!data.length) return;
    NSString *path = WQMContainersCachePath();
    [NSFileManager.defaultManager
        createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    [data writeToFile:path atomically:YES];
}

/// App Group containers only, split name-inferred / unidentified, largest
/// first in each group; unknown sizes last.
static NSArray<NSArray<WQMContainerEntry *> *> *WQMContainersSections(WQMContainerOverview *overview)
{
    NSMutableArray<WQMContainerEntry *> *inferred = [NSMutableArray array];
    NSMutableArray<WQMContainerEntry *> *unidentified = [NSMutableArray array];
    for (WQMContainerEntry *entry in overview.entries) {
        if (entry.kind != WQMContainerKindSharedGroup) continue;
        if (entry.ownership == WQMContainerOwnershipUnknown) [unidentified addObject:entry];
        else [inferred addObject:entry];
    }
    NSComparator bySize = ^NSComparisonResult(WQMContainerEntry *a, WQMContainerEntry *b) {
        if (a.sizeBytes != b.sizeBytes) return a.sizeBytes > b.sizeBytes ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeKnown != b.sizeKnown) return a.sizeKnown ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult byIdentifier = [a.identifier ?: @"" compare:b.identifier ?: @""];
        if (byIdentifier != NSOrderedSame) return byIdentifier;
        return [a.path compare:b.path];
    };
    [inferred sortUsingComparator:bySize];
    [unidentified sortUsingComparator:bySize];
    return @[inferred, unidentified];
}

static NSString *WQMContainersEntrySizeText(WQMContainerEntry *entry)
{
    if (entry.sizeKnown) return WQMFormatBytes(entry.sizeBytes);
    if (!entry.probed || !entry.readable) return WQML(@"CONTAINERS_SIZE_UNREADABLE", @"大小未统计");
    if (entry.sizeBytes > 0) {
        return [NSString stringWithFormat:WQML(@"CONTAINERS_SIZE_AT_LEAST", @"至少 %@"),
                WQMFormatBytes(entry.sizeBytes)];
    }
    return WQML(@"CONTAINERS_SIZE_UNKNOWN", @"大小未知");
}

@implementation WQMContainersViewController {
    UILabel *_totalLabel;
    WQMMotionCounter *_totalCounter;
    NSArray<WQMContainerSectionHeader *> *_sectionHeaders;
    UIView *_emptyFooter;
    NSMutableIndexSet *_expandedSections;
    BOOL _hasShownResult;
    BOOL _bannerShown;
    BOOL _rowsEntering;
    NSUInteger _rowsEntered;
}

- (instancetype)init
{
    // Grouped keeps the section headers in the flow instead of pinning them over the rows.
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
        _expandedSections = [NSMutableIndexSet new];
        _totalCounter = [WQMMotionCounter new];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"APP_TOOL_SHARED_DATA", @"App共享容器");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"containers.table";
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    [self.tableView registerClass:WQMContainerRowCell.class forCellReuseIdentifier:@"container"];

    UIRefreshControl *refresh = [UIRefreshControl new];
    refresh.tintColor = WQMTheme.accentColor;
    [refresh addTarget:self action:@selector(reloadManual) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    // Previous list first, fresh read behind it, no banner. First ever
    // entry has no cache, so the reading banner shows
    // until the list fills in.
    WQMContainerOverview *cached = WQMContainersCachedOverview();
    if (cached) {
        self.overview = cached;
        self.result = WQMLastContainersResult;
        _hasShownResult = YES;
        [self rebuildSections];
        [self.tableView reloadData];
        [self updateHeader];
    }
    [self reloadAutomatic];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) [self.cancellation cancel];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width > 0 && fabs(width - self.lastHeaderWidth) > 0.5) {
        BOOL resized = self.lastHeaderWidth > 0;
        self.lastHeaderWidth = width;
        if (self.overview && !self.summaryHeader) [self updateHeader];
        else [self sizeHeader];
        if (resized && self.overview) [self.tableView reloadData];
    }
}

#pragma mark - Loading

- (void)reloadAutomatic { [self reloadManual:NO]; }
- (void)reloadManual { [self reloadManual:YES]; }

/// Background read: with a previous list on screen the operation slot is
/// claimed quietly, so starting another
/// long operation meanwhile still gets the busy alert. With nothing to
/// show yet (first entry, no cache) the reading banner shows instead.
/// A manual refresh that cannot claim the slot says so; an automatic one
/// with a cached list on screen just waits for the next entry.
- (void)reloadManual:(BOOL)manual
{
    if (self.loading) return;
    BOOL showBanner = !self.overview;
    BOOL claimed = showBanner
        ? [WQMLongOperationBanner
              startOperationWithTitle:WQML(@"CONTAINERS_LOADING", @"正在读取容器…")
                               status:nil cancelHandler:nil]
        : [WQMLongOperationBanner tryClaimQuietOperation];
    if (!claimed) {
        [self.refreshControl endRefreshing];
        if (!showBanner && manual) {
            [WQMAlertPresenter presentAlertWithTitle:
                WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        }
        return;
    }
    _bannerShown = showBanner;
    self.loading = YES;
    WQScanCancellation *cancellation = [WQScanCancellation new];
    self.cancellation = cancellation;
    WQMContainerOverviewService *service = [WQMContainerOverviewService new];
    [service buildWithCancellation:cancellation progress:nil
                        completion:^(WQMContainerOverviewResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancellation != cancellation) return;
            if (self->_bannerShown) {
                self->_bannerShown = NO;
                [WQMLongOperationBanner.shared hide];
            } else {
                [WQMLongOperationBanner.shared releaseQuietOperation];
            }
            self.loading = NO;
            [self.refreshControl endRefreshing];
            if (result.cancelled) return;
            self.result = result;
            self.overview = result.overview;
            WQMContainersSaveCache(result.overview, result);
            [self rebuildSections];
            BOOL first = !self->_hasShownResult;
            self->_hasShownResult = YES;
            self->_rowsEntering = first && !WQMTheme.shouldReduceMotion;
            self->_rowsEntered = 0;
            [self.tableView reloadData];
            [self updateHeader];
            [self playSummaryEntranceCountingFrom:first ? 0 : -1];
        });
    }];
}

- (void)rebuildSections
{
    WQMContainerOverview *overview = self.overview;
    if (!overview) { self.sections = @[]; return; }
    self.sections = WQMContainersSections(overview);
    [self rebuildSectionHeaders];
}

#pragma mark - Header

/// The overview card (total and distribution bar) and, when
/// something needs saying, an orange note under it.
/// The file list's path row for this list: segments are not tappable
/// here, plus the copy button.
- (UIView *)buildPathRow
{
    NSString *root = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSMutableArray<NSString *> *segments = [NSMutableArray new];
    for (NSString *component in root.pathComponents) {
        if ([component isEqualToString:@"/"]) continue;
        [segments addObject:segments.count ? component
                                           : [@"/" stringByAppendingString:component]];
    }
    WQMPathBarView *bar = [WQMPathBarView new];
    [bar setSegments:segments rootIsBold:NO];
    bar.segmentsTappable = NO;
    __weak typeof(self) weakSelf = self;
    bar.copyHandler = ^{ [weakSelf copyRootPath]; };
    return bar;
}

- (void)copyRootPath
{
    UIPasteboard.generalPasteboard.string =
        @"/private/var/mobile/Containers/Shared/AppGroup";
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
}

- (void)updateHeader
{
    WQMContainerOverview *overview = self.overview;
    if (!overview) return;
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return;

    NSUInteger groupCount = [overview entriesOfKind:WQMContainerKindSharedGroup].count;

    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    UILabel *caption = [UILabel new];
    caption.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    caption.textColor = UIColor.secondaryLabelColor;
    caption.numberOfLines = 0;
    caption.text = [NSString stringWithFormat:WQML(@"CONTAINERS_SUMMARY", @"共享容器 %lu 个"),
                    (unsigned long)groupCount];

    _totalLabel = [UILabel new];
    _totalLabel.accessibilityIdentifier = @"containers.total";
    unsigned long long total = [overview knownBytesOfKind:WQMContainerKindSharedGroup];
    _totalLabel.attributedText = WQMContainersSizeText(WQMFormatBytes(total), 1);
    _totalLabel.accessibilityLabel = WQMFormatBytes(total);

    NSMutableArray<UIView *> *cardViews = [@[caption, _totalLabel] mutableCopy];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    if (self.result.sources & WQMContainerSourceOwnEntitlement) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_OWN", @"本机授权")];
    }
    if (self.result.sources & WQMContainerSourceContainerQuery) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_QUERY", @"容器查询")];
    }
    if (self.result.sources & WQMContainerSourceLaunchServices) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_LS", @"LaunchServices")];
    }
    if (sources.count) {
        UILabel *source = [UILabel new];
        source.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        source.textColor = UIColor.tertiaryLabelColor;
        source.numberOfLines = 0;
        source.text = [NSString stringWithFormat:WQML(@"CONTAINERS_SOURCES", @"来源：%@"),
                       [sources componentsJoinedByString:@" + "]];
        [cardViews addObject:source];
    }
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:cardViews];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 2;
    [content setCustomSpacing:6 afterView:_totalLabel];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];

    // What the orange note says. "零个共享容器" is a signing fact here, not an
    // empty device: without the App Group entitlement container_query returns
    // nothing, while extension containers still come from LaunchServices. Say it
    // instead of implying the device has no shared containers.
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!self.loading && !self.result.appGroupEntitled) {
        // Name the groups iOS actually handed over: an empty list means the
        // signer dropped the key, a list with another identifier means the
        // profile carried a different App Group. Both look like "0 containers".
        NSString *groups = self.result.entitlementGroups.count
            ? [self.result.entitlementGroups componentsJoinedByString:@", "]
            : WQML(@"CONTAINERS_NO_APP_GROUP_NONE", @"无");
        [lines addObject:[NSString stringWithFormat:
                          WQML(@"CONTAINERS_NO_APP_GROUP",
                               @"本构建没有可用的 App Group，所以列不出共享容器，其他 App 的数据也读不到。系统给这个 App 的 App Group：%@。签名时保留 group.mumu.wqmanager 后重装即可。"),
                          groups]];
    }
    if (self.result.truncatedGroups) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_TRUNCATED", @"容器太多，只列出前 %lu 个"),
                          (unsigned long)400]];
    }
    NSUInteger unknownSize = 0, unreadable = 0;
    for (NSArray<WQMContainerEntry *> *rows in self.sections) {
        for (WQMContainerEntry *entry in rows) {
            if (!entry.probed) continue;
            if (!entry.sizeKnown && entry.sizeBytes == 0) unknownSize++;
            if (!entry.readable) unreadable++;
        }
    }
    if (unknownSize) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_UNKNOWN_SIZE_COUNT", @"%lu 个容器大小未知"),
                          (unsigned long)unknownSize]];
    }
    if (unreadable) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_UNREADABLE_COUNT", @"%lu 个容器无法读取"),
                          (unsigned long)unreadable]];
    }

    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObjects:[self buildPathRow], card, nil];
    if (lines.count) [parts addObject:[self noteViewWithLines:lines]];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:parts];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 1)];
    container.accessibilityIdentifier = @"containers.summary";
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:container.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-4],
    ]];
    self.summaryHeader = container;
    [self sizeHeader];
}

/// The orange note: a round "!" and the lines that need attention, one per line.
- (UIView *)noteViewWithLines:(NSArray<NSString *> *)lines
{
    UIView *note = [UIView new];
    note.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        UIColor *base = [WQMTheme.heroCardColor resolvedColorWithTraitCollection:traits];
        CGFloat r, g, b, a;
        [base getRed:&r green:&g blue:&b alpha:&a];
        UIColor *orange = [UIColor.systemOrangeColor resolvedColorWithTraitCollection:traits];
        CGFloat orr, og, ob, oa;
        [orange getRed:&orr green:&og blue:&ob alpha:&oa];
        CGFloat mix = 0.14;
        return [UIColor colorWithRed:r + (orr - r) * mix green:g + (og - g) * mix blue:b + (ob - b) * mix alpha:1];
    }];
    note.layer.cornerRadius = WQMTheme.mediumRadius;
    note.layer.cornerCurve = kCACornerCurveContinuous;
    note.accessibilityIdentifier = @"containers.note";

    UILabel *mark = [UILabel new];
    mark.text = @"!";
    mark.font = [UIFont systemFontOfSize:13 weight:UIFontWeightHeavy];
    mark.textColor = UIColor.whiteColor;
    mark.textAlignment = NSTextAlignmentCenter;
    mark.backgroundColor = UIColor.systemOrangeColor;
    mark.layer.cornerRadius = 11;
    mark.clipsToBounds = YES;
    mark.isAccessibilityElement = NO;
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[mark.widthAnchor constraintEqualToConstant:22],
                                              [mark.heightAnchor constraintEqualToConstant:22]]];
    UIView *markColumn = [UIView new];
    [markColumn addSubview:mark];
    [NSLayoutConstraint activateConstraints:@[
        [mark.topAnchor constraintEqualToAnchor:markColumn.topAnchor],
        [mark.leadingAnchor constraintEqualToAnchor:markColumn.leadingAnchor],
        [mark.trailingAnchor constraintEqualToAnchor:markColumn.trailingAnchor],
        [mark.bottomAnchor constraintLessThanOrEqualToAnchor:markColumn.bottomAnchor],
    ]];

    UILabel *text = [UILabel new];
    text.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    text.textColor = UIColor.labelColor;
    text.numberOfLines = 0;
    text.text = [lines componentsJoinedByString:@"\n"];
    text.accessibilityIdentifier = @"containers.note.text";

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[markColumn, text]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentTop;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [note addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:note.topAnchor constant:12],
        [row.leadingAnchor constraintEqualToAnchor:note.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:note.trailingAnchor constant:-14],
        [row.bottomAnchor constraintEqualToAnchor:note.bottomAnchor constant:-12],
    ]];
    return note;
}

/// Fits the header to the table's width and hands it over again.
- (void)sizeHeader
{
    UIView *container = self.summaryHeader;
    CGFloat width = self.tableView.bounds.size.width;
    if (!container || width <= 0) return;
    container.frame = CGRectMake(0, 0, width, container.frame.size.height);
    CGSize size = [container systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    container.frame = CGRectMake(0, 0, width, ceil(size.height));
    self.tableView.tableHeaderView = container;
}

/// The total counts up. `from` below zero leaves the total as it is.
- (void)playSummaryEntranceCountingFrom:(double)from
{
    if (WQMTheme.shouldReduceMotion || from < 0) return;
    [self.tableView layoutIfNeeded];
    NSString *formatted = WQMFormatBytes([self.overview knownBytesOfKind:WQMContainerKindSharedGroup]);
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    if (space.location == NSNotFound) return;
    NSString *unit = [formatted substringFromIndex:space.location];
    NSString *numberText = [formatted substringToIndex:space.location];
    double target = [[numberText stringByReplacingOccurrencesOfString:@"," withString:@""] doubleValue];
    if (target <= 0) return;
    BOOL whole = [numberText rangeOfString:@"."].location == NSNotFound;
    UILabel *label = _totalLabel;
    [_totalCounter countFrom:0 to:target duration:0.9 update:^(double value, BOOL finished) {
        NSString *text = finished ? formatted
            : [[NSString stringWithFormat:whole ? @"%.0f" : @"%.2f", value] stringByAppendingString:unit];
        label.attributedText = WQMContainersSizeText(text, 1);
    }];
}

#pragma mark - Section headers

- (NSString *)noteForSection:(NSInteger)section
{
    switch ((WQMContainerSection)section) {
        case WQMContainerSectionInferred:
            return WQML(@"CONTAINERS_FOOTER_INFERRED",
                        @"已验证归属与名称推断都在这一组：本机自己的 App Group 由签名授权确认；group.<bundle id> 只是命名习惯，系统没有声明成员关系，仅作线索。");
        case WQMContainerSectionUnidentified:
            return WQML(@"CONTAINERS_FOOTER_UNKNOWN",
                        @"非越狱设备上读不到其他 App 的 entitlements，共享容器也只会报告自己的 group id，因此成员关系没有可读来源。这些容器按身份去重统计，归属保持未知。写入与恢复另行评估。");
        default:
            return nil;
    }
}

/// One header per group, kept for the life of a result so its open/closed
/// state survives scrolling.
- (void)rebuildSectionHeaders
{
    NSMutableArray<WQMContainerSectionHeader *> *headers = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    for (NSInteger section = 0; section < WQMContainerSectionCount; section++) {
        WQMContainerSectionHeader *header = [WQMContainerSectionHeader new];
        header.section = section;
        header.accessibilityIdentifier = [NSString stringWithFormat:@"containers.section.%ld", (long)section];
        NSUInteger count = (NSUInteger)section < self.sections.count ? self.sections[(NSUInteger)section].count : 0;
        [header configureWithTitle:WQMContainersSectionTitle(section) count:count note:[self noteForSection:section]];
        [header setExpanded:[_expandedSections containsIndex:(NSUInteger)section] animated:NO];
        header.infoHandler = ^(NSInteger tapped) { [weakSelf toggleNoteInSection:tapped]; };
        [headers addObject:header];
    }
    _sectionHeaders = headers;
    _emptyFooter = nil;
}

- (void)toggleNoteInSection:(NSInteger)section
{
    if ((NSUInteger)section >= _sectionHeaders.count) return;
    BOOL open = ![_expandedSections containsIndex:(NSUInteger)section];
    if (open) [_expandedSections addIndex:(NSUInteger)section];
    else [_expandedSections removeIndex:(NSUInteger)section];
    WQMContainerSectionHeader *header = _sectionHeaders[(NSUInteger)section];
    [header setExpanded:open animated:NO];
    [UIView performWithoutAnimation:^{ [self.tableView performBatchUpdates:nil completion:nil]; }];
}

- (CGFloat)fittingHeightOfView:(UIView *)view
{
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return 44;
    view.frame = CGRectMake(0, 0, width, MAX(view.frame.size.height, 1));
    CGSize size = [view systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                      withHorizontalFittingPriority:UILayoutPriorityRequired
                            verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return ceil(size.height);
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    if (!self.overview) return 0;
    return WQMContainerSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section < 0 || (NSUInteger)section >= self.sections.count) return 0;
    return (NSInteger)self.sections[(NSUInteger)section].count;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    if (section < 0 || (NSUInteger)section >= self.sections.count || !self.sections[(NSUInteger)section].count) return nil;
    if (_sectionHeaders.count != WQMContainerSectionCount) [self rebuildSectionHeaders];
    return _sectionHeaders[(NSUInteger)section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    if (section < 0 || (NSUInteger)section >= self.sections.count || !self.sections[(NSUInteger)section].count) return CGFLOAT_MIN;
    if (_sectionHeaders.count != WQMContainerSectionCount) [self rebuildSectionHeaders];
    return [self fittingHeightOfView:_sectionHeaders[(NSUInteger)section]];
}

- (BOOL)showsEmptyExplanationInSection:(NSInteger)section
{
    return section == WQMContainerSectionInferred && ![self.overview entriesOfKind:WQMContainerKindSharedGroup].count && !self.loading;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    // The long explanations live behind each group's ⓘ; only an empty list says why here.
    return [self showsEmptyExplanationInSection:section] ? [self emptyExplanation] : nil;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    if (![self showsEmptyExplanationInSection:section]) return nil;
    if (!_emptyFooter) {
        UILabel *label = [UILabel new];
        label.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        label.textColor = UIColor.secondaryLabelColor;
        label.numberOfLines = 0;
        label.text = [self emptyExplanation];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *footer = [UIView new];
        footer.accessibilityIdentifier = @"containers.empty";
        [footer addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:footer.topAnchor constant:18],
            [label.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:20],
            [label.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-20],
            [label.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-12],
        ]];
        _emptyFooter = footer;
    }
    return _emptyFooter;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section
{
    if (![self showsEmptyExplanationInSection:section]) return CGFLOAT_MIN;
    [self tableView:tableView viewForFooterInSection:section];
    return [self fittingHeightOfView:_emptyFooter];
}

/// Why the list is empty. A collector that produced no source at all is not the
/// same as one that looked and found nothing, so both are spelled out.
- (NSString *)emptyExplanation
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!self.result.sources) {
        [lines addObject:WQML(@"CONTAINERS_NO_SOURCE",
                              @"没有任何容器来源可用：LaunchServices 数据库与容器查询都没有返回结果。签名授权缺失时，本机 App Group 也不可见。")];
    } else {
        [lines addObject:WQML(@"CONTAINERS_EMPTY_DETAIL",
                              @"这次没有找到共享容器。共享容器来自容器管理器查询。")];
    }
    return [lines componentsJoinedByString:@"\n"];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMContainerEntry *entry = [self entryAtIndexPath:indexPath];
    if (!entry) return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    WQMContainerRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"container" forIndexPath:indexPath];
    [cell configureWithIdentifier:entry.identifier ?: entry.path
                           owners:entry.owners
                             size:[self sizeTextForEntry:entry]
                         readable:entry.readable
                         noAccess:entry.probed && !entry.readable];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"containers.row.%ld.%ld",
                                    (long)indexPath.section, (long)indexPath.row];
    cell.accessibilityHint = entry.readable ? WQML(@"CONTAINERS_BROWSE", @"只读浏览") : nil;
    return cell;
}

/// The first rows of a fresh result rise in one after another, once.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_rowsEntering || ![cell isKindOfClass:WQMContainerRowCell.class]) return;
    if (_rowsEntered >= 10) { _rowsEntering = NO; return; }
    WQMMotionRiseIn(((WQMContainerRowCell *)cell).capsule, 0.5, 0.25 + 0.05 * _rowsEntered);
    _rowsEntered++;
    if (_rowsEntered == 1) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) self->_rowsEntering = NO;
        });
    }
}

/// Actions are exposed through a context menu instead of a swipe so the row
/// keeps a single tap target for browsing.
- (UIMenu *)menuForEntry:(WQMContainerEntry *)entry
{
    NSString *path = entry.path;
    NSString *title = entry.identifier ?: path.lastPathComponent;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    NSString *open = [self canCleanupEntry:entry]
        ? WQML(@"CONTAINERS_BROWSE_CLEANABLE", @"浏览（可清理）")
        : WQML(@"CONTAINERS_BROWSE", @"只读浏览");
    UIAction *browseAction = [UIAction actionWithTitle:open
                                           image:[UIImage systemImageNamed:@"folder"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        [weakSelf openBrowserForEntry:entry title:title];
    }];
    // Probed and unreadable: browsing is shown disabled. Unprobed is not
    // known yet, so it stays tappable.
    if (entry.probed && !entry.readable) {
        browseAction.attributes |= UIMenuElementAttributesDisabled;
    }
    [actions addObject:browseAction];
    [actions addObject:[UIAction actionWithTitle:WQML(@"CONTAINERS_COPY_PATH", @"复制路径")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        UIPasteboard.generalPasteboard.string = path;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
    }]];
    return [UIMenu menuWithChildren:actions];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if (indexPath.section >= (NSInteger)self.sections.count) return nil;
    NSArray<WQMContainerEntry *> *rows = self.sections[(NSUInteger)indexPath.section];
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= rows.count) return nil;
    WQMContainerEntry *entry = rows[(NSUInteger)indexPath.row];
    return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [self menuForEntry:entry];
    }];
}


- (nullable UITargetedPreview *)tableView:(UITableView *)tableView
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForConfiguration:configuration inTableView:tableView];
}

- (nullable UITargetedPreview *)tableView:(UITableView *)tableView
    previewForDismissingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
    return [self cardPreviewForConfiguration:configuration inTableView:tableView];
}

- (nullable UITargetedPreview *)cardPreviewForConfiguration:(UIContextMenuConfiguration *)configuration
                                               inTableView:(UITableView *)tableView
{
    id identifier = configuration.identifier;
    NSIndexPath *indexPath = [identifier isKindOfClass:NSIndexPath.class] ? identifier : nil;
    UITableViewCell *cell = indexPath ? [tableView cellForRowAtIndexPath:indexPath] : nil;
    if (![cell isKindOfClass:WQMContainerRowCell.class]) return nil;
    return [(WQMContainerRowCell *)cell targetedCardPreview];
}

- (NSString *)sizeTextForEntry:(WQMContainerEntry *)entry
{
    return WQMContainersEntrySizeText(entry);
}

- (WQMContainerEntry *)entryAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section < 0 || (NSUInteger)indexPath.section >= self.sections.count) return nil;
    NSArray<WQMContainerEntry *> *rows = self.sections[(NSUInteger)indexPath.section];
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= rows.count) return nil;
    return rows[(NSUInteger)indexPath.row];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQMContainerEntry *entry = [self entryAtIndexPath:indexPath];
    if (!entry) return;
    [self openBrowserForEntry:entry title:entry.identifier ?: entry.path.lastPathComponent];
}

/// Cleanup is offered only for the shared group this build is entitled to: the
/// Cleanup needs a container this process can actually read; write access was
/// measured on device (a foreign group accepted a create-plus-unlink probe), so
/// gating on ownership alone would hide a capability that exists. The warning in
/// the browser carries the risk instead: the owner of a foreign group is
/// unprovable and the other app loses the files immediately.
///
/// A group with no container-manager identifier is browse-only: a move out of
/// it could not prove, right before it happens, that the folder is still that
/// group.
- (BOOL)canCleanupEntry:(WQMContainerEntry *)entry
{
    if (entry == nil || entry.kind != WQMContainerKindSharedGroup || !entry.readable) return NO;
    return entry.identifier.length > 0;
}

- (void)openBrowserForEntry:(WQMContainerEntry *)entry title:(NSString *)title
{
    if (![self canCleanupEntry:entry] && !entry.readable) {
        [self presentUnreadable:title];
        return;
    }
    // Same page as browsing an app container: card file list, tappable
    // path breadcrumb on top, one capsule of top buttons, new-folder icon.
    WQMSpaceLensViewController *browser =
        [[WQMSpaceLensViewController alloc] initWithPath:entry.path title:title];
    [self.navigationController pushViewController:browser animated:YES];
}

- (void)presentUnreadable:(NSString *)title
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title
                         message:WQML(@"CONTAINERS_UNREADABLE_ALERT",
                                      @"这个容器当前无法读取。App 未运行或系统收回了访问权限时会出现这种情况；这里不会尝试写入。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}


@end
