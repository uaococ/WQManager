#import "WQMGlobalFileSearchViewController.h"
#import "WQMFileIndex.h"
#import "WQMScanConcurrency.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQMBackupListCells.h"
#import "WQMContainerOverview.h"
#import "WQLaunchServices.h"
#import "WQMFileAudit.h"
#import "WQMFileCatalog.h"
#import "WQMFileOperationMenu.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMFileAccessMark.h"
#import "WQMAuditFileDeleter.h"
#import <stdatomic.h>

static const NSUInteger WQMGlobalSearchDisplayLimit = 300;

#pragma mark - Look

/// One colour per kind of file: the dot on its capsule and the tile in front of each result.
static UIColor *WQMSearchCategoryColor(WQMFileCategory category)
{
    switch (category) {
        case WQMFileCategoryAll: return UIColor.labelColor;
        case WQMFileCategoryIPA: return [UIColor colorWithRed:0.0 green:0.66 blue:0.62 alpha:1];
        case WQMFileCategoryImage: return [UIColor colorWithRed:0.24 green:0.55 blue:1.0 alpha:1];
        case WQMFileCategoryVideo: return [UIColor colorWithRed:1.0 green:0.35 blue:0.12 alpha:1];
        case WQMFileCategoryAudio: return [UIColor colorWithRed:0.69 green:0.29 blue:1.0 alpha:1];
        case WQMFileCategoryDocument: return UIColor.systemGreenColor;
        case WQMFileCategoryArchive: return UIColor.systemGrayColor;
        default: return UIColor.systemGray2Color;
    }
}

static NSArray<NSString *> *WQMSearchCategoryTitles(void)
{
    return @[
        WQML(@"EXPORT_CATEGORY_ALL", @"全部"),
        WQML(@"EXPORT_CATEGORY_IPA", @"IPA"),
        WQML(@"EXPORT_CATEGORY_IMAGE", @"图片"),
        WQML(@"EXPORT_CATEGORY_VIDEO", @"视频"),
        WQML(@"EXPORT_CATEGORY_AUDIO", @"音频"),
        WQML(@"EXPORT_CATEGORY_DOCUMENT", @"文档"),
        WQML(@"EXPORT_CATEGORY_ARCHIVE", @"压缩包"),
    ];
}

/// A small rounded square of the category's colour, for the capsule in front of its name.
static UIImage *WQMSearchDotImage(UIColor *color)
{
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(18, 18)];
    UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [color setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 18, 18) cornerRadius:6] fill];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

/// A spring down to `scale` while the finger is on a control, and back.
static void WQMSearchPress(UIView *view, BOOL pressed, CGFloat scale)
{
    if (WQMTheme.shouldReduceMotion) return;
    [UIView animateWithDuration:pressed ? 0.16 : 0.4 delay:0 usingSpringWithDamping:pressed ? 1 : 0.6
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ view.transform = pressed ? CGAffineTransformMakeScale(scale, scale) : CGAffineTransformIdentity; }
                     completion:nil];
}

/// The category capsules in one row that scrolls sideways: seven capsules
/// never fit side by side, and wrapping them onto a second row looked
/// ragged, so the row slides instead.
@interface WQMChipScrollView : UIScrollView
- (instancetype)initWithChips:(NSArray<UIButton *> *)chips;
@end

@implementation WQMChipScrollView

- (instancetype)initWithChips:(NSArray<UIButton *> *)chips
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.showsHorizontalScrollIndicator = NO;
        self.showsVerticalScrollIndicator = NO;
        self.alwaysBounceHorizontal = YES;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:chips];
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.contentLayoutGuide.topAnchor],
            [row.bottomAnchor constraintEqualToAnchor:self.contentLayoutGuide.bottomAnchor],
            [row.leadingAnchor constraintEqualToAnchor:self.contentLayoutGuide.leadingAnchor constant:16],
            [row.trailingAnchor constraintEqualToAnchor:self.contentLayoutGuide.trailingAnchor constant:-16],
            [row.heightAnchor constraintEqualToAnchor:self.frameLayoutGuide.heightAnchor],
        ]];
    }
    return self;
}

@end

#pragma mark - Cells

/// One match: the owning app's icon, the name on one line with the search
/// words marked, then size, app and folder on one line under it.
@interface WQMSearchResultCell : UITableViewCell
@property (nonatomic, strong, readonly) UIView *cardView;
- (void)configureWithFile:(WQMAuditFile *)file query:(nullable NSString *)query
                 noAccess:(BOOL)noAccess readOnly:(BOOL)readOnly;
@end

@implementation WQMSearchResultCell {
    UIView *_card;
    WQMBackupIconDisc *_iconDisc;
    UILabel *_nameLabel;
    UILabel *_metaLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        // One card per result: white surface, radius 30, 5pt above and
        // below (10 between cards), as on the home app list.
        _card = [UIView new];
        _cardView = _card;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        _card.backgroundColor = WQMTheme.surfaceColor;
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        [self.contentView addSubview:_card];

        // The owning app's icon as on the home app list: a 30pt icon on
        // a 48pt round disc at the left. The card here is white, so the
        // disc takes the soft fill the home card wears, to stay a
        // visible circle.
        _iconDisc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _iconDisc.backgroundColor = WQMSoftFillColor();
        _iconDisc.iconView.cornerRatio = 8.0 / 30;
        _iconDisc.iconView.showsLoadingPlaceholder = YES;
        [_iconDisc setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_iconDisc setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];

        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = UIColor.labelColor;
        // One line: a long name keeps its head and its extension, and the
        // middle is the ellipsis.
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

        _metaLabel = [UILabel new];
        _metaLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.textColor = UIColor.secondaryLabelColor;
        // One line: size, app, then the folder, cut at the end.
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        for (UILabel *label in @[_nameLabel, _metaLabel]) {
            [label setContentHuggingPriority:UILayoutPriorityDefaultLow
                                     forAxis:UILayoutConstraintAxisHorizontal];
            [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        }
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _metaLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 4;
        texts.alignment = UIStackViewAlignmentFill;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow
                                 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];

        // App icon, then name over size/app/folder.
        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[_iconDisc, texts]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:row];

        // Home app-list geometry: content inset 9pt inside the card, so
        // the row is the home row's height (48pt disc + 9 + 9 + 5 + 5).
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.topAnchor constraintEqualToAnchor:_card.topAnchor constant:9],
            [row.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-9],
            [row.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:9],
            [row.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-9],
        ]];
    }
    return self;
}

- (void)configureWithFile:(WQMAuditFile *)file query:(NSString *)query noAccess:(BOOL)noAccess readOnly:(BOOL)readOnly
{
    NSString *name = file.relativePath.lastPathComponent;
    // No access: greyed; the wording in the meta line carries the
    // mark. A reused cell gets its colours back.
    _iconDisc.alpha = noAccess ? 0.45 : 1;
    _nameLabel.textColor = noAccess ? UIColor.secondaryLabelColor : UIColor.labelColor;

    // Every occurrence of the search words in the name, whatever the case.
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:name ?: @""];
    NSString *words = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (words.length && name.length) {
        UIColor *mark = [UIColor.systemOrangeColor colorWithAlphaComponent:0.35];
        NSRange search = NSMakeRange(0, name.length);
        while (search.length) {
            NSRange found = [name rangeOfString:words options:NSCaseInsensitiveSearch range:search];
            if (found.location == NSNotFound) break;
            [title addAttribute:NSBackgroundColorAttributeName value:mark range:found];
            NSUInteger next = NSMaxRange(found);
            search = NSMakeRange(next, name.length - next);
        }
    }
    _nameLabel.attributedText = title;

    [_iconDisc showIconForBundleIdentifier:file.bundleIdentifier
                               displayName:file.appName animated:YES];
    NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
    // Below the name: size first, then app and folder.
    NSString *size = WQMFormatBytes(file.bytes);
    _metaLabel.text = WQMSubtitleWithAccessMark(folder.length
        ? [NSString stringWithFormat:@"%@ · %@ · %@", size, file.appName, folder]
        : [NSString stringWithFormat:@"%@ · %@", size, file.appName], noAccess, readOnly);
    self.accessibilityLabel = name;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@，%@", size, file.appName, file.relativePath];
    self.accessibilityTraits = UIAccessibilityTraitButton;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_card, highlighted);
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _card, _cardView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
    self.accessibilityCustomActions = nil;
}

@end

/// Nothing to list while scanning, or nothing matched.
@interface WQMSearchEmptyCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail;
@end

@implementation WQMSearchEmptyCell {
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"doc.text.magnifyingglass"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular]]];
        symbol.tintColor = UIColor.tertiaryLabelColor;
        _title = [UILabel new];
        _title.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28);
        _title.textColor = UIColor.labelColor;
        _title.numberOfLines = 0;
        _title.textAlignment = NSTextAlignmentCenter;
        _detail = [UILabel new];
        _detail.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _detail.textColor = UIColor.secondaryLabelColor;
        _detail.numberOfLines = 0;
        _detail.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 6;
        [stack setCustomSpacing:12 afterView:symbol];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-24],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:32],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-32],
        ]];
        self.accessibilityIdentifier = @"global-search.empty";
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail
{
    _title.text = title;
    _detail.text = detail;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, detail];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - Controller

@interface WQMGlobalFileSearchViewController () <UITextFieldDelegate>
@end

@implementation WQMGlobalFileSearchViewController {
    NSArray<WQMAppModel *> *_apps;
    NSDictionary<NSString *, WQMAppModel *> *_appsByBundle;
    NSMutableArray<WQMAuditFile *> *_allFiles;
    NSArray<WQMAuditFile *> *_visibleFiles;
    WQMFileCatalogCancellation *_cancellation;
    UIStackView *_header;
    CGSize _headerSize;
    UISearchTextField *_searchField;
    UILabel *_scanLabel;
    UILabel *_totalLabel;
    NSMutableArray<UIButton *> *_categoryChips;
    WQMChipScrollView *_chipsView;
    UIButton *_sizeButton;
    UIButton *_sortButton;
    NSString *_query;
    WQMFileCategory _category;
    unsigned long long _minimumBytes;
    WQMFileSortOrder _sortOrder;
    unsigned long long _matchedBytes;
    NSUInteger _generation;
    NSUInteger _scannedApps;
    NSUInteger _totalApps;
    NSUInteger _scannedGroups;
    NSUInteger _totalGroups;
    NSString *_busyMessage;
    BOOL _scanning;
    BOOL _waitingForHomeScan;
    BOOL _cancelled;
    BOOL _refreshScheduled;
    // Matching and sorting every file runs here, never on the main thread.
    dispatch_queue_t _filterQueue;
    // Bumped by every request; a job whose number is no longer current is stale.
    atomic_uint_fast64_t _filterGeneration;
    NSUInteger _filtersInFlight;
    BOOL _refreshPending;
    /// Paths whose row has already slid in, so a refresh does not replay it.
    NSMutableSet<NSString *> *_arrivedPaths;
    /// Absolute paths the last access check found unreadable / read-only.
    NSSet<NSString *> *_noAccessPaths;
    NSSet<NSString *> *_readOnlyPaths;
    WQMAuditFileDeleter *_deleter;
    CFTimeInterval _lastArrival;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _apps = [apps copy];
        NSMutableDictionary *byBundle = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) if (app.bundleIdentifier.length) byBundle[app.bundleIdentifier] = app;
        _appsByBundle = byBundle;
        _allFiles = [NSMutableArray new];
        _visibleFiles = @[];
        _filterQueue = dispatch_queue_create("mumu.wqmanager.search.filter",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        _arrivedPaths = [NSMutableSet new];
        _sortOrder = WQMFileSortOrderSizeDescending;
        _totalApps = apps.count;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"GLOBAL_SEARCH_PAGE_TITLE", @"搜索文件");
    WQMInstallLeadingTitle(self);
    // Canvas background like the file browser, so the white cards
    // stand out instead of blending into a white page.
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(12, 0, 24, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"global-search.table";
    [self.tableView registerClass:WQMSearchResultCell.class forCellReuseIdentifier:@"global-search"];
    [self.tableView registerClass:WQMSearchEmptyCell.class forCellReuseIdentifier:@"global-search.blank"];
    [self buildHeader];
    [WQMTheme prewarmContextMenu];
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(refreshPulled) forControlEvents:UIControlEventValueChanged];
    [self loadFiles];
}

- (void)dealloc
{
    [_cancellation cancel];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) {
        _waitingForHomeScan = NO;
        [NSNotificationCenter.defaultCenter removeObserver:self
            name:WQMHomeScanDidFinishNotification object:nil];
        [_cancellation cancel];
        [WQMLongOperationBanner.shared hide];
    }
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // The header only changes height with the text size, so the field keeps the keyboard while typing.
    CGFloat width = self.tableView.bounds.size.width;
    if (!_header || width <= 0) return;
    CGSize size = [_header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    size.height = ceil(size.height);
    if (CGSizeEqualToSize(size, _headerSize) && _header.frame.size.width == width) return;
    _headerSize = size;
    _header.frame = CGRectMake(0, 0, width, size.height);
    self.tableView.tableHeaderView = _header;
}

- (void)deleteFile:(WQMAuditFile *)file
{
    if (!file) return;
    if (!_deleter) {
        _deleter = [[WQMAuditFileDeleter alloc] initWithAppsByBundle:_appsByBundle
                                                           presenter:self];
    }
    __weak typeof(self) weakSelf = self;
    [_deleter deleteFile:file completion:^(NSSet<NSString *> *removedPaths) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (removedPaths.count) {
            NSMutableArray<WQMAuditFile *> *kept = [NSMutableArray new];
            for (WQMAuditFile *file in self->_allFiles) {
                if (![removedPaths containsObject:file.absolutePath]) [kept addObject:file];
            }
            self->_allFiles = kept;
        }
        [self reapplyFilter];
    }];
}

#pragma mark Header

- (void)buildHeader
{
    // The big search field in the middle of the page.
    _searchField = [UISearchTextField new];
    _searchField.placeholder = WQML(@"GLOBAL_SEARCH_PLACEHOLDER", @"搜索文件名、路径或 App");
    _searchField.accessibilityIdentifier = @"global-search.field";
    _searchField.font = WQMScaledFont(17, UIFontWeightRegular, UIFontTextStyleBody, 26);
    _searchField.adjustsFontForContentSizeCategory = YES;
    _searchField.borderStyle = UITextBorderStyleNone;
    _searchField.backgroundColor = WQMTheme.surfaceColor;
    _searchField.layer.cornerRadius = 26;
    _searchField.layer.cornerCurve = kCACornerCurveContinuous;
    _searchField.layer.borderColor = UIColor.labelColor.CGColor;
    _searchField.clipsToBounds = YES;
    _searchField.returnKeyType = UIReturnKeySearch;
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _searchField.delegate = self;
    [_searchField addTarget:self action:@selector(queryChanged) forControlEvents:UIControlEventEditingChanged];
    [_searchField addTarget:self action:@selector(fieldFocused) forControlEvents:UIControlEventEditingDidBegin];
    [_searchField addTarget:self action:@selector(fieldBlurred) forControlEvents:UIControlEventEditingDidEnd];
    [_searchField.heightAnchor constraintEqualToConstant:52].active = YES;
    UIStackView *fieldWrap = [[UIStackView alloc] initWithArrangedSubviews:@[_searchField]];
    fieldWrap.layoutMarginsRelativeArrangement = YES;
    fieldWrap.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(2, 16, 0, 16);

    // What the scan has found so far, and the total size of the matches.
    _scanLabel = [UILabel new];
    _scanLabel.font = WQMMotionTabularFont(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleCaption1, 20));
    _scanLabel.textColor = UIColor.secondaryLabelColor;
    _scanLabel.numberOfLines = 1;
    _scanLabel.adjustsFontSizeToFitWidth = YES;
    _scanLabel.minimumScaleFactor = 0.8;
    _scanLabel.accessibilityIdentifier = @"global-search.progress";
    _totalLabel = [UILabel new];
    _totalLabel.font = _scanLabel.font;
    _totalLabel.textColor = UIColor.secondaryLabelColor;
    _totalLabel.textAlignment = NSTextAlignmentRight;
    [_totalLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_totalLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *progress = [[UIStackView alloc] initWithArrangedSubviews:@[_scanLabel, _totalLabel]];
    progress.spacing = 8;
    progress.layoutMarginsRelativeArrangement = YES;
    progress.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 22, 0, 22);

    // The kinds of file, one capsule each, in one row that scrolls sideways.
    _categoryChips = [NSMutableArray new];
    NSArray<NSString *> *titles = WQMSearchCategoryTitles();
    for (NSUInteger index = 0; index < titles.count; index++) {
        UIButton *chip = [self chipWithTitle:titles[index] category:(WQMFileCategory)index];
        [_categoryChips addObject:chip];
    }
    _chipsView = [[WQMChipScrollView alloc] initWithChips:_categoryChips];
    _chipsView.accessibilityIdentifier = @"global-search.category";
    [_chipsView.heightAnchor constraintEqualToConstant:36].active = YES;
    WQMChipScrollView *chips = _chipsView;

    // Size and order as two quiet words with a menu behind each.
    _sizeButton = [self textMenuButtonWithIdentifier:@"global-search.size"];
    _sortButton = [self textMenuButtonWithIdentifier:@"global-search.sort"];
    UIStackView *options = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeButton, _sortButton, [UIView new]]];
    options.spacing = 16;
    options.layoutMarginsRelativeArrangement = YES;
    options.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);

    _header = [[UIStackView alloc] initWithArrangedSubviews:@[fieldWrap, progress, chips, options]];
    _header.axis = UILayoutConstraintAxisVertical;
    _header.spacing = 10;
    [_header setCustomSpacing:14 afterView:progress];
    [_header setCustomSpacing:4 afterView:chips];
    _header.layoutMarginsRelativeArrangement = YES;
    _header.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 0, 8, 0);
    _header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 260);
    self.tableView.tableHeaderView = _header;

    [self refreshFilterMenus];
    [self updateScanLabel];
}

- (UIButton *)chipWithTitle:(NSString *)title category:(WQMFileCategory)category
{
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    config.image = WQMSearchDotImage(WQMSearchCategoryColor(category));
    config.imagePadding = 6;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(8, 10, 8, 13);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24);
        return attributes;
    };
    UIButton *chip = [UIButton buttonWithConfiguration:config primaryAction:nil];
    chip.tag = (NSInteger)category;
    chip.accessibilityIdentifier = [NSString stringWithFormat:@"global-search.category.%ld", (long)category];
    [chip.heightAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
    [chip addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
    [chip addTarget:self action:@selector(chipDown:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [chip addTarget:self action:@selector(chipUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    return chip;
}

- (UIButton *)textMenuButtonWithIdentifier:(NSString *)identifier
{
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.showsMenuAsPrimaryAction = YES;
    button.accessibilityIdentifier = identifier;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

/// "大小 不限 ▾": the name quiet, the value in bold.
- (void)setLabel:(NSString *)label value:(NSString *)value forMenuButton:(UIButton *)button
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:[label stringByAppendingString:@" "]
            attributes:@{NSFontAttributeName: WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22),
                         NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:@{
        NSFontAttributeName: WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 22),
        NSForegroundColorAttributeName: UIColor.labelColor}]];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" ▾" attributes:@{
        NSFontAttributeName: WQMScaledFont(10, UIFontWeightRegular, UIFontTextStyleCaption2, 18),
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    UIButtonConfiguration *config = button.configuration;
    config.attributedTitle = text;
    button.configuration = config;
    button.accessibilityLabel = label;
    button.accessibilityValue = value;
}

- (void)updateChipsAnimated:(BOOL)animated
{
    // The chosen capsule keeps the light fill of the others, one step
    // darker and ringed, instead of turning into a black block.
    UIColor *chosenFill = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.19 green:0.19 blue:0.20 alpha:1]
            : [UIColor colorWithRed:0.88 green:0.88 blue:0.90 alpha:1];
    }];
    for (UIButton *chip in _categoryChips) {
        BOOL on = (WQMFileCategory)chip.tag == _category;
        UIButtonConfiguration *config = chip.configuration;
        UIColor *background = on ? chosenFill : WQMTheme.surfaceColor;
        UIColor *ring = on ? UIColor.labelColor : UIColor.clearColor;
        if ([config.background.backgroundColor isEqual:background] &&
            [config.background.strokeColor isEqual:ring]) continue;
        config.background.backgroundColor = background;
        config.background.strokeColor = ring;
        config.background.strokeWidth = on ? 1.5 : 0;
        config.baseForegroundColor = UIColor.labelColor;
        void (^apply)(void) = ^{ chip.configuration = config; };
        if (animated && !WQMTheme.shouldReduceMotion && chip.window) {
            [UIView transitionWithView:chip duration:0.25 options:UIViewAnimationOptionTransitionCrossDissolve
                            animations:apply completion:nil];
        } else {
            apply();
        }
        chip.accessibilityTraits = on ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
    }
}

- (void)chipDown:(UIButton *)chip { WQMSearchPress(chip, YES, 0.94); }
- (void)chipUp:(UIButton *)chip { WQMSearchPress(chip, NO, 0.94); }

- (void)chipTapped:(UIButton *)chip
{
    WQMFileCategory category = (WQMFileCategory)chip.tag;
    if (category == _category) return;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    _category = category;
    [self refreshFilterMenus];
    [self reapplyFilter];
}

#pragma mark Search field

- (void)queryChanged
{
    _query = [_searchField.text copy];
    [self reapplyFilter];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [textField resignFirstResponder];
    return YES;
}

- (void)fieldFocused { [self setFieldFocused:YES]; }
- (void)fieldBlurred { [self setFieldFocused:NO]; }

/// Focused, the field turns white with a dark ring; idle, it is a soft grey capsule.
- (void)setFieldFocused:(BOOL)focused
{
    CALayer *layer = _searchField.layer;
    CGFloat width = focused ? 2 : 0;
    layer.borderColor = [UIColor.labelColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    UIColor *fill = WQMTheme.surfaceColor;
    if (WQMTheme.shouldReduceMotion || !_searchField.window) {
        layer.borderWidth = width;
        _searchField.backgroundColor = fill;
        return;
    }
    CABasicAnimation *ring = [CABasicAnimation animationWithKeyPath:@"borderWidth"];
    ring.fromValue = @(layer.presentationLayer ? layer.presentationLayer.borderWidth : layer.borderWidth);
    ring.toValue = @(width);
    ring.duration = 0.3;
    ring.timingFunction = WQMMotionEaseOutFunction();
    layer.borderWidth = width;
    [layer addAnimation:ring forKey:@"wqm.ring"];
    [UIView animateWithDuration:0.3 animations:^{ self->_searchField.backgroundColor = fill; }];
}

#pragma mark Filters

- (void)refreshFilterMenus
{
    _sizeButton.menu = [self sizeMenu];
    _sortButton.menu = [self sortMenu];
    [self setLabel:WQML(@"GLOBAL_SEARCH_FILTER_SIZE", @"大小")
             value:(_minimumBytes ? [self sizeTitleForBytes:_minimumBytes] : WQML(@"GLOBAL_SEARCH_SIZE_ANY", @"不限"))
     forMenuButton:_sizeButton];
    [self setLabel:WQML(@"GLOBAL_SEARCH_FILTER_SORT", @"排序") value:[self sortTitleForOrder:_sortOrder]
     forMenuButton:_sortButton];
    [self updateChipsAnimated:YES];
}

- (NSString *)sizeTitleForBytes:(unsigned long long)bytes
{
    return [NSString stringWithFormat:@"≥ %@", WQMFormatBytes(bytes)];
}

- (UIMenu *)sizeMenu
{
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *values = @[@0, @(1ULL * 1000ULL * 1000ULL), @(10ULL * 1000ULL * 1000ULL),
                                    @(100ULL * 1000ULL * 1000ULL)];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    for (NSNumber *value in values) {
        unsigned long long bytes = value.unsignedLongLongValue;
        NSString *title = bytes ? [self sizeTitleForBytes:bytes] : WQML(@"GLOBAL_SEARCH_SIZE_ANY", @"不限");
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(__unused UIAction *selected) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
                    self->_minimumBytes = bytes;
            [self refreshFilterMenus];
            [self reapplyFilter];
        }];
        action.state = _minimumBytes == bytes ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:WQML(@"GLOBAL_SEARCH_FILTER_SIZE", @"大小") children:actions];
}

- (NSString *)sortTitleForOrder:(WQMFileSortOrder)order
{
    switch (order) {
        case WQMFileSortOrderSizeDescending: return WQML(@"LENS_SORT_SIZE", @"按大小");
        case WQMFileSortOrderNewest: return WQML(@"GLOBAL_SEARCH_SORT_NEWEST", @"最新");
        default: return WQML(@"GLOBAL_SEARCH_SORT_PATH", @"路径");
    }
}

- (UIMenu *)sortMenu
{
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *orders = @[@(WQMFileSortOrderSizeDescending),
                                    @(WQMFileSortOrderPath),
                                    @(WQMFileSortOrderNewest)];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    for (NSNumber *value in orders) {
        WQMFileSortOrder order = (WQMFileSortOrder)value.integerValue;
        UIAction *action = [UIAction actionWithTitle:[self sortTitleForOrder:order] image:nil identifier:nil handler:^(__unused UIAction *selected) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
                    self->_sortOrder = order;
            [self refreshFilterMenus];
            [self reapplyFilter];
        }];
        action.state = _sortOrder == order ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:WQML(@"GLOBAL_SEARCH_FILTER_SORT", @"排序") children:actions];
}

#pragma mark Scanning

- (void)refreshPulled
{
    [self loadFiles];
}

- (void)homeScanFinished
{
    [NSNotificationCenter.defaultCenter removeObserver:self
        name:WQMHomeScanDidFinishNotification object:nil];
    if (!_waitingForHomeScan) return;
    _waitingForHomeScan = NO;
    if (self.view.window) [self loadFiles];
}

- (void)loadFiles
{
    // Never run a second full scan against the home scan: open at once,
    // show the waiting state, and start automatically when it finishes.
    if (!_scanning && WQMAppScanner.homeScanInProgress) {
        if (!_waitingForHomeScan) {
            _waitingForHomeScan = YES;
            [NSNotificationCenter.defaultCenter addObserver:self
                selector:@selector(homeScanFinished)
                    name:WQMHomeScanDidFinishNotification object:nil];
        }
        [self.refreshControl endRefreshing];
        [self updateScanLabel];
        [self.tableView reloadData];
        return;
    }
    if (_scanning) {
        [self.refreshControl endRefreshing];
        return;
    }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        [self.refreshControl endRefreshing];
        _busyMessage = WQML(@"GLOBAL_SEARCH_BUSY", @"另一个操作正在进行，请稍后再试。");
        [self.tableView reloadData];
        return;
    }
    _busyMessage = nil;
    _cancellation = cancellation;
    _scanning = YES;
    _cancelled = NO;
    _generation += 1;
    NSUInteger generation = _generation;
    [_allFiles removeAllObjects];
    [_arrivedPaths removeAllObjects];
    // Matches still being worked out belong to the previous scan.
    atomic_fetch_add(&_filterGeneration, 1);
    _visibleFiles = @[];
    _matchedBytes = 0;
    _scannedApps = 0;
    _totalApps = _apps.count;
    _scannedGroups = 0;
    _totalGroups = 0;
    [self updateScanLabel];
    [self.tableView reloadData];
    NSArray<WQMAppModel *> *apps = [_apps copy];
    NSDictionary<NSString *, WQMAppModel *> *appsByBundle = _appsByBundle;
    __weak typeof(self) weakSelf = self;
    // The person is on this page waiting for the list. Utility QoS throttles
    // the disk reads this walk is made of (docs/SCAN_INDEX_PLAN.md §9.7).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfScan);
        // One work list: every app's own container, then every shared
        // (App Group) container, so both kinds of file land in the same
        // list and sort together, by size first of all.
        NSMutableArray<NSDictionary *> *items = [NSMutableArray new];
        for (WQMAppModel *app in apps) [items addObject:@{@"app": app}];
        NSDictionary<NSString *, NSString *> *groupMap = wq_app_group_container_map();
        NSMutableOrderedSet<NSString *> *groupPaths = [NSMutableOrderedSet orderedSet];
        NSString *groupParent = @"/private/var/mobile/Containers/Shared/AppGroup";
        for (NSString *entry in wq_list(groupParent, nil)) {
            NSString *path = entry.isAbsolutePath ? entry
                : [groupParent stringByAppendingPathComponent:entry];
            NSString *canonical = WQCanonicalVarPath(path);
            if (canonical.length) [groupPaths addObject:canonical];
        }
        for (NSString *path in groupMap) {
            NSString *canonical = WQCanonicalVarPath(path);
            if (canonical.length) [groupPaths addObject:canonical];
        }
        NSUInteger groupCount = 0;
        for (NSString *path in groupPaths) {
            if (cancellation.cancelled) break;
            NSString *identifier = groupMap[path];
            if (!identifier.length) identifier = wq_container_label(path);
            if (!identifier.length) {
                // Telegram's group container carries no readable identifier;
                // its telegram-data directory names it (as in the containers page).
                struct stat telegramStat;
                if (wq_stat([path stringByAppendingPathComponent:@"telegram-data"], &telegramStat) &&
                    S_ISDIR(telegramStat.st_mode))
                    identifier = @"group.ph.telegra.Telegraph";
            }
            // The owning app, by the one inference the containers page
            // also uses (mapping table, then longest "group.<bundle id>"
            // prefix), so both pages name the same owner.
            NSString *ownerBundle = WQMContainerSuspectedOwner(identifier,
                                                               appsByBundle.allKeys);
            WQMAppModel *owner = ownerBundle ? appsByBundle[ownerBundle] : nil;
            NSString *ownerName = owner.displayName
                ?: (ownerBundle ? (wq_display_name(ownerBundle) ?: ownerBundle) : nil);
            // This build's own group is left out, like its own data
            // container. Its identifier (group.mumu.wqmanager, from the
            // entitlement) names no bundle id, so inference alone leaves
            // it ownerless and the bundle-id check below never fires:
            // exclude it by identifier as well, or its files enter the
            // results labelled unknown app.
            if ([identifier isEqualToString:@"group.mumu.wqmanager"] ||
                [ownerBundle isEqualToString:NSBundle.mainBundle.bundleIdentifier])
                continue;
            NSMutableDictionary *item = [@{@"path": path} mutableCopy];
            if (identifier.length) item[@"identifier"] = identifier;
            if (ownerBundle.length) item[@"ownerBundle"] = ownerBundle;
            if (ownerName.length) item[@"ownerName"] = ownerName;
            [items addObject:item];
            groupCount++;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            self->_totalGroups = groupCount;
            [self updateScanLabel];
        });
        // Several containers at a time (WQMScanWidth); each one's files are
        // shown as it finishes.
        NSObject *gate = [NSObject new];
        __block NSUInteger finishedApps = 0, finishedGroups = 0;
        WQMRunConcurrently(items.count, WQMScanWidth(), QOS_CLASS_USER_INITIATED,
                           ^BOOL { return cancellation.cancelled; }, ^(NSUInteger index) {
            NSDictionary *item = items[index];
            WQMAppModel *app = item[@"app"];
            NSString *groupPath = item[@"path"];
            NSString *name = app ? app.displayName
                                 : (item[@"identifier"] ?: groupPath.lastPathComponent);
            dispatch_async(dispatch_get_main_queue(), ^{
                [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:
                    WQML(@"GLOBAL_SEARCH_PROGRESS", @"正在扫描 %lu/%lu · %@"),
                    (unsigned long)(index + 1), (unsigned long)items.count, name]];
            });
            NSArray<WQMAuditFile *> *files = nil;
            if (app) {
                if (app.bundleIdentifier.length && app.accessAvailable && app.identityKnown) {
                    WQM_PERF_BEGIN(perfItem);
                    // An app unchanged since the last walk is not walked again.
                    BOOL reused = NO;
                    WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForApp:app cancellation:cancellation reused:&reused];
                    WQM_PERF_ITEM(perfItem, @"files.search", app.bundleIdentifier, @"%lu files%@%@",
                                  (unsigned long)catalog.files.count, reused ? @", reused" : @"",
                                  catalog && !catalog.complete ? [@", incomplete: " stringByAppendingString:catalog.incompleteReason ?: @"?"] : @"");
                    (void)reused;
                    if (catalog) {
                        files = [WQMFileAudit filesFromCatalog:catalog appName:app.displayName
                                             bundleIdentifier:app.bundleIdentifier
                                                containerPath:app.containerPath];
                    }
                }
            } else {
                NSString *identifier = item[@"identifier"];
                BOOL reused = NO;
                WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForSharedContainer:groupPath
                                                                             cancellation:cancellation
                                                                                   reused:&reused];
                (void)reused;
                if (catalog) {
                    // Never fall back to the group id: an owner the mapping
                    // table and the name rule both miss reads as unknown.
                    files = [WQMFileAudit filesFromCatalog:catalog
                                                   appName:item[@"ownerName"] ?: WQML(@"UNKNOWN_APP", @"未知 App")
                                          bundleIdentifier:item[@"ownerBundle"] ?: @""
                                             containerPath:groupPath];
                    for (WQMAuditFile *file in files) file.groupIdentifier = identifier;
                }
            }
            if (files.count) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) self = weakSelf;
                    if (!self || generation != self->_generation) return;
                    [self->_allFiles addObjectsFromArray:files];
                    [self scheduleRefresh];
                });
            }
            // The scan count under the field moves on once this container is
            // done, readable or not.
            NSUInteger doneApps, doneGroups;
            @synchronized (gate) {
                if (app) finishedApps++; else finishedGroups++;
                doneApps = finishedApps;
                doneGroups = finishedGroups;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_generation) return;
                self->_scannedApps = MAX(self->_scannedApps, doneApps);
                self->_scannedGroups = MAX(self->_scannedGroups, doneGroups);
                [self updateScanLabel];
            });
        });
        WQM_PERF_FLUSH(perfScan, @"files.search", @"%lu apps, %lu groups%@, bulk fallback %lu/%lu",
                       (unsigned long)apps.count, (unsigned long)groupCount,
                       cancellation.cancelled ? @", cancelled" : @"", WQBulkListFallbackCounts().used, WQBulkListFallbackCounts().succeeded);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            [WQMLongOperationBanner.shared hide];
            [self.refreshControl endRefreshing];
            self->_scanning = NO;
            self->_cancelled = cancellation.cancelled;
            self->_cancellation = nil;
            [self updateScanLabel];
            [self reapplyFilter];
        });
    });
}

/// The words under the field: how far the scan is on the left, and the
/// total size of the matches on the right.
- (void)updateScanLabel
{
    if (_waitingForHomeScan) {
        _scanLabel.text = WQML(@"GLOBAL_SEARCH_WAITING_HOME",
                               @"正在等待首页扫描完成，完成后自动开始…");
    } else if (_scanning) {
        _scanLabel.text = [NSString stringWithFormat:
            WQML(@"GLOBAL_SEARCH_SCAN_STEP", @"正在扫描 %lu/%lu 个 App 和共享容器"),
            (unsigned long)(_scannedApps + _scannedGroups),
            (unsigned long)(_totalApps + _totalGroups)];
    } else if (_cancelled) {
        _scanLabel.text = WQML(@"GLOBAL_SEARCH_CANCELLED", @"扫描已取消。");
    } else {
        NSNumberFormatter *formatter = [NSNumberFormatter new];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        _scanLabel.text = [NSString stringWithFormat:
            WQML(@"GLOBAL_SEARCH_SCAN_DONE", @"已扫描 %lu 个 App 和 %lu 个共享容器 · %@ 个文件"),
            (unsigned long)_totalApps, (unsigned long)_totalGroups,
            [formatter stringFromNumber:@(_allFiles.count)]];
    }
    _totalLabel.text = [NSString stringWithFormat:
        WQML(@"GLOBAL_SEARCH_TOTAL_BYTES", @"共 %@"), WQMFormatBytes(_matchedBytes)];
}

- (void)scheduleRefresh
{
    if (_refreshScheduled) return;
    _refreshScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_refreshScheduled = NO;
        // New files arrive faster than a large list can be matched. Starting
        // over on every batch would never let a result through: wait for the
        // one being worked out, then match once more with everything found since.
        if (self->_filtersInFlight) self->_refreshPending = YES;
        else [self reapplyFilter];
    });
}

/// Matches the files against the query, the type and the size, off the main
/// thread. The newest request wins: an older one is dropped, started or not.
- (void)reapplyFilter
{
    uint_fast64_t generation = atomic_fetch_add(&_filterGeneration, 1) + 1;
    NSArray<WQMAuditFile *> *files = [_allFiles copy];
    NSString *query = [_query copy];
    WQMFileCategory category = _category;
    unsigned long long minimumBytes = _minimumBytes;
    WQMFileSortOrder sortOrder = _sortOrder;
    _filtersInFlight += 1;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_filterQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSArray<WQMAuditFile *> *visible = nil;
        unsigned long long bytes = 0;
        // A newer request is already waiting: skip the work, not only the result.
        BOOL current = atomic_load(&self->_filterGeneration) == generation;
        if (current) {
            NSArray<WQMAuditFile *> *matched = [WQMFileAudit searchFiles:files query:query category:category
                minimumBytes:minimumBytes sort:sortOrder];
            for (WQMAuditFile *file in matched) bytes += file.bytes;
            visible = matched.count > WQMGlobalSearchDisplayLimit
                ? [matched subarrayWithRange:NSMakeRange(0, WQMGlobalSearchDisplayLimit)] : matched;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_filtersInFlight -= 1;
            if (current && atomic_load(&self->_filterGeneration) == generation) {
                [self showMatches:visible bytes:bytes];
            }
            if (!self->_filtersInFlight && self->_refreshPending) {
                self->_refreshPending = NO;
                [self reapplyFilter];
            }
        });
    });
}

- (void)showMatches:(NSArray<WQMAuditFile *> *)visible bytes:(unsigned long long)bytes
{
    // A delete lands here as the old list minus the removed file (plus
    // at most one backfill row from past the display limit): take that
    // row out with the system delete animation instead of reloading
    // the whole table and snapping the rows below up. Anything else
    // (scan arrivals, a new filter) reloads as before.
    NSArray<WQMAuditFile *> *previous = _visibleFiles;
    NSMutableArray<NSIndexPath *> *deleted = [NSMutableArray new];
    NSMutableArray<NSIndexPath *> *inserted = [NSMutableArray new];
    BOOL diffable = previous.count && visible.count &&
        [self.tableView numberOfRowsInSection:0] == (NSInteger)previous.count;
    if (diffable) {
        NSMutableSet<NSString *> *visiblePaths = [NSMutableSet new];
        for (WQMAuditFile *file in visible) [visiblePaths addObject:file.absolutePath ?: @""];
        NSMutableSet<NSString *> *previousPaths = [NSMutableSet new];
        for (WQMAuditFile *file in previous) [previousPaths addObject:file.absolutePath ?: @""];
        for (NSUInteger i = 0; i < previous.count; i++) {
            if (![visiblePaths containsObject:previous[i].absolutePath ?: @""])
                [deleted addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
        }
        for (NSUInteger i = 0; i < visible.count; i++) {
            if (![previousPaths containsObject:visible[i].absolutePath ?: @""])
                [inserted addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
        }
        // The rows that stay must keep their order, and only a delete
        // (with its backfill) is animated; larger reshuffles reload.
        NSMutableArray<NSString *> *keptBefore = [NSMutableArray new];
        for (WQMAuditFile *file in previous)
            if ([visiblePaths containsObject:file.absolutePath ?: @""])
                [keptBefore addObject:file.absolutePath ?: @""];
        NSMutableArray<NSString *> *keptAfter = [NSMutableArray new];
        for (WQMAuditFile *file in visible)
            if ([previousPaths containsObject:file.absolutePath ?: @""])
                [keptAfter addObject:file.absolutePath ?: @""];
        diffable = deleted.count && inserted.count <= deleted.count &&
            [keptBefore isEqualToArray:keptAfter];
    }
    _matchedBytes = bytes;
    _visibleFiles = visible;
    [self updateScanLabel];
    if (diffable) {
        void (^update)(void) = ^{
            [self.tableView deleteRowsAtIndexPaths:deleted
                                  withRowAnimation:UITableViewRowAnimationFade];
            if (inserted.count)
                [self.tableView insertRowsAtIndexPaths:inserted
                                      withRowAnimation:UITableViewRowAnimationFade];
        };
        if (WQMTheme.shouldReduceMotion) {
            [UIView performWithoutAnimation:^{
                [self.tableView performBatchUpdates:update completion:nil];
            }];
        } else {
            [self.tableView performBatchUpdates:update completion:nil];
        }
    } else {
        [self.tableView reloadData];
    }
    [self checkAccessForVisibleFiles:visible];
}

/// Which shown files refuse reading, checked off the main thread. The scan
/// dropped its grants, so each container's grant is borrowed again for its
/// files; a container whose grant cannot be had leaves its rows unmarked
/// rather than guess.
- (void)checkAccessForVisibleFiles:(NSArray<WQMAuditFile *> *)visible
{
    if (!visible.count) {
        _noAccessPaths = nil;
        _readOnlyPaths = nil;
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary<NSString *, NSMutableArray<WQMAuditFile *> *> *byContainer =
            [NSMutableDictionary new];
        for (WQMAuditFile *file in visible) {
            if (!file.containerPath.length) continue;
            NSMutableArray<WQMAuditFile *> *group = byContainer[file.containerPath];
            if (!group) {
                group = [NSMutableArray new];
                byContainer[file.containerPath] = group;
            }
            [group addObject:file];
        }
        NSMutableSet<NSString *> *noAccess = [NSMutableSet new];
        NSMutableSet<NSString *> *readOnly = [NSMutableSet new];
        for (NSString *container in byContainer) {
            if (!wq_grant_acquire(container)) continue;
            for (WQMAuditFile *file in byContainer[container]) {
                if (WQMPathHasNoAccess(file.absolutePath, NO)) {
                    [noAccess addObject:file.absolutePath];
                } else if (WQMPathIsReadOnly(file.absolutePath)) {
                    [readOnly addObject:file.absolutePath];
                }
            }
            wq_grant_release(container);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self->_visibleFiles != visible) return;
            if ([self->_noAccessPaths isEqualToSet:noAccess] &&
                [self->_readOnlyPaths isEqualToSet:readOnly]) return;
            self->_noAccessPaths = noAccess;
            self->_readOnlyPaths = readOnly;
            [self.tableView reloadData];
        });
    });
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(1, (NSInteger)_visibleFiles.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_visibleFiles.count) {
        WQMSearchEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"global-search.blank" forIndexPath:indexPath];
        if (_busyMessage.length) {
            [cell configureWithTitle:_busyMessage detail:@""];
        } else if (_scanning) {
            [cell configureWithTitle:WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
                              detail:WQML(@"GLOBAL_SEARCH_SCANNING_SUB", @"匹配的文件会随着扫描实时出现。")];
        } else {
            [cell configureWithTitle:WQML(@"GLOBAL_SEARCH_EMPTY", @"没有匹配的文件。")
                              detail:WQML(@"GLOBAL_SEARCH_EMPTY_SUB", @"试试更短的关键字，或放宽类型与大小筛选。")];
        }
        return cell;
    }
    WQMSearchResultCell *cell = [tableView dequeueReusableCellWithIdentifier:@"global-search" forIndexPath:indexPath];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"global-search.file.%ld", (long)indexPath.row];
    WQMAuditFile *file = _visibleFiles[(NSUInteger)indexPath.row];
    [cell configureWithFile:file query:_query
                   noAccess:[_noAccessPaths containsObject:file.absolutePath]
                   readOnly:[_readOnlyPaths containsObject:file.absolutePath]];
    // The swipe delete, reachable without the swipe gesture.
    __weak typeof(self) weakSelf = self;
    cell.accessibilityCustomActions = [_noAccessPaths containsObject:file.absolutePath] ? nil
        : @[[[UIAccessibilityCustomAction alloc]
              initWithName:WQML(@"LENS_DELETE", @"删除")
             actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
                  [weakSelf deleteFile:file];
                  return YES;
              }]];
    return cell;
}

/// A match seen for the first time slides in from the right; rows already shown stay put.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMSearchResultCell.class] || (NSUInteger)indexPath.row >= _visibleFiles.count) return;
    NSString *path = _visibleFiles[(NSUInteger)indexPath.row].absolutePath;
    if (!path.length || [_arrivedPaths containsObject:path]) return;
    [_arrivedPaths addObject:path];
    if (WQMTheme.shouldReduceMotion) return;
    // Rows that arrive together come in one after another.
    CFTimeInterval now = CACurrentMediaTime();
    NSTimeInterval delay = MAX(0, MIN(_lastArrival + 0.05 - now, 0.4));
    _lastArrival = now + delay;
    cell.contentView.alpha = 0;
    cell.contentView.transform = CGAffineTransformMakeTranslation(18, 0);
    UIView *content = cell.contentView;
    WQMMotionAnimate(0.45, delay, ^{
        content.alpha = 1;
        content.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_visibleFiles.count) return;
    WQMAuditFile *file = _visibleFiles[(NSUInteger)indexPath.row];
    [self openFolderForFile:file];
}

/// Swipe left: delete straight into the recycle bin, no confirmation. The
/// deleter says so with the toast and haptic when it lands. A row with no
/// access gets no swipe, matching its disabled long-press delete.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
        trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= _visibleFiles.count) return nil;
    WQMAuditFile *file = _visibleFiles[(NSUInteger)indexPath.row];
    if ([_noAccessPaths containsObject:file.absolutePath]) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:nil
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        completion(YES);
        [weakSelf deleteFile:file];
    }];
    delete.image = [UIImage systemImageNamed:@"trash"];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[delete]];
    // The button must be tapped: a careless full swipe deletes nothing.
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

/// Long press on a match: copy always, cut / rename only when the source may
/// be written, delete into the recycle bin last. The empty row gets no menu.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= _visibleFiles.count) return nil;
    WQMAuditFile *file = _visibleFiles[(NSUInteger)indexPath.row];
    NSString *path = file.absolutePath;
    if (!path.length) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return [UIMenu menuWithChildren:@[]];
        BOOL writable = ![WQMFileOperationMenu writeRefusedForPath:path];
        NSMutableArray<UIAction *> *actions = [[WQMFileOperationMenu actionsForPaths:@[path]
                                                                    allowCut:writable
                                                                 allowRename:writable
                                                                    noAccess:[self->_noAccessPaths containsObject:file.absolutePath]
                                                                   presenter:self
                                                                     refresh:^{
            // A rename changes the name the query matched: rescan, as a pull
            // refresh does, so the row comes back under its new name.
            [weakSelf loadFiles];
        }] mutableCopy];
        UIAction *deleteAction = [UIAction actionWithTitle:WQML(@"LENS_DELETE", @"删除")
                                                     image:[UIImage systemImageNamed:@"trash"]
                                                identifier:nil
                                                   handler:^(__unused UIAction *action) {
            [weakSelf deleteFile:file];
        }];
        deleteAction.attributes = UIMenuElementAttributesDestructive;
        if ([self->_noAccessPaths containsObject:file.absolutePath]) {
            deleteAction.attributes |= UIMenuElementAttributesDisabled;
        }
        [actions addObject:deleteAction];
        return [UIMenu menuWithChildren:actions];
    }];
}

/// The row is a white card inset inside a clear cell; the system preview
/// of the whole cell paints its own white backing behind the card, which
/// read as a second, larger card around the selected row. Clip the
/// preview to the card itself, as the backup page does. The menu is
/// unchanged.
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
    if (![cell isKindOfClass:WQMSearchResultCell.class]) return nil;
    WQMSearchResultCell *row = (WQMSearchResultCell *)cell;
    [row layoutIfNeeded];
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:row.cardView.frame
                                                        cornerRadius:row.cardView.layer.cornerRadius];
    return [[UITargetedPreview alloc] initWithView:row parameters:parameters];
}

/// Tapping a match goes straight to the folder it lives in; the long-press
/// menu is unchanged.
- (void)openFolderForFile:(WQMAuditFile *)file
{
    if (file.groupIdentifier.length) {
        NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
        NSString *path = folder.length
            ? [file.containerPath stringByAppendingPathComponent:folder] : file.containerPath;
        WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
            initWithPath:path title:file.appName];
        [self.navigationController pushViewController:lens animated:YES];
        return;
    }
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    if (!app) return;
    WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
        initWithApp:app relativePath:file.relativePath.stringByDeletingLastPathComponent];
    [self.navigationController pushViewController:lens animated:YES];
}

@end
