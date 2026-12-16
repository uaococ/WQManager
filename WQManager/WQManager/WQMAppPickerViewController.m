//
#import "WQMAppIconView.h"
//  WQMAppPickerViewController.m
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

#import "WQMAppPickerViewController.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQMBackupStore.h"
#import "WQMBackupTimelineView.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMFrameProbe.h"
#import "WQMCardListCell.h"

static const CGFloat kWQMPickerIconSide = 44;

#pragma mark - Row

/// One app: its icon at a fixed size with a hairline round it, the name, "size · Bundle ID",
/// and, when it has backups, how many and how recent (mu/WQManager-新建备份选App-demo.html).
@interface WQMAppPickerCell : UITableViewCell
@property (nonatomic, strong, readonly) WQMAppIconView *iconView;
- (void)configureWithApp:(WQMAppModel *)app backups:(nullable NSArray *)backups;
@end

@implementation WQMAppPickerCell {
    UILabel *_name;
    UILabel *_size;
    UILabel *_dot;
    UILabel *_identifier;
    UIStackView *_line;
    UILabel *_backups;
    UIView *_backupsChip;
    UIStackView *_texts;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        // One white rounded card per app, like the home list: clear cell,
        // card inset 5 top/bottom (10 between cards) and 16 each side.
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIView *card = [UIView new];
        card.backgroundColor = WQMTheme.surfaceColor;
        card.layer.cornerRadius = 30;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:card];
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        chevron.contentMode = UIViewContentModeScaleAspectFit;
        chevron.tintColor = WQMTheme.separatorColor;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:chevron];

        // The icons come rounded: the view only adds the hairline, so nothing is clipped.
        // Fixed at 44 pt with a hairline: the icon swaps itself in when it arrives, the row is
        // never reloaded for it (scrolling stays smooth).
        _iconView = [[WQMAppIconView alloc] initWithSide:kWQMPickerIconSide];
        _iconView.cornerRatio = 0.225;
        _iconView.borderWidth = 0.5;
        _iconView.borderColor = UIColor.separatorColor;

        _name = [UILabel new];
        _name.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 26);
        _name.adjustsFontForContentSizeCategory = YES;
        _name.textColor = WQMTheme.textPrimaryColor;
        _size = [UILabel new];
        _size.font = WQMMotionTabularFont(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22));
        _size.textColor = WQMTheme.textPrimaryColor;
        [_size setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_size setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _dot = [UILabel new];
        _dot.text = @"·";
        _dot.font = _size.font;
        _dot.textColor = WQMTheme.textSecondaryColor;
        [_dot setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_dot setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _identifier = [UILabel new];
        _identifier.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular] maximumPointSize:20];
        _identifier.textColor = WQMTheme.textSecondaryColor;
        _identifier.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _line = [[UIStackView alloc] initWithArrangedSubviews:@[_size, _dot, _identifier]];
        _line.spacing = 5;
        _line.alignment = UIStackViewAlignmentFirstBaseline;

        _backups = [UILabel new];
        _backups.font = WQMScaledFont(11.5, UIFontWeightSemibold, UIFontTextStyleCaption1, 20);
        _backups.textColor = UIColor.systemGreenColor;
        _backups.translatesAutoresizingMaskIntoConstraints = NO;
        _backupsChip = [UIView new];
        _backupsChip.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.13];
        _backupsChip.layer.cornerRadius = 8;
        _backupsChip.layer.cornerCurve = kCACornerCurveContinuous;
        [_backupsChip addSubview:_backups];
        [NSLayoutConstraint activateConstraints:@[
            [_backups.leadingAnchor constraintEqualToAnchor:_backupsChip.leadingAnchor constant:7],
            [_backups.trailingAnchor constraintEqualToAnchor:_backupsChip.trailingAnchor constant:-7],
            [_backups.topAnchor constraintEqualToAnchor:_backupsChip.topAnchor constant:2],
            [_backups.bottomAnchor constraintEqualToAnchor:_backupsChip.bottomAnchor constant:-2],
        ]];

        _texts = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _line, _backupsChip]];
        _texts.axis = UILayoutConstraintAxisVertical;
        _texts.alignment = UIStackViewAlignmentLeading;
        _texts.spacing = 2;
        [_texts setCustomSpacing:5 afterView:_line];
        _texts.translatesAutoresizingMaskIntoConstraints = NO;

        [card addSubview:_iconView];
        [card addSubview:_texts];
        NSLayoutConstraint *iconTop = [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:10];
        [NSLayoutConstraint activateConstraints:@[
            [card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_iconView.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
            [_iconView.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            iconTop,
            [_texts.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [_texts.trailingAnchor constraintEqualToAnchor:chevron.leadingAnchor constant:-8],
            [_texts.topAnchor constraintEqualToAnchor:card.topAnchor constant:11],
            [_texts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-11],
            [_line.widthAnchor constraintLessThanOrEqualToAnchor:_texts.widthAnchor],
            [chevron.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
            [chevron.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [chevron.widthAnchor constraintEqualToConstant:14],
            [chevron.heightAnchor constraintEqualToConstant:20],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitPreferredContentSizeCategory.class]
                           withAction:@selector(traitsDidChange)];
        [self traitsDidChange];
    }
    return self;
}

/// Larger text puts the size and the Bundle ID on lines of their own.
- (void)traitsDidChange
{
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _line.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _line.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentFirstBaseline;
    _line.spacing = large ? 1 : 5;
    _dot.hidden = large;
    _name.numberOfLines = large ? 0 : 1;
    _identifier.numberOfLines = large ? 0 : 1;
    _identifier.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
}

- (void)configureWithApp:(WQMAppModel *)app backups:(NSArray *)backups
{
    NSString *name = app.displayName.length ? app.displayName : app.bundleIdentifier;
    _name.text = name;
    _size.text = app.sizeKnown ? app.formattedSize : WQML(@"APP_SIZE_UNKNOWN", @"未知");
    _identifier.text = app.bundleIdentifier ?: @"";
    [_iconView showBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    NSUInteger count = [backups.firstObject unsignedIntegerValue];
    NSString *backupText = nil;
    if (count) {
        backupText = [NSString stringWithFormat:WQML(@"BACKUP_PICKER_HAS_BACKUPS", @"已有 %lu 份 · 最近 %@"),
                      (unsigned long)count, WQMBackupRelativeText(backups.lastObject)];
        NSMutableAttributedString *text = [NSMutableAttributedString new];
        NSTextAttachment *clock = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:@"clock"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:9 weight:UIImageSymbolWeightBold]]
                imageWithTintColor:UIColor.systemGreenColor renderingMode:UIImageRenderingModeAlwaysOriginal]];
        [text appendAttributedString:[NSAttributedString attributedStringWithAttachment:clock]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:backupText]]];
        [text addAttributes:@{NSFontAttributeName: _backups.font} range:NSMakeRange(0, text.length)];
        _backups.attributedText = text;
    }
    _backupsChip.hidden = count == 0;
    NSMutableArray<NSString *> *spoken = [NSMutableArray arrayWithObjects:name, _size.text, nil];
    if (backupText) [spoken addObject:backupText];
    self.accessibilityLabel = [spoken componentsJoinedByString:@"，"];
    self.accessibilityValue = app.bundleIdentifier;
}

@end

#pragma mark - Page

@interface WQMAppPickerViewController () <UISearchBarDelegate>

@property (nonatomic, copy, nullable) void (^completion)(WQMAppModel *app);
@property (nonatomic, copy) NSArray<WQMAppModel *> *apps;
@property (nonatomic, copy) NSArray<WQMAppModel *> *visibleApps;
/// Backups of each app by Bundle ID: @[count, newest date].
@property (nonatomic, copy) NSDictionary<NSString *, NSArray *> *backupsByApp;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSString *scanStatus;
@property (nonatomic) BOOL loaded;
@property (nonatomic) BOOL scanning;
@property (nonatomic, strong, nullable) WQScanCancellation *scanCancellation;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UILabel *countLabel;
#if DEBUG
@property (nonatomic, strong, nullable) WQMFrameProbe *frameProbe;
#endif

@end

@implementation WQMAppPickerViewController

- (instancetype)initWithCompletion:(void (^)(WQMAppModel * _Nullable))completion
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _completion = [completion copy];
        _apps = @[];
        _visibleApps = @[];
        _backupsByApp = @{};
        _query = @"";
        _scanStatus = @"";
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.title = WQML(@"BACKUP_PICKER_TITLE", @"新建备份");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.accessibilityIdentifier = @"backups.picker.table";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 74;
    WQMCardListTableConfigure(self.tableView);
    [self.tableView registerClass:WQMAppPickerCell.class forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:WQMCardListCell.class forCellReuseIdentifier:@"status"];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:WQML(@"COMMON_CANCEL", @"取消")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(cancelTapped)];

    UISearchBar *searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    searchBar.searchBarStyle = UISearchBarStyleMinimal;
    searchBar.placeholder = WQML(@"BACKUP_PICKER_SEARCH", @"搜索 App");
    searchBar.delegate = self;
    [searchBar sizeToFit];
    self.searchBar = searchBar;
    self.tableView.tableHeaderView = searchBar;

    self.countLabel = [UILabel new];
    self.countLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    self.countLabel.adjustsFontForContentSizeCategory = YES;
    self.countLabel.textColor = WQMTheme.textSecondaryColor;


    [self loadCachedApps];
#if DEBUG
    self.frameProbe = [WQMFrameProbe probeForScrollView:self.tableView name:@"picker"];
#endif
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    // 用户下滑关闭 sheet 时不会走取消按钮，这里兜底停掉扫描，避免扫描器继续跑。
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) [self cancelScanning];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_scanCancellation cancel];
#if DEBUG
    [_frameProbe stop];
#endif
}

#pragma mark - Data

/// UI checks and scrolling measurements: WQM_UI_PICKER_APPS=<n> lists n made-up apps (示例 App 1…n)
/// instead of the device's.
static NSArray<WQMAppModel *> *WQMPickerDebugApps(void)
{
#if DEBUG
    const char *count = getenv("WQM_UI_PICKER_APPS");
    if (!count) return nil;
    NSMutableArray<WQMAppModel *> *apps = [NSMutableArray new];
    for (int index = 1; index <= atoi(count); index++) {
        WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:[NSString stringWithFormat:@"com.example.app%d", index]
                                                             displayName:[NSString stringWithFormat:@"示例 App %d", index]
                                                           containerPath:@""
                                                                dataSize:(unsigned long long)(21e9 / (index * 0.9 + 0.1))];
        app.sizeKnown = YES;
        [apps addObject:app];
    }
    return apps;
#else
    return nil;
#endif
}

/// The backups of every app, read once as the page opens: @[count, newest date] by Bundle ID.
static NSDictionary<NSString *, NSArray *> *WQMPickerBackupsByApp(void)
{
    NSMutableDictionary<NSString *, NSArray *> *result = [NSMutableDictionary new];
    for (WQMBackupGroup *group in [WQMBackupStore groupsForRecords:[WQMBackupStore allBackups]]) {
        if (group.bundleIdentifier.length && group.backups.count) {
            result[group.bundleIdentifier] = @[@(group.backups.count), group.latestAt ?: NSDate.distantPast];
        }
    }
    return result;
}

- (void)loadCachedApps
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMAppModel *> *apps = WQMPickerDebugApps();
        if (!apps) {
            WQMAppCacheSnapshot *snapshot = [WQMAppCache load];
            apps = [WQMAppModel apps:snapshot.apps ?: @[] sortedByOrder:WQMAppSortOrderSizeDescending];
        }
        // Worked out here once, so the first letters typed in the search do not stall the list.
        for (WQMAppModel *app in apps) (void)app.searchInitials;
        NSDictionary *backups = WQMPickerBackupsByApp();
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self.loaded = YES;
            self.apps = apps;
            self.backupsByApp = backups;
            [self rebuildVisibleApps];
            // 缓存为空才扫：扫描很重，已有索引时没必要再跑一遍。
            if (apps.count == 0) [self startScanningIfNeeded];
        });
    });
}

- (void)startScanningIfNeeded
{
    if (self.scanning) return;
    self.scanning = YES;
    self.scanStatus = WQML(@"BACKUP_PICKER_SCANNING_DETAIL", @"首次打开需要扫描设备上的 App，请稍候。");
    [self rebuildVisibleApps];

    WQScanCancellation *cancellation = [WQScanCancellation new];
    self.scanCancellation = cancellation;
    __weak typeof(self) weakSelf = self;
    WQMAppScanner *scanner = [WQMAppScanner new];
    [scanner scanWithCancellation:cancellation
                         progress:^(NSString *status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.scanCancellation != cancellation) return;
            self.scanStatus = status ?: @"";
            [self updateStatusRow];
        });
    } completion:^(WQMAppScanResult *result) {
        NSArray<WQMAppModel *> *apps = result.cancelled ? nil
            : [WQMAppModel apps:result.apps ?: @[] sortedByOrder:WQMAppSortOrderSizeDescending];
        for (WQMAppModel *app in apps) (void)app.searchInitials;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.scanCancellation != cancellation) return;
            self.scanCancellation = nil;
            self.scanning = NO;
            if (apps) self.apps = apps;
            [self rebuildVisibleApps];
        });
        if (!result.cancelled && result.apps.count) {
            // 索引写盘放到后台：这里只关心下次打开能立刻出列表。
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [WQMAppCache saveResult:result recordHistory:NO];
            });
        }
    }];
}

- (void)cancelScanning
{
    [self.scanCancellation cancel];
    self.scanCancellation = nil;
    self.scanning = NO;
}

- (void)rebuildVisibleApps
{
    NSString *query = [self.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (query.length == 0) {
        self.visibleApps = self.apps;
    } else {
        NSString *lowercase = query.lowercaseString;
        NSMutableArray<WQMAppModel *> *matches = [NSMutableArray new];
        for (WQMAppModel *app in self.apps) {
            if ([app.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.bundleIdentifier rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.searchInitials rangeOfString:lowercase].location != NSNotFound) {
                [matches addObject:app];
            }
        }
        self.visibleApps = matches;
    }
    [self updateCount];
    [self.tableView reloadData];
}

- (void)updateCount
{
    BOOL searching = [self.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    if (!self.loaded || self.scanning || (!searching && self.apps.count == 0)) {
        self.countLabel.text = @"";
        return;
    }
    self.countLabel.text = searching
        ? [NSString localizedStringWithFormat:WQML(@"BACKUP_PICKER_FOUND", @"找到 %lu 个"), (unsigned long)self.visibleApps.count]
        : [NSString localizedStringWithFormat:WQML(@"BACKUP_PICKER_TOTAL", @"共 %lu 个"), (unsigned long)self.apps.count];
}

/// The scan's progress line changes many times a second: update that one row only.
- (void)updateStatusRow
{
    if (self.visibleApps.count || [self.tableView numberOfRowsInSection:0] != 1) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    if ([cell isKindOfClass:WQMCardListCell.class]) {
        [(WQMCardListCell *)cell subtitleLabel].text = self.scanStatus.length ? self.scanStatus
            : WQML(@"BACKUP_PICKER_SCANNING_DETAIL", @"首次打开需要扫描设备上的 App，请稍候。");
    }
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(self.visibleApps.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row >= (NSInteger)self.visibleApps.count) return [self statusCellForTableView:tableView];

    WQMAppPickerCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    WQMAppModel *app = self.visibleApps[indexPath.row];
    [cell configureWithApp:app backups:self.backupsByApp[app.bundleIdentifier ?: @""]];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"backups.picker.%ld", (long)indexPath.row];
    return cell;
}

- (UITableViewCell *)statusCellForTableView:(UITableView *)tableView
{
    WQMCardListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"status"];
    NSString *title = nil, *subtitle = nil;
    UIView *trailing = nil;
    if (self.scanning) {
        title = WQML(@"BACKUP_PICKER_SCANNING_TITLE", @"正在扫描 App…");
        subtitle = self.scanStatus.length ? self.scanStatus
            : WQML(@"BACKUP_PICKER_SCANNING_DETAIL", @"首次打开需要扫描设备上的 App，请稍候。");
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        trailing = spinner;
    } else if (self.query.length > 0 && self.apps.count > 0) {
        title = WQML(@"BACKUP_PICKER_NO_MATCH", @"没有符合搜索的 App");
        subtitle = WQML(@"BACKUP_PICKER_NO_MATCH_DETAIL", @"换个名称或 Bundle ID 试试。");
    } else {
        title = WQML(@"BACKUP_PICKER_EMPTY", @"没有找到可备份的 App");
        subtitle = WQML(@"BACKUP_PICKER_EMPTY_DETAIL", @"请确认设备已配对，并允许读取 App 数据。");
    }
    [cell configureTitle:title subtitle:subtitle image:nil];
    cell.titleLabel.font = WQMScaledFont(15, UIFontWeightMedium, UIFontTextStyleBody, 26);
    cell.subtitleLabel.font = WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    if (trailing) [cell setTrailingView:trailing];
    cell.accessibilityIdentifier = @"backups.picker.status";
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)self.visibleApps.count) return;
    [self.searchBar resignFirstResponder];
    WQMAppModel *app = self.visibleApps[indexPath.row];
    [self finishWithApp:app];
}

/// "按占用从大到小排列" at the left, how many at the right.
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    UILabel *title = [UILabel new];
    title.text = WQML(@"BACKUP_PICKER_HEADER", @"按占用从大到小排列");
    title.font = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 22);
    title.adjustsFontForContentSizeCategory = YES;
    title.textColor = WQMTheme.textSecondaryColor;
    title.numberOfLines = 0;
    [self.countLabel removeFromSuperview];
    [self.countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[title, self.countLabel]];
    row.spacing = 12;
    row.alignment = UIStackViewAlignmentLastBaseline;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    UITableViewHeaderFooterView *header = [UITableViewHeaderFooterView new];
    [header.contentView addSubview:row];
    header.contentView.backgroundColor = WQMTheme.canvasColor;
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:header.contentView.leadingAnchor constant:32],
        [row.trailingAnchor constraintEqualToAnchor:header.contentView.trailingAnchor constant:-32],
        [row.topAnchor constraintEqualToAnchor:header.contentView.topAnchor constant:18],
        [row.bottomAnchor constraintEqualToAnchor:header.contentView.bottomAnchor constant:-8],
    ]];
    return header;
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView
{
    [self.searchBar resignFirstResponder];
}

#pragma mark - Search

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    self.query = searchText ?: @"";
    [self rebuildVisibleApps];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [searchBar resignFirstResponder];
}

#pragma mark - Actions

- (void)cancelTapped
{
    [self finishWithApp:nil];
}

- (void)finishWithApp:(WQMAppModel *)app
{
    [self cancelScanning];
    void (^completion)(WQMAppModel *) = self.completion;
    self.completion = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (completion) completion(app);
    }];
}

@end
