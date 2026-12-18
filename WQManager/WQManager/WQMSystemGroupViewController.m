#import "WQMSystemGroupViewController.h"
#import "WQAccess.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMPathBarView.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQMBackupListCells.h"

#include <sys/stat.h>

/// Known System Group children, without the "systemgroup." prefix every
/// real directory carries. The parent cannot be listed (it gets no token;
/// its children do), so these are probed and only existing ones shown.
static NSArray<NSString *> *WQMSystemGroupKnownNames(void)
{
    return @[
        @"com.apple.configurationprofiles",
        @"com.apple.icloud.findmydevice.managed",
        @"com.apple.lsd.iconscache",
        @"com.apple.mobilegestaltcache",
        @"com.apple.nsurlstoragedresources",
        @"com.apple.osanalytics",
        @"com.apple.pisco.suinfo",
    ];
}

/// The Chinese name a known system group shows under, matched on the
/// distinctive part of its identifier.
static NSString *WQMSystemGroupChineseName(NSString *name)
{
    if ([name containsString:@"mobilegestaltcache"]) return WQML(@"SYSTEM_GROUP_NAME_GESTALT", @"Gestalt缓存");
    if ([name containsString:@"configurationprofiles"]) return WQML(@"SYSTEM_GROUP_NAME_PROFILES", @"描述文件");
    if ([name containsString:@"findmydevice"]) return WQML(@"SYSTEM_GROUP_NAME_FINDMY", @"查找");
    if ([name containsString:@"iconscache"]) return WQML(@"SYSTEM_GROUP_NAME_ICONS", @"图标缓存");
    if ([name containsString:@"osanalytics"]) return WQML(@"SYSTEM_GROUP_NAME_ANALYTICS", @"系统分析");
    if ([name containsString:@"pisco"]) return WQML(@"SYSTEM_GROUP_NAME_LOCATION", @"定位");
    // The real identifier is nsurlstoragedresources.
    if ([name containsString:@"nsurlstor"]) return WQML(@"SYSTEM_GROUP_NAME_URLSTORAGE", @"网络存储");
    return name;
}

/// "2.43 GB" as a large number and a grey unit, as on the App-group page.
static NSAttributedString *WQMSystemGroupSizeText(NSString *formatted)
{
    UIFont *numberFont = WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *unitFont = WQMScaledFont(22, UIFontWeightSemibold, UIFontTextStyleTitle2, 38);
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

/// One system-group row in the home app-list style: the icon on a round
/// disc at the left, the Chinese name over the group identifier, the
/// size on the right and a chevron. Tapping browses the group.
@interface WQMSystemGroupCell : UITableViewCell
@property (nonatomic, strong) WQMBackupIconDisc *iconDisc;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UILabel *sizeLabel;
@end

@implementation WQMSystemGroupCell {
    UIView *_capsule;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *capsule = [UIView new];
        capsule.backgroundColor = WQMSoftFillColor();
        capsule.layer.cornerRadius = 30;
        capsule.layer.cornerCurve = kCACornerCurveContinuous;
        capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:capsule];

        _capsule = capsule;

        // Name over identifier, as on the home app list: 16pt semibold
        // over 12pt monospaced secondary, each on one line, cut in the
        // middle so the head and the tail stay readable.
        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

        _detailLabel = [UILabel new];
        _detailLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]
            maximumPointSize:22];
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
        _sizeLabel.font = WQMMotionTabularFont(
            WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
        _sizeLabel.textColor = UIColor.labelColor;
        _sizeLabel.textAlignment = NSTextAlignmentRight;
        _sizeLabel.numberOfLines = 2;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel.widthAnchor constraintLessThanOrEqualToConstant:96].active = YES;

        UIImageView *chevron = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"chevron.right"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithTextStyle:UIFontTextStyleFootnote
                                         scale:UIImageSymbolScaleMedium]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired
                                   forAxis:UILayoutConstraintAxisHorizontal];
        [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];

        // Same disc as the home app list: 48pt white circle, 30pt icon.
        _iconDisc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _iconDisc.iconView.cornerRatio = 8.0 / 30;
        [_iconDisc setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_iconDisc setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *lead = [[UIStackView alloc] initWithArrangedSubviews:@[_iconDisc, texts]];
        lead.spacing = 12;
        lead.alignment = UIStackViewAlignmentCenter;
        [lead setContentHuggingPriority:UILayoutPriorityDefaultLow
                                forAxis:UILayoutConstraintAxisHorizontal];
        [lead setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                              forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc]
            initWithArrangedSubviews:@[lead, _sizeLabel, chevron]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [capsule addSubview:row];

        // Home app-list geometry: card 5pt above and below the row,
        // content inset 9pt inside the card.
        [NSLayoutConstraint activateConstraints:@[
            [capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.topAnchor constraintEqualToAnchor:capsule.topAnchor constant:9],
            [row.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:9],
            [row.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-9],
            [row.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor constant:-9],
        ]];
    }
    return self;
}

@end

@interface WQMSystemGroupViewController ()
@property (nonatomic, copy) NSString *rootPath;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *rows;
@property (nonatomic) BOOL probing;
@property (nonatomic) BOOL toastWhenDone;
@end

@implementation WQMSystemGroupViewController

- (instancetype)initSystemGroup
{
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _rootPath = @"/private/var/containers/Shared/SystemGroup";
    }
    return self;
}

- (NSString *)areaTitle
{
    return WQML(@"SYSTEM_GROUP", @"系统共享容器");
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = [self areaTitle];
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    self.tableView.tableHeaderView = [self buildPathHeader];
    [self.tableView registerClass:WQMSystemGroupCell.class forCellReuseIdentifier:@"system-area"];
    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(probeManual)
                  forControlEvents:UIControlEventValueChanged];
    [self probe];
}

/// The file list's path row: the full root path on one scrolling line,
/// copy button fixed at the right.
- (UIView *)buildPathHeader
{
    NSMutableArray<NSString *> *segments = [NSMutableArray new];
    for (NSString *component in self.rootPath.pathComponents) {
        if ([component isEqualToString:@"/"]) continue;
        [segments addObject:segments.count ? component
                                           : [@"/" stringByAppendingString:component]];
    }
    WQMPathBarView *row = [WQMPathBarView new];
    [row setSegments:segments rootIsBold:NO];
    row.segmentsTappable = NO;
    __weak typeof(self) weakSelf = self;
    row.copyHandler = ^{ [weakSelf copyRootPath]; };
    row.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *header = [UIView new];
    [header addSubview:row];
    // The overview card, as on the App-group page: count over the total.
    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    UILabel *caption = [UILabel new];
    caption.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    caption.textColor = UIColor.secondaryLabelColor;
    caption.numberOfLines = 0;
    caption.text = [NSString stringWithFormat:
        WQML(@"SYSTEM_GROUP_SUMMARY", @"系统共享容器 %lu 个"),
        (unsigned long)self.rows.count];
    unsigned long long total = 0;
    for (NSDictionary<NSString *, id> *entry in self.rows) {
        if ([entry[@"sizeKnown"] boolValue]) total += [entry[@"size"] unsignedLongLongValue];
    }
    UILabel *totalLabel = [UILabel new];
    totalLabel.attributedText = WQMSystemGroupSizeText(WQMFormatBytes(total));
    totalLabel.accessibilityLabel = WQMFormatBytes(total);
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[caption, totalLabel]];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 2;
    [content setCustomSpacing:6 afterView:totalLabel];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[row, card]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:header.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-16],
    ]];
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) width = UIScreen.mainScreen.bounds.size.width;
    header.frame = CGRectMake(0, 0, width,
                              [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                    withHorizontalFittingPriority:UILayoutPriorityRequired
                                          verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height);
    return header;
}

- (void)copyRootPath
{
    UIPasteboard.generalPasteboard.string = self.rootPath;
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
}

- (void)probeManual
{
    // Pull to refresh: no flashing "正在读取…" banner (this page reads in
    // a blink); say "已刷新" when it is actually done.
    self.toastWhenDone = YES;
    [self probe];
}

- (void)probe
{
    if (self.probing) {
        [self.refreshControl endRefreshing];
        return;
    }
    self.probing = YES;
    NSString *root = self.rootPath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray new];
        for (NSString *name in WQMSystemGroupKnownNames()) {
            NSString *path = [root stringByAppendingPathComponent:
                              [@"systemgroup." stringByAppendingString:name]];
            BOOL borrowed = wq_grant_acquire(path);
            struct stat st;
            BOOL exists = wq_stat(path, &st) && S_ISDIR(st.st_mode);
            unsigned long long bytes = 0;
            WQMeasureResult measured = exists
                ? wq_measure_tree(path, nil, &bytes) : WQMeasureResultMissing;
            if (borrowed) wq_grant_release(path);
            if (exists) {
                [rows addObject:@{@"name": name, @"path": path,
                                  @"size": @(bytes),
                                  @"sizeKnown": @(measured == WQMeasureResultKnown)}];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self.probing = NO;
            [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                unsigned long long x = [a[@"size"] unsignedLongLongValue];
                unsigned long long y = [b[@"size"] unsignedLongLongValue];
                if (x != y) return x > y ? NSOrderedAscending : NSOrderedDescending;
                return [a[@"name"] compare:b[@"name"]];
            }];
            self.rows = rows;
            self.tableView.tableHeaderView = [self buildPathHeader];
            [self.tableView reloadData];
            [self.refreshControl endRefreshing];
            if (self.toastWhenDone) {
                self.toastWhenDone = NO;
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"CONTAINERS_REFRESHED", @"已刷新")];
            }
        });
    });
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMSystemGroupCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"system-area" forIndexPath:indexPath];
    NSDictionary<NSString *, id> *row = self.rows[(NSUInteger)indexPath.row];
    NSString *name = row[@"name"];
    unsigned long long bytes = [row[@"size"] unsignedLongLongValue];
    NSString *size = [row[@"sizeKnown"] boolValue] ? WQMFormatBytes(bytes)
        : bytes > 0 ? [NSString stringWithFormat:
              WQML(@"CONTAINERS_SIZE_AT_LEAST", @"至少 %@"), WQMFormatBytes(bytes)]
        : WQML(@"CONTAINERS_SIZE_UNKNOWN", @"大小未知");
    NSString *iconBundle = @"com.apple.Preferences";
    if ([name containsString:@"findmydevice"]) iconBundle = @"com.apple.findmy";
    else if ([name containsString:@"iconscache"]) iconBundle = @"com.apple.mobileslideshow";
    else if ([name containsString:@"mobilegestaltcache"]) iconBundle = @"com.apple.Preferences";
    else if ([name containsString:@"osanalytics"]) iconBundle = @"com.apple.Diagnostics";
    else if ([name containsString:@"pisco"]) iconBundle = @"com.apple.Maps";
    else if ([name containsString:@"nsurlstor"]) iconBundle = @"com.apple.mobilesafari";
    [cell.iconDisc setBundleIdentifier:iconBundle
                           displayName:WQMSystemGroupChineseName(name)];
    cell.nameLabel.text = WQMSystemGroupChineseName(name);
    cell.detailLabel.text = name;
    cell.sizeLabel.text = size;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@",
                               cell.nameLabel.text, name, size];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary<NSString *, id> *row = self.rows[(NSUInteger)indexPath.row];
    WQMSpaceLensViewController *browser =
        [[WQMSpaceLensViewController alloc] initWithPath:row[@"path"]
                                                   title:WQMSystemGroupChineseName(row[@"name"])];
    [self.navigationController pushViewController:browser animated:YES];
}

@end
