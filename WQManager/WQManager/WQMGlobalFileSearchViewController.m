#import "WQMGlobalFileSearchViewController.h"
#import "WQMFileIndex.h"
#import "WQMScanConcurrency.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupListCells.h"
#import "WQMContainerAccess.h"
#import "WQMFileAudit.h"
#import "WQMFileCatalog.h"
#import "WQMFileOperationMenu.h"
#import "WQMFilePreviewViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMFileAccessMark.h"
#import "WQMAuditFileDeleter.h"
#import "WQMFileExport.h"
#import "WQMFileOperations.h"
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

/// The category capsules in rows that wrap: every capsule stays visible,
/// a new row starts when the next capsule no longer fits.
@interface WQMChipFlowView : UIView
- (instancetype)initWithChips:(NSArray<UIButton *> *)chips;
/// The height the wrapped rows take at `width`.
- (CGFloat)heightForWidth:(CGFloat)width;
@end

@implementation WQMChipFlowView {
    NSArray<UIButton *> *_chips;
}

- (instancetype)initWithChips:(NSArray<UIButton *> *)chips
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _chips = [chips copy];
        for (UIButton *chip in _chips) [self addSubview:chip];
    }
    return self;
}

/// One row of capsules: their frames at `width`, and the height they take.
- (CGFloat)layoutChipsAtWidth:(CGFloat)width apply:(BOOL)apply
{
    CGFloat x = 16, y = 0, rowHeight = 0;
    for (UIButton *chip in _chips) {
        CGSize size = [chip sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
        size.height = MAX(size.height, 36);
        if (x > 16 && x + size.width > width - 16) {
            x = 16;
            y += rowHeight + 8;
            rowHeight = 0;
        }
        if (apply) chip.frame = CGRectMake(x, y, size.width, size.height);
        x += size.width + 8;
        rowHeight = MAX(rowHeight, size.height);
    }
    return y + rowHeight;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
    return [self layoutChipsAtWidth:width apply:NO];
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)targetSize
        withHorizontalFittingPriority:(UILayoutPriority)horizontalFittingPriority
          verticalFittingPriority:(UILayoutPriority)verticalFittingPriority
{
    CGFloat width = targetSize.width > 0 ? targetSize.width : self.bounds.size.width;
    return CGSizeMake(width, [self heightForWidth:width]);
}

- (CGSize)intrinsicContentSize
{
    CGFloat width = self.bounds.size.width > 0 ? self.bounds.size.width
                                                : self.superview.bounds.size.width;
    return CGSizeMake(UIViewNoIntrinsicMetric, [self heightForWidth:width]);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [self layoutChipsAtWidth:self.bounds.size.width apply:YES];
}

@end

#pragma mark - Cells

/// One match: a tile in the colour of its kind with the extension on it, the
/// name with the search words marked, the app and folder, and the size.
@interface WQMSearchResultCell : UITableViewCell
- (void)configureWithFile:(WQMAuditFile *)file query:(nullable NSString *)query
                 noAccess:(BOOL)noAccess readOnly:(BOOL)readOnly;
- (void)setPicking:(BOOL)picking picked:(BOOL)picked;
@end

@implementation WQMSearchResultCell {
    UIView *_tile;
    UILabel *_tileLabel;
    UILabel *_nameLabel;
    WQMBackupIconDisc *_appIcon;
    UILabel *_metaLabel;
    UIImageView *_lockView;
    UIImageView *_checkView;
    UILabel *_sizeLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        UIView *selected = [UIView new];
        selected.backgroundColor = WQMSoftFillColor();
        self.selectedBackgroundView = selected;

        _tile = [UIView new];
        _tile.layer.cornerRadius = 12;
        _tile.layer.cornerCurve = kCACornerCurveContinuous;
        _tile.translatesAutoresizingMaskIntoConstraints = NO;
        _tileLabel = [UILabel new];
        _tileLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
        _tileLabel.textColor = UIColor.whiteColor;
        _tileLabel.textAlignment = NSTextAlignmentCenter;
        _tileLabel.adjustsFontSizeToFitWidth = YES;
        _tileLabel.minimumScaleFactor = 0.7;
        _tileLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_tile addSubview:_tileLabel];

        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
        _nameLabel.textColor = UIColor.labelColor;
        // A long name wraps in full instead of truncating; the row grows.
        _nameLabel.numberOfLines = 0;
        _nameLabel.lineBreakMode = NSLineBreakByCharWrapping;

        _appIcon = [[WQMBackupIconDisc alloc] initWithDiameter:16 iconSide:16];
        _appIcon.backgroundColor = UIColor.clearColor;
        _metaLabel = [UILabel new];
        _metaLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        _metaLabel.textColor = UIColor.secondaryLabelColor;
        _metaLabel.numberOfLines = 0;
        _metaLabel.lineBreakMode = NSLineBreakByCharWrapping;
        UIStackView *meta = [[UIStackView alloc] initWithArrangedSubviews:@[_appIcon, _metaLabel]];
        meta.spacing = 5;
        meta.alignment = UIStackViewAlignmentCenter;

        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, meta]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 3;
        texts.alignment = UIStackViewAlignmentLeading;

        _sizeLabel = [UILabel new];
        _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22));
        _sizeLabel.textColor = UIColor.secondaryLabelColor;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _lockView = [[UIImageView alloc] initWithImage:WQMNoAccessLockImage()];
        _lockView.tintColor = UIColor.secondaryLabelColor;
        _lockView.contentMode = UIViewContentModeScaleAspectFit;
        _lockView.hidden = YES;
        [_lockView.widthAnchor constraintEqualToConstant:14].active = YES;
        [_lockView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];

        _checkView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"circle"]];
        _checkView.tintColor = UIColor.secondaryLabelColor;
        _checkView.contentMode = UIViewContentModeScaleAspectFit;
        _checkView.hidden = YES;
        [_checkView.widthAnchor constraintEqualToConstant:22].active = YES;
        [_checkView.heightAnchor constraintEqualToConstant:22].active = YES;
        [_checkView setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [_checkView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[_tile, texts, _lockView, _checkView, _sizeLabel]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];

        UIView *hairline = [UIView new];
        hairline.backgroundColor = WQMHairlineColor();
        hairline.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:hairline];

        [NSLayoutConstraint activateConstraints:@[
            [_tile.widthAnchor constraintEqualToConstant:46],
            [_tile.heightAnchor constraintEqualToConstant:46],
            [_tileLabel.leadingAnchor constraintEqualToAnchor:_tile.leadingAnchor constant:3],
            [_tileLabel.trailingAnchor constraintEqualToAnchor:_tile.trailingAnchor constant:-3],
            [_tileLabel.centerYAnchor constraintEqualToAnchor:_tile.centerYAnchor],
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [hairline.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [hairline.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [hairline.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [hairline.heightAnchor constraintEqualToConstant:1],
        ]];
    }
    return self;
}

- (void)configureWithFile:(WQMAuditFile *)file query:(NSString *)query noAccess:(BOOL)noAccess readOnly:(BOOL)readOnly
{
    NSString *name = file.relativePath.lastPathComponent;
    NSString *extension = file.relativePath.pathExtension.uppercaseString;
    if (extension.length > 4) extension = [extension substringToIndex:4];
    _tileLabel.text = extension.length ? extension : @"FILE";
    _tile.backgroundColor = WQMSearchCategoryColor(file.category);
    // No access: greyed, with the lock; a reused cell gets its colours back.
    _tile.alpha = noAccess ? 0.45 : 1;
    _lockView.image = noAccess ? WQMNoAccessLockImage() : WQMReadOnlyImage();
    _lockView.hidden = !noAccess && !readOnly;
    _nameLabel.textColor = noAccess ? UIColor.secondaryLabelColor : UIColor.labelColor;
    _sizeLabel.textColor = UIColor.secondaryLabelColor;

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

    [_appIcon setBundleIdentifier:file.bundleIdentifier displayName:file.appName];
    NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
    _metaLabel.text = WQMSubtitleWithAccessMark(folder.length
        ? [NSString stringWithFormat:@"%@ · %@", file.appName, folder] : file.appName, noAccess, readOnly);
    _sizeLabel.text = WQMFormatBytes(file.bytes);
    self.accessibilityLabel = name;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@，%@", _sizeLabel.text, file.appName, file.relativePath];
    self.accessibilityTraits = UIAccessibilityTraitButton;
}

- (void)setPicking:(BOOL)picking picked:(BOOL)picked
{
    _checkView.hidden = !picking;
    _checkView.image = [UIImage systemImageNamed:picked ? @"checkmark.circle.fill" : @"circle"];
    _checkView.tintColor = picked ? WQMTheme.accentColor : UIColor.secondaryLabelColor;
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
    UILabel *_matchLabel;
    NSMutableArray<UIButton *> *_categoryChips;
    WQMChipFlowView *_chipsView;
    NSLayoutConstraint *_chipsHeight;
    UIButton *_sizeButton;
    UIButton *_sortButton;
    UILabel *_summaryLabel;
    UILabel *_summaryDetailLabel;
    NSString *_query;
    WQMFileCategory _category;
    unsigned long long _minimumBytes;
    WQMFileSortOrder _sortOrder;
    NSUInteger _matchedTotal;
    unsigned long long _matchedBytes;
    NSUInteger _generation;
    NSUInteger _scannedApps;
    NSUInteger _totalApps;
    BOOL _scanning;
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
    /// Multi-select like Large Files; picked by absolute path so a
    /// re-sort or refresh cannot shift the selection onto other rows.
    BOOL _picking;
    NSMutableSet<NSString *> *_pickedPaths;
    UIButton *_selectButton;
    UIView *_actionBar;
    NSLayoutConstraint *_actionBarBottom;
    UILabel *_actionLabel;
    UIButton *_copyButton;
    UIButton *_cutButton;
    UIButton *_exportButton;
    UIButton *_deleteButton;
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
        _pickedPaths = [NSMutableSet new];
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
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 82, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"global-search.table";
    [self.tableView registerClass:WQMSearchResultCell.class forCellReuseIdentifier:@"global-search"];
    [self.tableView registerClass:WQMSearchEmptyCell.class forCellReuseIdentifier:@"global-search.blank"];
    // Same checkmark button as the file browser's multi-select, turning
    // into 完成 while picking; never the 选择 text.
    _selectButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _selectButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_selectButton setImage:[UIImage systemImageNamed:@"checkmark.circle"]
                   forState:UIControlStateNormal];
    _selectButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _selectButton.tintColor = WQMTheme.textPrimaryColor;
    _selectButton.accessibilityLabel = WQML(@"LENS_SELECT", @"选择");
    _selectButton.accessibilityIdentifier = @"global-search.select";
    [_selectButton addTarget:self action:@selector(togglePicking)
            forControlEvents:UIControlEventTouchUpInside];
    [_selectButton.heightAnchor constraintEqualToConstant:40].active = YES;
    [_selectButton.widthAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
    _selectButton.enabled = NO;
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithCustomView:_selectButton];
    [self buildHeader];
    [self buildActionBar];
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
        [_cancellation cancel];
        [WQMLongOperationBanner.shared hide];
    }
}

- (void)viewSafeAreaInsetsDidChange
{
    [super viewSafeAreaInsetsDidChange];
    [self updateActionBarPosition];
}

/// The table frame runs under the floating tab bar, so the bar sits
/// above the safe area's bottom edge, like the file browser's bar
/// (safeArea bottom - 8), never at the table frame's bottom.
- (void)updateActionBarPosition
{
    _actionBarBottom.constant = -(self.tableView.safeAreaInsets.bottom + 8);
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    if (_actionBar && !_actionBar.hidden &&
        self.tableView.subviews.lastObject != _actionBar) {
        [self.tableView bringSubviewToFront:_actionBar];
    }
    // The header only changes height with the text size, so the field keeps the keyboard while typing.
    CGFloat width = self.tableView.bounds.size.width;
    if (!_header || width <= 0) return;
    // The capsules wrap by width, so their height is set for this width
    // before the header is measured.
    CGFloat chipsHeight = [_chipsView heightForWidth:width];
    if (fabs(_chipsHeight.constant - chipsHeight) > 0.5) {
        _chipsHeight.constant = chipsHeight;
        [_chipsView invalidateIntrinsicContentSize];
    }
    CGSize size = [_header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    size.height = ceil(size.height);
    if (CGSizeEqualToSize(size, _headerSize) && _header.frame.size.width == width) return;
    _headerSize = size;
    _header.frame = CGRectMake(0, 0, width, size.height);
    self.tableView.tableHeaderView = _header;
}

#pragma mark Multi-select

/// The multi-select bar, same as Large Files: 已选 N 项 · 大小 on the
/// left, copy / cut / export / delete on the right.
- (void)buildActionBar
{
    _actionBar = [UIView new];
    _actionBar.translatesAutoresizingMaskIntoConstraints = NO;
    _actionBar.backgroundColor = WQMTheme.raisedSurfaceColor;
    _actionBar.layer.cornerRadius = 18;
    _actionBar.layer.cornerCurve = kCACornerCurveContinuous;
    _actionBar.hidden = YES;

    _actionLabel = [UILabel new];
    _actionLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _actionLabel.textColor = UIColor.secondaryLabelColor;
    _actionLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _copyButton = [self actionBarButton:@"doc.on.doc" label:WQML(@"BROWSER_COPY", @"复制")
                                 action:@selector(copyPicked)];
    _cutButton = [self actionBarButton:@"scissors" label:WQML(@"BROWSER_CUT", @"剪切")
                                action:@selector(cutPicked)];
    _exportButton = [self actionBarButton:@"square.and.arrow.up" label:WQML(@"LENS_EXPORT", @"导出")
                                   action:@selector(exportPicked)];
    _deleteButton = [self actionBarButton:@"trash" label:WQML(@"LENS_DELETE", @"删除")
                                   action:@selector(deletePicked)];
    _deleteButton.tintColor = WQMTheme.dangerColor;

    [self.tableView addSubview:_actionBar];
    [_actionBar addSubview:_actionLabel];
    [_actionBar addSubview:_copyButton];
    [_actionBar addSubview:_cutButton];
    [_actionBar addSubview:_exportButton];
    [_actionBar addSubview:_deleteButton];
    UILayoutGuide *frame = self.tableView.frameLayoutGuide;
    // Above the floating tab bar, matching the file browser's bar
    // position; the constant is kept current in updateActionBarPosition.
    _actionBarBottom = [_actionBar.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor
                                                                constant:-8];
    [NSLayoutConstraint activateConstraints:@[
        [_actionBar.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [_actionBar.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        _actionBarBottom,
        [_actionBar.heightAnchor constraintEqualToConstant:48],
        [_actionLabel.leadingAnchor constraintEqualToAnchor:_actionBar.leadingAnchor constant:16],
        [_actionLabel.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_actionLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_copyButton.leadingAnchor constant:-8],
        [_copyButton.trailingAnchor constraintEqualToAnchor:_cutButton.leadingAnchor constant:-18],
        [_copyButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_copyButton.widthAnchor constraintEqualToConstant:34],
        [_copyButton.heightAnchor constraintEqualToConstant:34],
        [_cutButton.trailingAnchor constraintEqualToAnchor:_exportButton.leadingAnchor constant:-18],
        [_cutButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_cutButton.widthAnchor constraintEqualToConstant:34],
        [_cutButton.heightAnchor constraintEqualToConstant:34],
        [_exportButton.trailingAnchor constraintEqualToAnchor:_deleteButton.leadingAnchor constant:-18],
        [_exportButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_exportButton.widthAnchor constraintEqualToConstant:34],
        [_exportButton.heightAnchor constraintEqualToConstant:34],
        [_deleteButton.trailingAnchor constraintEqualToAnchor:_actionBar.trailingAnchor constant:-16],
        [_deleteButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_deleteButton.widthAnchor constraintEqualToConstant:34],
        [_deleteButton.heightAnchor constraintEqualToConstant:34],
    ]];
    [self updateActionBarPosition];
    [self updateActionBar];
}

- (UIButton *)actionBarButton:(NSString *)symbol label:(NSString *)label action:(SEL)action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.enabled = NO;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)togglePicking
{
    if (!_picking && (_scanning || !_visibleFiles.count)) return;
    [self setPicking:!_picking];
}

- (void)setPicking:(BOOL)picking
{
    _picking = picking;
    if (!picking) [_pickedPaths removeAllObjects];
    [_selectButton setTitle:picking ? WQML(@"LENS_DONE", @"完成") : nil
                   forState:UIControlStateNormal];
    [_selectButton setImage:picking ? nil : [UIImage systemImageNamed:@"checkmark.circle"]
                   forState:UIControlStateNormal];
    _selectButton.accessibilityLabel = picking ? WQML(@"LENS_DONE", @"完成")
                                               : WQML(@"LENS_SELECT", @"选择");
    self.refreshControl.enabled = !picking;
    if (picking) [_searchField resignFirstResponder];
    [self updateActionBar];
    [self.tableView reloadData];
}

/// Leaving multi-select whenever the list is about to change under it
/// (new scan, query, category, size or sort), so a picked path can
/// never be acted on while invisible.
- (void)leavePicking
{
    if (_picking) [self setPicking:NO];
}

- (NSArray<WQMAuditFile *> *)pickedFiles
{
    NSMutableArray<WQMAuditFile *> *picked = [NSMutableArray new];
    for (WQMAuditFile *file in _visibleFiles) {
        if ([_pickedPaths containsObject:file.absolutePath]) [picked addObject:file];
    }
    return picked;
}

- (void)updateActionBar
{
    _actionBar.hidden = !_picking;
    _selectButton.enabled = _picking || (!_scanning && _visibleFiles.count > 0);
    NSArray<WQMAuditFile *> *picked = [self pickedFiles];
    unsigned long long bytes = 0;
    BOOL cuttable = picked.count > 0;
    for (WQMAuditFile *file in picked) {
        bytes += file.bytes;
        if ([WQMFileOperationMenu writeRefusedForPath:file.absolutePath.stringByDeletingLastPathComponent]) {
            cuttable = NO;
        }
    }
    _actionLabel.text = picked.count
        ? [NSString stringWithFormat:WQML(@"LENS_SELECTED", @"已选 %lu 项 · %@"),
           (unsigned long)picked.count, WQMFormatBytes(bytes)]
        : WQML(@"LENS_NOTHING_SELECTED", @"请先选择项目。");
    _copyButton.enabled = picked.count > 0;
    _cutButton.enabled = cuttable;
    _exportButton.enabled = picked.count > 0;
    _deleteButton.enabled = picked.count > 0;
}

- (void)stagePickedMove:(BOOL)move
{
    NSArray<WQMAuditFile *> *picked = [self pickedFiles];
    if (!picked.count) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (WQMAuditFile *file in picked) [paths addObject:file.absolutePath];
    [self setPicking:NO];
    [WQMFilePasteboard.shared stagePaths:paths move:move];
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:move ? WQML(@"BROWSER_CUT_DONE", @"已剪切")
                                      : WQML(@"BROWSER_COPIED", @"已复制")];
}

- (void)copyPicked { [self stagePickedMove:NO]; }
- (void)cutPicked { [self stagePickedMove:YES]; }

- (void)exportPicked
{
    NSArray<WQMAuditFile *> *picked = [self pickedFiles];
    if (!picked.count) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (WQMAuditFile *file in picked) [paths addObject:file.absolutePath];
    [self setPicking:NO];
    [WQMFileExport exportPaths:paths from:self completion:nil];
}

- (void)deletePicked
{
    [self deleteFiles:[self pickedFiles]];
}

- (void)deleteFiles:(NSArray<WQMAuditFile *> *)files
{
    if (!files.count) return;
    if (!_deleter) {
        _deleter = [[WQMAuditFileDeleter alloc] initWithAppsByBundle:_appsByBundle
                                                           presenter:self];
    }
    __weak typeof(self) weakSelf = self;
    [_deleter deleteFiles:files completion:^(NSSet<NSString *> *removedPaths) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (removedPaths.count) {
            NSMutableArray<WQMAuditFile *> *kept = [NSMutableArray new];
            for (WQMAuditFile *file in self->_allFiles) {
                if (![removedPaths containsObject:file.absolutePath]) [kept addObject:file];
            }
            self->_allFiles = kept;
            [self->_pickedPaths minusSet:removedPaths];
        }
        if (self->_picking) [self setPicking:NO];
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
    _searchField.backgroundColor = WQMSoftFillColor();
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

    // What the scan has found so far, and how much of it matches.
    _scanLabel = [UILabel new];
    _scanLabel.font = WQMMotionTabularFont(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleCaption1, 20));
    _scanLabel.textColor = UIColor.secondaryLabelColor;
    _scanLabel.accessibilityIdentifier = @"global-search.progress";
    _matchLabel = [UILabel new];
    _matchLabel.font = _scanLabel.font;
    _matchLabel.textColor = UIColor.secondaryLabelColor;
    _matchLabel.textAlignment = NSTextAlignmentRight;
    [_matchLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_matchLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *progress = [[UIStackView alloc] initWithArrangedSubviews:@[_scanLabel, _matchLabel]];
    progress.spacing = 8;
    progress.layoutMarginsRelativeArrangement = YES;
    progress.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 22, 0, 22);

    // The kinds of file, one capsule each, wrapping onto a second row
    // when they no longer fit side by side.
    _categoryChips = [NSMutableArray new];
    NSArray<NSString *> *titles = WQMSearchCategoryTitles();
    for (NSUInteger index = 0; index < titles.count; index++) {
        UIButton *chip = [self chipWithTitle:titles[index] category:(WQMFileCategory)index];
        [_categoryChips addObject:chip];
    }
    _chipsView = [[WQMChipFlowView alloc] initWithChips:_categoryChips];
    _chipsView.accessibilityIdentifier = @"global-search.category";
    _chipsHeight = [_chipsView.heightAnchor constraintEqualToConstant:36];
    _chipsHeight.active = YES;
    WQMChipFlowView *chips = _chipsView;

    // Size and order as two quiet words with a menu behind each.
    _sizeButton = [self textMenuButtonWithIdentifier:@"global-search.size"];
    _sortButton = [self textMenuButtonWithIdentifier:@"global-search.sort"];
    UIStackView *options = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeButton, _sortButton, [UIView new]]];
    options.spacing = 16;
    options.layoutMarginsRelativeArrangement = YES;
    options.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);

    // The heading of the results: "6 个文件" on the left, "共 857 MB" on the right.
    _summaryLabel = [UILabel new];
    _summaryLabel.font = WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 32);
    _summaryLabel.textColor = UIColor.labelColor;
    _summaryLabel.numberOfLines = 1;
    _summaryLabel.adjustsFontSizeToFitWidth = YES;
    _summaryLabel.minimumScaleFactor = 0.7;
    _summaryLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _summaryLabel.accessibilityIdentifier = @"global-search.summary";
    _summaryDetailLabel = [UILabel new];
    _summaryDetailLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    _summaryDetailLabel.textColor = UIColor.secondaryLabelColor;
    _summaryDetailLabel.textAlignment = NSTextAlignmentRight;
    [_summaryDetailLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_summaryDetailLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_summaryLabel, _summaryDetailLabel]];
    summary.alignment = UIStackViewAlignmentLastBaseline;
    summary.spacing = 8;
    summary.layoutMarginsRelativeArrangement = YES;
    summary.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);

    _header = [[UIStackView alloc] initWithArrangedSubviews:@[fieldWrap, progress, chips, options, summary]];
    _header.axis = UILayoutConstraintAxisVertical;
    _header.spacing = 10;
    [_header setCustomSpacing:14 afterView:progress];
    [_header setCustomSpacing:4 afterView:chips];
    [_header setCustomSpacing:14 afterView:options];
    _header.layoutMarginsRelativeArrangement = YES;
    _header.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 0, 8, 0);
    _header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 260);
    self.tableView.tableHeaderView = _header;

    [self refreshFilterMenus];
    [self updateScanLabel];
    [self updateSummary];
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
        UIColor *background = on ? chosenFill : WQMSoftFillColor();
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
    [self leavePicking];
    [self refreshFilterMenus];
    [self reapplyFilter];
}

#pragma mark Search field

- (void)queryChanged
{
    [self leavePicking];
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
    UIColor *fill = focused ? UIColor.systemBackgroundColor : WQMSoftFillColor();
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
            [self leavePicking];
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
            [self leavePicking];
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

- (void)loadFiles
{
    [self leavePicking];
    if (_scanning) {
        [self.refreshControl endRefreshing];
        return;
    }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        [self.refreshControl endRefreshing];
        _summaryLabel.text = WQML(@"GLOBAL_SEARCH_BUSY", @"另一个操作正在进行，请稍后再试。");
        _summaryDetailLabel.text = nil;
        [self.tableView reloadData];
        return;
    }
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
    _matchedTotal = 0;
    _matchedBytes = 0;
    _scannedApps = 0;
    _totalApps = _apps.count;
    [self updateScanLabel];
    [self updateSummary];
    [self.tableView reloadData];
    NSArray<WQMAppModel *> *apps = [_apps copy];
    __weak typeof(self) weakSelf = self;
    // The person is on this page waiting for the list. Utility QoS throttles
    // the disk reads this walk is made of (docs/SCAN_INDEX_PLAN.md §9.7).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfScan);
        // Several apps at a time (WQMScanWidth); each app's files are shown as it finishes.
        NSObject *gate = [NSObject new];
        __block NSUInteger finished = 0;
        WQMRunConcurrently(apps.count, WQMScanWidth(), QOS_CLASS_USER_INITIATED,
                           ^BOOL { return cancellation.cancelled; }, ^(NSUInteger index) {
            WQMAppModel *app = apps[index];
            dispatch_async(dispatch_get_main_queue(), ^{
                [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:
                    WQML(@"GLOBAL_SEARCH_PROGRESS", @"正在扫描 %lu/%lu · %@"),
                    (unsigned long)(index + 1), (unsigned long)apps.count, app.displayName]];
            });
            if (app.bundleIdentifier.length && app.accessAvailable && app.identityKnown) {
                WQM_PERF_BEGIN(perfItem);
                // Shared with Large Files: an app unchanged since the last walk is not walked again.
                BOOL reused = NO;
                WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForApp:app cancellation:cancellation reused:&reused];
                WQM_PERF_ITEM(perfItem, @"files.search", app.bundleIdentifier, @"%lu files%@%@",
                              (unsigned long)catalog.files.count, reused ? @", reused" : @"",
                              catalog && !catalog.complete ? [@", incomplete: " stringByAppendingString:catalog.incompleteReason ?: @"?"] : @"");
                (void)reused;
                NSArray<WQMAuditFile *> *files = nil;
                if (catalog) {
                    files = [WQMFileAudit filesFromCatalog:catalog appName:app.displayName
                                         bundleIdentifier:app.bundleIdentifier
                                            containerPath:app.containerPath includeCaches:NO];
                }
                if (files.count) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) self = weakSelf;
                        if (!self || generation != self->_generation) return;
                        [self->_allFiles addObjectsFromArray:files];
                        [self scheduleRefresh];
                    });
                }
            }
            // The scan count under the field moves on once this app is done, readable or not.
            NSUInteger done;
            @synchronized (gate) { done = ++finished; }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_generation) return;
                self->_scannedApps = MAX(self->_scannedApps, done);
                [self updateScanLabel];
            });
        });
        WQM_PERF_FLUSH(perfScan, @"files.search", @"%lu apps%@, bulk fallback %lu/%lu", (unsigned long)apps.count,
                       cancellation.cancelled ? @", cancelled" : @"", WQBulkListFallbackCounts().used, WQBulkListFallbackCounts().succeeded);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            [WQMLongOperationBanner.shared hide];
            [self.refreshControl endRefreshing];
            self->_scanning = NO;
            [self updateActionBar];
            self->_cancelled = cancellation.cancelled;
            self->_cancellation = nil;
            [self updateScanLabel];
            [self reapplyFilter];
        });
    });
}

/// The words under the field: how far the scan is, and how many match.
- (void)updateScanLabel
{
    if (_scanning) {
        _scanLabel.text = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_SCAN_STEP", @"正在扫描 %lu/%lu 个 App"),
                           (unsigned long)_scannedApps, (unsigned long)_totalApps];
    } else if (_cancelled) {
        _scanLabel.text = WQML(@"GLOBAL_SEARCH_CANCELLED", @"扫描已取消。");
    } else {
        NSNumberFormatter *formatter = [NSNumberFormatter new];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        _scanLabel.text = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_SCAN_DONE", @"已扫描 %lu 个 App · %@ 个文件"),
                           (unsigned long)_totalApps, [formatter stringFromNumber:@(_allFiles.count)]];
    }
    _matchLabel.text = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_MATCH_COUNT", @"%lu 个匹配"),
                        (unsigned long)_matchedTotal];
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
        NSUInteger total = 0;
        unsigned long long bytes = 0;
        // A newer request is already waiting: skip the work, not only the result.
        BOOL current = atomic_load(&self->_filterGeneration) == generation;
        if (current) {
            NSArray<WQMAuditFile *> *matched = [WQMFileAudit searchFiles:files query:query category:category
                minimumBytes:minimumBytes sort:sortOrder limit:0];
            total = matched.count;
            for (WQMAuditFile *file in matched) bytes += file.bytes;
            visible = matched.count > WQMGlobalSearchDisplayLimit
                ? [matched subarrayWithRange:NSMakeRange(0, WQMGlobalSearchDisplayLimit)] : matched;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_filtersInFlight -= 1;
            if (current && atomic_load(&self->_filterGeneration) == generation) {
                [self showMatches:visible total:total bytes:bytes];
            }
            if (!self->_filtersInFlight && self->_refreshPending) {
                self->_refreshPending = NO;
                [self reapplyFilter];
            }
        });
    });
}

- (void)showMatches:(NSArray<WQMAuditFile *> *)visible total:(NSUInteger)total bytes:(unsigned long long)bytes
{
    _matchedTotal = total;
    _matchedBytes = bytes;
    _visibleFiles = visible;
    [self updateActionBar];
    [self updateScanLabel];
    [self updateSummary];
    [self.tableView reloadData];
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

/// The heading above the results, in the words of the search's state.
- (void)updateSummary
{
    NSString *title;
    NSString *detail = nil;
    if (_cancelled && !_matchedTotal) {
        title = WQML(@"GLOBAL_SEARCH_CANCELLED", @"扫描已取消。");
    } else if (!_matchedTotal) {
        title = _scanning ? WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
                          : WQML(@"GLOBAL_SEARCH_EMPTY", @"没有匹配的文件。");
    } else if (_matchedTotal > _visibleFiles.count) {
        title = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_LIMIT", @"显示前 %lu 个 · 共 %lu 个匹配"),
                 (unsigned long)_visibleFiles.count, (unsigned long)_matchedTotal];
        detail = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_TOTAL_BYTES", @"共 %@"), WQMFormatBytes(_matchedBytes)];
    } else {
        title = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_FILE_COUNT", @"%lu 个文件"), (unsigned long)_matchedTotal];
        detail = _scanning ? WQML(@"GLOBAL_SEARCH_STILL_SCANNING", @"正在扫描…")
                           : [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_TOTAL_BYTES", @"共 %@"), WQMFormatBytes(_matchedBytes)];
    }
    if (![_summaryLabel.text isEqualToString:title]) {
        BOOL animated = _summaryLabel.window && _summaryLabel.text.length && !WQMTheme.shouldReduceMotion;
        UILabel *label = _summaryLabel;
        if (animated) WQMMotionSwapText(label, ^{ label.text = title; });
        else label.text = title;
    }
    _summaryDetailLabel.text = detail;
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
        if (_scanning) {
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
    [cell setPicking:_picking picked:[_pickedPaths containsObject:file.absolutePath]];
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
    if (_picking) {
        if ([_pickedPaths containsObject:file.absolutePath]) {
            [_pickedPaths removeObject:file.absolutePath];
        } else {
            [_pickedPaths addObject:file.absolutePath];
        }
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self updateActionBar];
        return;
    }
    [self presentActionsForFile:file indexPath:indexPath];
}

/// Long press on a match: copy always, cut / rename only when the source may
/// be written, delete into the recycle bin last. The empty row gets no menu,
/// and neither does a row while multi-selecting.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
    if (_picking) return nil;
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= _visibleFiles.count) return nil;
    WQMAuditFile *file = _visibleFiles[(NSUInteger)indexPath.row];
    NSString *path = file.absolutePath;
    if (!path.length) return nil;
    NSString *name = file.relativePath.lastPathComponent ?: @"";
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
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
            [weakSelf deleteFiles:@[file]];
        }];
        deleteAction.attributes = UIMenuElementAttributesDestructive;
        if ([self->_noAccessPaths containsObject:file.absolutePath]) {
            deleteAction.attributes |= UIMenuElementAttributesDisabled;
        }
        [actions addObject:deleteAction];
        return [UIMenu menuWithTitle:name children:actions];
    }];
}

- (void)presentActionsForFile:(WQMAuditFile *)file indexPath:(NSIndexPath *)indexPath
{
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:file.relativePath.lastPathComponent
                                                                  message:file.relativePath
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"PREVIEW", @"预览") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (app) {
            int access = WQMOpenAppContainer(app);
            if (access < 0) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"FILE_CHANGED", @"变化")
                                                     message:WQML(@"FILE_SCAN_FAILED", @"目录已变化或访问受限，请刷新应用列表后重试。")];
                return;
            }
            close(access);
        }
        WQMFilePreviewViewController *preview = [[WQMFilePreviewViewController alloc]
            initWithFilePath:file.absolutePath name:file.relativePath.lastPathComponent];
        [self.navigationController pushViewController:preview animated:YES];
    }]];
    if (app) {
        [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"FILE_OPEN_FOLDER", @"打开所在目录") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
                initWithApp:app relativePath:file.relativePath.stringByDeletingLastPathComponent];
            [self.navigationController pushViewController:lens animated:YES];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
