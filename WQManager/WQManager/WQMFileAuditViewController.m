#import "WQMFileAuditViewController.h"
#import "WQMFileIndex.h"
#import "WQMScanConcurrency.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMFileAudit.h"
#import "WQMFileCatalog.h"
#import "WQMFilePreviewViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMContainerAccess.h"
#import "WQMFileAccessMark.h"
#import "WQMAppClosedPrompt.h"
#import "WQMFileExport.h"
#import "WQMFileOperationMenu.h"
#import "WQMFileOperations.h"
#import "WQMOperationStore.h"
#import "WQMSafeTrashMover.h"
#import "WQMTrashStore.h"

/// How many of the largest files the list shows.
static const NSUInteger WQMLargeFileLimit = 50;

#pragma mark - Cells

/// "从大到小" over the list.
@interface WQMAuditHeadingCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title;
@end

@implementation WQMAuditHeadingCell {
    UILabel *_title;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _title = WQMMakeLabel(WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34), UIColor.labelColor, 0);
        _title.accessibilityTraits = UIAccessibilityTraitHeader;
        _title.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_title];
        [NSLayoutConstraint activateConstraints:@[
            [_title.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:18],
            [_title.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [_title.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [_title.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title
{
    _title.text = title;
}

@end

/// One large file, laid out like a trash row: a white rounded card with
/// an icon and two text lines (name, then app and folder as one path
/// line), the size at the far right. Built like the trash cell — own
/// subviews and a full constraint chain — so automatic row height
/// measures unambiguously.
@interface WQMAuditFileCell : UITableViewCell
- (void)configureWithFile:(WQMAuditFile *)file noAccess:(BOOL)noAccess;
- (void)setPicking:(BOOL)picking picked:(BOOL)picked;
@end

@implementation WQMAuditFileCell {
    UIView *_card;
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UIImageView *_lockView;
    UIImageView *_checkView;
    UILabel *_sizeLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _card = [UIView new];
        _card.backgroundColor = WQMTheme.surfaceColor;
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.userInteractionEnabled = NO;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"doc.fill"]];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_iconView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];

        // A long name wraps in full instead of truncating; the row grows.
        _nameLabel = [UILabel new];
        _nameLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        _nameLabel.numberOfLines = 0;
        _nameLabel.lineBreakMode = NSLineBreakByCharWrapping;
        _detailLabel = [UILabel new];
        _detailLabel.numberOfLines = 0;
        _detailLabel.lineBreakMode = NSLineBreakByCharWrapping;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.alignment = UIStackViewAlignmentFill;
        texts.spacing = 2;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow
                                 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];

        _lockView = [[UIImageView alloc] initWithImage:WQMNoAccessLockImage()];
        _lockView.tintColor = WQMTheme.textSecondaryColor;
        _lockView.contentMode = UIViewContentModeScaleAspectFit;
        _lockView.translatesAutoresizingMaskIntoConstraints = NO;
        _lockView.hidden = YES;
        [_lockView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];

        _checkView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"circle"]];
        _checkView.tintColor = WQMTheme.textSecondaryColor;
        _checkView.contentMode = UIViewContentModeScaleAspectFit;
        _checkView.translatesAutoresizingMaskIntoConstraints = NO;
        _checkView.hidden = YES;
        [_checkView setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [_checkView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];

        _sizeLabel = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightBold, UIFontTextStyleSubheadline, 24)),
                                  UIColor.labelColor, 1);
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[_iconView, texts, _lockView, _checkView, _sizeLabel]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 12;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:row];

        // Card inset 5 top/bottom (10 between cards, like the trash list)
        // and 16 on each side; the row pinned inside with real padding.
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.topAnchor constraintEqualToAnchor:_card.topAnchor constant:14],
            [row.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-14],
            [row.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:20],
            [row.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-20],
            [_iconView.widthAnchor constraintEqualToConstant:24],
            [_iconView.heightAnchor constraintEqualToConstant:24],
            [_checkView.widthAnchor constraintEqualToConstant:22],
            [_checkView.heightAnchor constraintEqualToConstant:22],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)configureWithFile:(WQMAuditFile *)file noAccess:(BOOL)noAccess
{
    _nameLabel.text = file.relativePath.lastPathComponent;
    _nameLabel.textColor = noAccess ? WQMTheme.textSecondaryColor : WQMTheme.textPrimaryColor;
    NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
    // App name and folder are one path line, not two: "LCSign · Documents/…".
    NSString *pathLine = [NSString stringWithFormat:@"%@ · %@",
                          file.appName ?: @"", folder.length ? folder : @"/"];
    NSString *folderLine = WQMSubtitleWithNoAccess(pathLine, noAccess);
    _detailLabel.attributedText = [[NSAttributedString alloc]
        initWithString:folderLine
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:12.5],
                         NSForegroundColorAttributeName: WQMTheme.textSecondaryColor}];
    _iconView.tintColor = WQMTheme.textSecondaryColor;
    _lockView.hidden = !noAccess;
    _sizeLabel.text = WQMFormatBytes(file.bytes);
    self.accessibilityLabel = _nameLabel.text;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@",
                               _sizeLabel.text, folderLine];
    [self setNeedsLayout];
}

- (void)setPicking:(BOOL)picking picked:(BOOL)picked
{
    _checkView.hidden = !picking;
    _checkView.image = [UIImage systemImageNamed:picked ? @"checkmark.circle.fill" : @"circle"];
    _checkView.tintColor = picked ? WQMTheme.accentColor : WQMTheme.textSecondaryColor;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_card, highlighted);
}

@end

/// Nothing to list: a symbol on a soft disc, a line and a smaller line, centred.
@interface WQMAuditEmptyCell : UITableViewCell
- (void)configureWithSymbol:(NSString *)symbol title:(NSString *)title detail:(nullable NSString *)detail busy:(BOOL)busy;
@end

@implementation WQMAuditEmptyCell {
    UIImageView *_icon;
    UIActivityIndicatorView *_spinner;
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIView *disc = [UIView new];
        disc.backgroundColor = WQMSoftFillColor();
        disc.layer.cornerRadius = 32;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.tintColor = UIColor.secondaryLabelColor;
        _icon.contentMode = UIViewContentModeCenter;
        _icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:_icon];
        [disc addSubview:_spinner];
        _title = WQMMakeLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28), UIColor.labelColor, 0);
        _title.textAlignment = NSTextAlignmentCenter;
        _detail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
        _detail.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 6;
        [stack setCustomSpacing:14 afterView:disc];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:64],
            [disc.heightAnchor constraintEqualToConstant:64],
            [_icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [_spinner.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_spinner.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:40],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-40],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-24],
        ]];
    }
    return self;
}

- (void)configureWithSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail busy:(BOOL)busy
{
    _icon.image = busy ? nil : [UIImage systemImageNamed:symbol];
    if (busy) [_spinner startAnimating]; else [_spinner stopAnimating];
    _title.text = title;
    _detail.text = detail;
    _detail.hidden = detail.length == 0;
}

@end

#pragma mark - Controller

@implementation WQMFileAuditViewController {
    NSArray<WQMAppModel *> *_apps;
    NSDictionary<NSString *, WQMAppModel *> *_appsByBundle;
    WQMFileCatalogCancellation *_cancellation;
    NSArray<WQMAuditFile *> *_largeFiles;
    /// Absolute paths the last access check found unreadable.
    NSSet<NSString *> *_noAccessPaths;
    BOOL _loading;
    BOOL _cancelled;
    BOOL _needsRescan;
    BOOL _entered;
    NSUInteger _generation;
    /// Multi-select, like the file browser: 选择 top right, a bottom bar
    /// with copy / cut / export / delete. Picked rows are indexes into
    /// _largeFiles, so a rescan leaves picking first.
    BOOL _picking;
    NSMutableIndexSet *_picked;
    UIBarButtonItem *_selectItem;
    UIView *_actionBar;
    UILabel *_actionLabel;
    UIButton *_copyButton;
    UIButton *_cutButton;
    UIButton *_exportButton;
    UIButton *_deleteButton;
    /// Running totals while a multi-app delete moves group by group.
    NSUInteger _deleteTotal;
    NSUInteger _deleteRemoved;
    NSMutableArray<NSNumber *> *_deleteOutcomes;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _apps = [apps copy];
        NSMutableDictionary *byBundle = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) if (app.bundleIdentifier.length) byBundle[app.bundleIdentifier] = app;
        _appsByBundle = byBundle;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"AUDIT_LARGE_FILES", @"大文件");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 96;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(12, 0, 24, 0);
    self.tableView.accessibilityIdentifier = @"file-audit.table";
    [self.tableView registerClass:WQMAuditHeadingCell.class forCellReuseIdentifier:@"heading"];
    [self.tableView registerClass:WQMAuditFileCell.class forCellReuseIdentifier:@"file"];
    [self.tableView registerClass:WQMAuditEmptyCell.class forCellReuseIdentifier:@"empty"];
    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(loadAudit) forControlEvents:UIControlEventValueChanged];
    _picked = [NSMutableIndexSet new];
    _selectItem = [[UIBarButtonItem alloc] initWithTitle:WQML(@"LENS_SELECT", @"选择")
                                                   style:UIBarButtonItemStylePlain
                                                  target:self
                                                  action:@selector(togglePicking)];
    _selectItem.accessibilityIdentifier = @"audit.large.select";
    self.navigationItem.rightBarButtonItem = _selectItem;
    [self buildActionBar];
    [self loadAudit];
}

/// The multi-select bar, like the file browser's: 已选 N 项 · 大小 on the
/// left, copy / cut / export / delete on the right. Pinned to the table's
/// frame guide so it stays put while the list scrolls under it.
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
    _actionLabel.textColor = WQMTheme.textSecondaryColor;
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
    [NSLayoutConstraint activateConstraints:@[
        [_actionBar.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [_actionBar.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        [_actionBar.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-8],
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
    [self setPicking:!_picking];
}

- (void)setPicking:(BOOL)picking
{
    _picking = picking;
    if (!picking) [_picked removeAllIndexes];
    _selectItem.title = picking ? WQML(@"LENS_DONE", @"完成") : WQML(@"LENS_SELECT", @"选择");
    self.refreshControl.enabled = !picking;
    self.tableView.contentInset = UIEdgeInsetsMake(12, 0, picking ? 64 : 24, 0);
    [self updateActionBar];
    [self.tableView reloadData];
}

- (NSArray<WQMAuditFile *> *)pickedFiles
{
    NSMutableArray<WQMAuditFile *> *picked = [NSMutableArray new];
    [_picked enumerateIndexesUsingBlock:^(NSUInteger idx, __unused BOOL *stop) {
        if (idx < self->_largeFiles.count) [picked addObject:self->_largeFiles[idx]];
    }];
    return picked;
}

- (void)updateActionBar
{
    _actionBar.hidden = !_picking;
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

- (void)dealloc
{
    [_cancellation cancel];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (_needsRescan) {
        _needsRescan = NO;
        [self loadAudit];
    }
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) [_cancellation cancel];
}

/// The rows on screen rise in, 0.05 s apart.
- (void)playRowEntranceWithDelay:(NSTimeInterval)delay
{
    if (WQMTheme.shouldReduceMotion || !self.view.window) return;
    [self.tableView layoutIfNeeded];
    NSArray<NSIndexPath *> *paths = [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger step = 0;
    for (NSIndexPath *path in paths) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
        if (!cell) continue;
        NSTimeInterval at = delay + step * 0.05;
        WQMMotionRiseIn(cell.contentView, 0.5, at);
        step++;
    }
}

#pragma mark Loading

- (void)loadAudit
{
    if (_loading) { [self.refreshControl endRefreshing]; return; }
    if (_picking) [self setPicking:NO];
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"AUDIT_SCANNING", @"正在扫描可访问的 App…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        [self.refreshControl endRefreshing];
        return;
    }
    _cancellation = cancellation;
    _loading = YES;
    _cancelled = NO;
    NSUInteger generation = ++_generation;
    [self.tableView reloadData];
    NSArray *apps = [_apps copy];
    __weak typeof(self) weakSelf = self;
    // The person is on this page waiting for the list. Utility QoS throttles
    // the disk reads this walk is made of (docs/SCAN_INDEX_PLAN.md §9.7).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfScan);
        // Several apps at a time (WQMScanWidth). Each app's files go to its own
        // slot, so the list is put together in the same order as one at a time.
        NSMutableArray *perApp = [NSMutableArray arrayWithCapacity:apps.count];
        for (NSUInteger index = 0; index < apps.count; index++) [perApp addObject:@[]];
        NSObject *gate = [NSObject new];
        WQMRunConcurrently(apps.count, WQMScanWidth(), QOS_CLASS_USER_INITIATED,
                           ^BOOL { return cancellation.cancelled; }, ^(NSUInteger index) {
            WQMAppModel *app = apps[index];
            dispatch_async(dispatch_get_main_queue(), ^{
                [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:
                    WQML(@"AUDIT_PROGRESS", @"正在扫描 %lu/%lu · %@"),
                    (unsigned long)(index + 1), (unsigned long)apps.count, app.displayName]];
            });
            if (!app.bundleIdentifier.length || !app.accessAvailable || !app.identityKnown) return;
            WQM_PERF_BEGIN(perfItem);
            // Shared with Find Files: an app unchanged since the last walk is not walked again.
            BOOL reused = NO;
            WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForApp:app cancellation:cancellation reused:&reused];
            WQM_PERF_ITEM(perfItem, @"files.audit", app.bundleIdentifier, @"%lu files%@%@",
                          (unsigned long)catalog.files.count, reused ? @", reused" : @"",
                          catalog && !catalog.complete ? [@", incomplete: " stringByAppendingString:catalog.incompleteReason ?: @"?"] : @"");
            (void)reused;
            if (catalog) {
                NSArray *files = [WQMFileAudit filesFromCatalog:catalog appName:app.displayName
                                               bundleIdentifier:app.bundleIdentifier
                                                  containerPath:app.containerPath includeCaches:NO];
                @synchronized (gate) { perApp[index] = files; }
            }
        });
        NSMutableArray<WQMAuditFile *> *allFiles = [NSMutableArray new];
        for (NSArray *files in perApp) [allFiles addObjectsFromArray:files];
        WQM_PERF_FLUSH(perfScan, @"files.audit", @"%lu apps, %lu files%@, bulk fallback %lu/%lu", (unsigned long)apps.count,
                       (unsigned long)allFiles.count, cancellation.cancelled ? @", cancelled" : @"", WQBulkListFallbackCounts().used, WQBulkListFallbackCounts().succeeded);
        // The largest 50, largest first.
        NSArray *large = [WQMFileAudit largeFiles:allFiles minimumBytes:0 limit:WQMLargeFileLimit];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            [WQMLongOperationBanner.shared hide];
            [self.refreshControl endRefreshing];
            self->_loading = NO;
            self->_cancelled = cancellation.cancelled;
            self->_largeFiles = large;
            [self checkAccessForLargeFiles:large generation:generation];
            // The first full result plays the entrance; a rescan just settles in.
            BOOL entrance = !self->_entered && !self->_cancelled && self.view.window != nil;
            if (entrance) self->_entered = YES;
            [self.tableView reloadData];
            if (entrance) [self playRowEntranceWithDelay:0.3];
        });
    });
}

/// Which listed large files refuse reading, checked off the main thread.
/// The scan dropped its grants, so each container's grant is borrowed
/// again for its files; a container whose grant cannot be had leaves its
/// rows unmarked rather than guess.
- (void)checkAccessForLargeFiles:(NSArray<WQMAuditFile *> *)files generation:(NSUInteger)generation
{
    if (!files.count) {
        _noAccessPaths = nil;
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary<NSString *, NSMutableArray<WQMAuditFile *> *> *byContainer =
            [NSMutableDictionary new];
        for (WQMAuditFile *file in files) {
            if (!file.containerPath.length) continue;
            NSMutableArray<WQMAuditFile *> *group = byContainer[file.containerPath];
            if (!group) {
                group = [NSMutableArray new];
                byContainer[file.containerPath] = group;
            }
            [group addObject:file];
        }
        NSMutableSet<NSString *> *noAccess = [NSMutableSet new];
        for (NSString *container in byContainer) {
            if (!wq_grant_acquire(container)) continue;
            for (WQMAuditFile *file in byContainer[container]) {
                if (WQMPathHasNoAccess(file.absolutePath, NO)) {
                    [noAccess addObject:file.absolutePath];
                }
            }
            wq_grant_release(container);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            if ([self->_noAccessPaths isEqualToSet:noAccess]) return;
            self->_noAccessPaths = noAccess;
            [self.tableView reloadData];
        });
    });
}

#pragma mark Table

- (BOOL)showsEmpty
{
    return _loading || _largeFiles.count == 0;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if ([self showsEmpty]) return 1;
    // The heading, then the files largest first.
    return (NSInteger)_largeFiles.count + 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([self showsEmpty]) {
        WQMAuditEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_loading) {
            cell.accessibilityIdentifier = nil;
            [cell configureWithSymbol:@"hourglass" title:WQML(@"AUDIT_SCANNING", @"正在扫描可访问的 App…") detail:nil busy:YES];
        } else if (_cancelled) {
            cell.accessibilityIdentifier = @"audit.large.empty";
            [cell configureWithSymbol:@"xmark.circle" title:WQML(@"AUDIT_CANCELLED", @"扫描已取消。")
                               detail:WQML(@"AUDIT_NO_LARGE_SUB", @"下拉重新扫描，或检查 App 是否仍可访问。") busy:NO];
        } else {
            cell.accessibilityIdentifier = @"audit.large.empty";
            [cell configureWithSymbol:@"externaldrive" title:WQML(@"AUDIT_NO_LARGE_FILES", @"没有文件")
                               detail:WQML(@"AUDIT_NO_LARGE_SUB", @"下拉重新扫描，或检查 App 是否仍可访问。") busy:NO];
        }
        return cell;
    }
    if (indexPath.row == 0) {
        WQMAuditHeadingCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading" forIndexPath:indexPath];
        [cell configureWithTitle:WQML(@"AUDIT_LIST_HEADING", @"从大到小")];
        return cell;
    }
    NSUInteger index = (NSUInteger)indexPath.row - 1;
    WQMAuditFileCell *cell = [tableView dequeueReusableCellWithIdentifier:@"file" forIndexPath:indexPath];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"audit.large.%lu", (unsigned long)index];
    WQMAuditFile *file = _largeFiles[index];
    [cell configureWithFile:file
                   noAccess:[_noAccessPaths containsObject:file.absolutePath]];
    [cell setPicking:_picking picked:[_picked containsIndex:index]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self showsEmpty] || indexPath.row == 0) return;
    NSUInteger index = (NSUInteger)indexPath.row - 1;
    if (index >= _largeFiles.count) return;
    if (_picking) {
        if ([_picked containsIndex:index]) {
            [_picked removeIndex:index];
        } else {
            [_picked addIndex:index];
        }
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self updateActionBar];
        return;
    }
    // One tap goes straight to the folder holding the file; no sheet in
    // between, same as Find Files.
    WQMAuditFile *file = _largeFiles[index];
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    if (!app) return;
    WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
        initWithApp:app relativePath:file.relativePath.stringByDeletingLastPathComponent];
    [self.navigationController pushViewController:lens animated:YES];
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    return ![self showsEmpty] && indexPath.row > 0;
}

/// Long press: the same menu as a file-browser row — preview, export,
/// copy, cut, rename, copy path, delete. No access greys everything that
/// would read or write the file; copying the path still works.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
    if (_picking || [self showsEmpty] || indexPath.row == 0) return nil;
    NSUInteger index = (NSUInteger)indexPath.row - 1;
    if (index >= _largeFiles.count) return nil;
    WQMAuditFile *file = _largeFiles[index];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [weakSelf menuForFile:file];
    }];
}

- (UIMenu *)menuForFile:(WQMAuditFile *)file
{
    NSString *name = file.relativePath.lastPathComponent;
    NSString *path = file.absolutePath;
    BOOL noAccess = [_noAccessPaths containsObject:path];
    BOOL writable = ![WQMFileOperationMenu writeRefusedForPath:path.stringByDeletingLastPathComponent];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    [actions addObject:[UIAction actionWithTitle:WQML(@"LENS_PREVIEW", @"预览")
                                           image:[UIImage systemImageNamed:@"eye"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        [weakSelf previewFile:file];
    }]];
    [actions addObject:[UIAction actionWithTitle:WQML(@"LENS_EXPORT", @"导出")
                                           image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [WQMFileExport exportPaths:@[path] from:self completion:nil];
    }]];
    [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_COPY", @"复制")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        [WQMFilePasteboard.shared stagePaths:@[path] move:NO];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"BROWSER_COPIED", @"已复制")];
    }]];
    if (writable) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_CUT", @"剪切")
                                               image:[UIImage systemImageNamed:@"scissors"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [WQMFilePasteboard.shared stagePaths:@[path] move:YES];
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [WQMAlertPresenter showToast:WQML(@"BROWSER_CUT_DONE", @"已剪切")];
        }]];
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                                               image:[UIImage systemImageNamed:@"pencil"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf promptRenameFile:file];
        }]];
    }
    // Copy path last, right before the destructive item, like the browser.
    UIAction *copyPathAction = [UIAction actionWithTitle:WQML(@"LENS_COPY_PATH", @"复制路径")
                                                   image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
        UIPasteboard.generalPasteboard.string = path;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
    }];
    [actions addObject:copyPathAction];
    UIAction *deleteAction = [UIAction actionWithTitle:WQML(@"LENS_DELETE", @"删除")
                                                   image:[UIImage systemImageNamed:@"trash"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
        [weakSelf deleteFiles:@[file]];
    }];
    deleteAction.attributes = UIMenuElementAttributesDestructive;
    [actions addObject:deleteAction];

    if (noAccess) {
        for (UIAction *action in actions) {
            if (action != copyPathAction) {
                action.attributes |= UIMenuElementAttributesDisabled;
            }
        }
    }
    return [UIMenu menuWithTitle:name children:actions];
}

- (void)previewFile:(WQMAuditFile *)file
{
    // The audit scan drops its grants, so re-open the container before the
    // preview reads the file directly.
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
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
}

- (void)promptRenameFile:(WQMAuditFile *)file
{
    NSString *path = file.absolutePath;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = path.lastPathComponent;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_RENAME_CONFIRM", @"确定")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf renameFile:file toName:alert.textFields.firstObject.text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)renameFile:(WQMAuditFile *)file toName:(NSString *)name
{
    NSString *path = file.absolutePath;
    if (![WQMFileOperations validName:name] ||
        [WQMFileOperationMenu writeRefusedForPath:path]) {
        [self presentMessage:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                        body:WQML(@"BROWSER_NAME_INVALID", @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
        return;
    }
    NSString *directory = path.stringByDeletingLastPathComponent;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(directory);
        NSString *failure = nil;
        BOOL ok = [WQMFileOperations renamePath:path toName:name error:&failure];
        if (borrowed) wq_grant_release(directory);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_RENAMED", @"已重命名")];
                // The listed name and path changed: rescan, as a pull
                // refresh does.
                self->_needsRescan = YES;
                [self loadAudit];
            } else {
                [self presentMessage:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                                body:failure ?: WQML(@"BROWSER_NAME_INVALID",
                                    @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
            }
        });
    });
}

#pragma mark Delete

/// Straight into the recycle bin, no confirmation dialog, like the file
/// browser. Files can span apps and folders, so they move group by group
/// (one app, one folder per group), each group its own bin session.
- (void)deleteFiles:(NSArray<WQMAuditFile *> *)files
{
    if (!files.count) return;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byKey = [NSMutableDictionary new];
    NSMutableArray<NSMutableDictionary *> *groups = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *appNames = [NSMutableDictionary new];
    for (WQMAuditFile *file in files) {
        NSString *parent = file.absolutePath.stringByDeletingLastPathComponent;
        if (!parent.length) continue;
        if ([WQMFileOperationMenu writeRefusedForPath:parent]) {
            [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                            body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
            return;
        }
        NSString *key = [NSString stringWithFormat:@"%@\n%@", file.bundleIdentifier ?: @"", parent];
        NSMutableDictionary *group = byKey[key];
        if (!group) {
            group = [@{@"app": _appsByBundle[file.bundleIdentifier] ?: [NSNull null],
                       @"level": parent,
                       @"files": [NSMutableArray new]} mutableCopy];
            byKey[key] = group;
            [groups addObject:group];
        }
        [group[@"files"] addObject:file];
        if (file.bundleIdentifier.length) {
            appNames[file.bundleIdentifier] = file.appName ?: file.bundleIdentifier;
        }
    }
    if (!groups.count) return;
    _deleteTotal = files.count;
    _deleteRemoved = 0;
    _deleteOutcomes = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    // One app-closed confirmation for the whole deletion.
    [WQMAppClosedPrompt confirmClosedForContainerApps:appNames
                                              proceed:^(BOOL confirmedClosed) {
        [weakSelf moveDeleteGroups:groups index:0 appsConfirmedClosed:confirmedClosed];
    } cancel:nil];
}

/// The container exactly as the scan recorded it. Nil when its identity was
/// never established, in which case nothing may leave it.
- (nullable WQMSafeTrashContainer *)trashContainerForApp:(WQMAppModel *)app
{
    if (!app || !app.accessAvailable || !app.identityKnown ||
        !app.bundleIdentifier.length || !app.containerPath.length) return nil;
    NSString *identifier = WQMAppContainerIsUIFixture(app) ? nil : app.bundleIdentifier;
    return [[WQMSafeTrashContainer alloc] initWithPath:app.containerPath
                                                device:app.containerDevice
                                                 inode:app.containerInode
                                            identifier:identifier
                              runningBundleIdentifiers:@[app.bundleIdentifier]];
}

- (void)moveDeleteGroups:(NSArray<NSMutableDictionary *> *)groups
                   index:(NSUInteger)index
     appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    if (index >= groups.count) {
        [self finishDelete];
        return;
    }
    NSMutableDictionary *group = groups[index];
    NSArray<WQMAuditFile *> *files = group[@"files"];
    NSString *level = group[@"level"];
    WQMAppModel *app = [group[@"app"] isKindOfClass:WQMAppModel.class] ? group[@"app"] : nil;
    __weak typeof(self) weakSelf = self;
    void (^next)(void) = ^{
        [weakSelf moveDeleteGroups:groups index:index + 1
               appsConfirmedClosed:appsConfirmedClosed];
    };
    WQMSafeTrashContainer *container = [self trashContainerForApp:app];
    if (!container) {
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeContainerChanged)];
        }
        next();
        return;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (WQMAuditFile *file in files) [names addObject:file.relativePath.lastPathComponent];
    NSArray<WQMSafeTrashItem *> *items =
        [WQMSafeTrashMover captureItemsNamed:names inLevel:level container:container];
    for (NSUInteger i = 0; i < items.count; i++) items[i].bytes = files[i].bytes;

    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil cancelHandler:nil]) {
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        next();
        return;
    }
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray new];
    for (WQMSafeTrashItem *item in items) {
        if (item.captured) [planned addObject:[item manifestEntryForContainer:container]];
    }
    NSString *trash = planned.count
        ? [WQMTrashStore prepareSessionForLevel:level source:level items:planned] : nil;
    if (planned.count && !trash) {
        [WQMLongOperationBanner.shared hide];
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")];
        for (NSUInteger i = 0; i < files.count; i++) {
            [_deleteOutcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        next();
        return;
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                          appName:app.displayName ?: @""
                                                 bundleIdentifier:app.bundleIdentifier ?: @""];
    record.scope = level;
    record.safetyBackupPath = trash ?: @"";
    [WQMOperationStore updateRecord:record];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<NSNumber *> *outcomes = [NSMutableArray new];
        if (trash) {
            [outcomes addObjectsFromArray:[WQMSafeTrashMover moveItems:items
                                                         fromContainer:container
                                                           intoSession:trash
                                                   appsConfirmedClosed:appsConfirmedClosed]];
        } else {
            for (NSUInteger i = 0; i < items.count; i++) {
                [outcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
            }
        }
        unsigned long long freed = 0;
        NSUInteger removed = 0;
        NSMutableSet<NSString *> *movedPaths = [NSMutableSet new];
        for (NSUInteger i = 0; i < items.count && i < outcomes.count; i++) {
            if (outcomes[i].integerValue != WQMSafeTrashOutcomeMoved) continue;
            freed += items[i].bytes;
            removed += 1;
            [movedPaths addObject:files[i].absolutePath];
        }
        if (trash && !removed) [WQMTrashStore discardEmptySessionAtPath:trash];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            if (!removed) record.safetyBackupPath = @"";
            record.bytes = freed;
            record.finishedAt = NSDate.date;
            record.status = removed == items.count ? WQMOperationStatusSuccess
                                                    : WQMOperationStatusFailure;
            record.message = [NSString stringWithFormat:WQML(@"LENS_DELETE_DONE", @"删除 %lu 项"),
                              (unsigned long)removed];
            if (record.status == WQMOperationStatusFailure) {
                record.errorMessage = [WQMSafeTrashMover failureSummaryForOutcomes:outcomes] ?:
                    [NSString stringWithFormat:WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                     (unsigned long)(items.count - removed)];
            }
            [WQMOperationStore updateRecord:record];

            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self->_deleteOutcomes addObjectsFromArray:outcomes];
            self->_deleteRemoved += removed;
            if (movedPaths.count) {
                NSMutableArray<WQMAuditFile *> *kept = [NSMutableArray new];
                for (WQMAuditFile *file in self->_largeFiles) {
                    if (![movedPaths containsObject:file.absolutePath]) [kept addObject:file];
                }
                self->_largeFiles = kept;
            }
            next();
        });
    });
}

- (void)finishDelete
{
    if (_picking) [self setPicking:NO];
    [self.tableView reloadData];
    NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:_deleteOutcomes];
    if (_deleteRemoved && _deleteRemoved < _deleteTotal) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [self presentMessage:WQML(@"LENS_TRASH_RESULT_PARTIAL_TITLE", @"部分文件已移入回收站")
                        body:summary ?: [NSString stringWithFormat:
                              WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                              (unsigned long)(_deleteTotal - _deleteRemoved)]];
    } else if (_deleteRemoved) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESULT_TITLE", @"已移入回收站")];
    } else if (_deleteTotal) {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:summary ?: [NSString stringWithFormat:
                              WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                              (unsigned long)_deleteTotal]];
    }
    _deleteTotal = 0;
    _deleteRemoved = 0;
    _deleteOutcomes = nil;
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
