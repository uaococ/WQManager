#import "WQMCommonPathsViewController.h"
#import "WQMCommonPathsStore.h"
#import "WQMAlertPresenter.h"
#import "WQMCardListCell.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"

typedef NS_ENUM(NSInteger, WQMCommonSection) {
    WQMCommonSectionSuggestions = 0,
    WQMCommonSectionRecent,
    WQMCommonSectionPresets,
};

#pragma mark - Compact one-line path cell

/// 一行路径的紧凑行：文件夹图标 + 一行文字，字号统一不缩小，
/// 长路径中间省略保留头尾。建议、最近输入、常用位置共用。
@interface WQMCommonPathCell : WQMCardListCell
@property (nonatomic, strong, readonly) UIImageView *pathIconView;
@property (nonatomic, strong, readonly) UILabel *pathLabel;
- (void)configureText:(NSString *)text symbol:(NSString *)symbol;
/// monospaced NO for the 我的iPhone label row: the monospaced font
/// gives every glyph the same advance, so the Chinese glyphs sit
/// in wide cells and 我的iPhone renders with a visible gap before
/// the i even though the string has no space.
- (void)configureText:(NSString *)text symbol:(NSString *)symbol monospaced:(BOOL)monospaced;
@end

@implementation WQMCommonPathCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    // Compact one-line rows are ~38pt tall; the card list's 30pt radius
    // exceeds half the height and the continuous curve pinches both
    // ends into points. Use the theme medium radius (the tile radius
    // on the home screen) so the corners read as a rounded rectangle.
    self.cardView.layer.cornerRadius = WQMTheme.mediumRadius;
    // Grey option rows on the white page, the same fill the app
    // list rows use (WQMAppRowCell card).
    self.cardView.backgroundColor = WQMSoftFillColor();
    [self configureTitle:nil subtitle:nil image:nil];

    _pathIconView = [UIImageView new];
    // Black outline like the home tiles (white in dark mode), not grey.
    _pathIconView.tintColor = UIColor.labelColor;
    _pathIconView.contentMode = UIViewContentModeScaleAspectFit;
    _pathIconView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cardView addSubview:_pathIconView];

    _pathLabel = [UILabel new];
    _pathLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    _pathLabel.textColor = WQMTheme.textPrimaryColor;
    _pathLabel.numberOfLines = 1;
    _pathLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _pathLabel.adjustsFontSizeToFitWidth = NO;
    _pathLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cardView addSubview:_pathLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_pathIconView.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor constant:16],
        [_pathIconView.centerYAnchor constraintEqualToAnchor:self.cardView.centerYAnchor],
        [_pathIconView.widthAnchor constraintEqualToConstant:20],
        [_pathIconView.heightAnchor constraintEqualToConstant:20],
        [_pathLabel.leadingAnchor constraintEqualToAnchor:_pathIconView.trailingAnchor constant:10],
        [_pathLabel.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor constant:-36],
        [_pathLabel.topAnchor constraintEqualToAnchor:self.cardView.topAnchor constant:11],
        [_pathLabel.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor constant:-11],
    ]];
    return self;
}

- (void)configureText:(NSString *)text symbol:(NSString *)symbol
{
    [self configureText:text symbol:symbol monospaced:YES];
}

- (void)configureText:(NSString *)text symbol:(NSString *)symbol monospaced:(BOOL)monospaced
{
    self.pathLabel.text = text;
    self.pathLabel.font = monospaced
        ? [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular]
        : [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    self.pathIconView.image = [UIImage systemImageNamed:symbol];
}

- (UITargetedPreview *)targetedCardPreview
{
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:
        CGRectInset(self.bounds, 16, 5) cornerRadius:WQMTheme.mediumRadius];
    return [[UITargetedPreview alloc] initWithView:self parameters:parameters];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [self configureTitle:nil subtitle:nil image:nil];
    self.pathLabel.text = nil;
    self.pathIconView.image = nil;
}

@end

#pragma mark - Controller

@interface WQMCommonPathsViewController () <UITextFieldDelegate>
@end

@implementation WQMCommonPathsViewController {
    UITextField *_pathField;
    UILabel *_errorLabel;
    NSArray<NSNumber *> *_sections;
    NSArray<NSString *> *_suggestions;
    NSUInteger _suggestionGeneration;
    NSArray<NSDictionary<NSString *, NSString *> *> *_visiblePresets;
    NSUInteger _presetCheckGeneration;
    BOOL _hasPresetCache;
    BOOL _presetCheckFinished;
    BOOL _openingPath;
    BOOL _hasAppeared;
    BOOL _leftPage;
    CGFloat _headerLayoutWidth;
    BOOL _headerLayoutDirty;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"COMMON_PATHS", @"常用路径");
    WQMInstallLeadingTitle(self);
    // White page like the apps page (systemBackgroundColor there);
    // the grey fills sit on it. Dark mode inverts to black.
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"common-paths.table";
    WQMCardListTableConfigure(self.tableView);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.tableView registerClass:WQMCommonPathCell.class forCellReuseIdentifier:@"path"];
    self.tableView.tableHeaderView = [self buildHeader];
    _headerLayoutDirty = YES;
    // Sections are computed here so the first layout already has the
    // input box and recent rows; no reloadData is forced while the
    // push transition is starting. The preset group shows the last
    // check's cached result on the first frame (page complete at
    // once); the background recheck in viewDidAppear corrects it.
    [self loadCachedPresets];
    [self computeSections];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    // A cancelled interactive pop fires viewDidAppear again although
    // the page never left; only a first entry or a return after truly
    // leaving re-checks (same guard as the access page).
    if (_hasAppeared && !_leftPage) return;
    _hasAppeared = YES;
    _leftPage = NO;
    // Preset permission recheck (grant round trips, container query
    // only if the cached 我的iPhone path no longer reads) starts
    // only after the push transition has finished. The preset group
    // already shows the cached result from the first frame, so
    // entering the page never waits or sits blank; the recheck
    // silently corrects rows whose access changed.
    [self checkPresetsAccessibility];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    _leftPage = YES;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // Header height follows its content (error line shows/hides).
    UIView *header = self.tableView.tableHeaderView;
    if (!header) return;
    CGFloat width = self.tableView.bounds.size.width;
    // Fitting and reassigning the header on every layout pass makes
    // the table relayout repeatedly during the push transition.
    // Only refit when the width changes or the error line toggles.
    if (!_headerLayoutDirty && fabs(width - _headerLayoutWidth) <= 0.5) return;
    _headerLayoutWidth = width;
    _headerLayoutDirty = NO;
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - size.height) > 0.5 ||
        fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, size.height);
        self.tableView.tableHeaderView = header;
    }
}

#pragma mark - Header (white input box + arrow + error)

- (UIView *)buildHeader
{
    UIView *header = [UIView new];
    header.backgroundColor = UIColor.clearColor;

    // 浅灰圆角输入框（与应用列表行同一灰色 WQMSoftFillColor），
    // 文字直接在框里，箭头在右侧同行。
    UIView *box = [UIView new];
    box.backgroundColor = WQMSoftFillColor();
    box.layer.cornerRadius = WQMTheme.mediumRadius;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:box];

    _pathField = [UITextField new];
    _pathField.placeholder = WQML(@"COMMON_PATHS_PLACEHOLDER", @"输入或粘贴路径，如 /private/var/mobile/…");
    _pathField.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    _pathField.textColor = WQMTheme.textPrimaryColor;
    _pathField.backgroundColor = UIColor.clearColor;
    _pathField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _pathField.autocorrectionType = UITextAutocorrectionTypeNo;
    _pathField.spellCheckingType = UITextSpellCheckingTypeNo;
    _pathField.returnKeyType = UIReturnKeyGo;
    _pathField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _pathField.delegate = self;
    _pathField.accessibilityIdentifier = @"common-paths.input";
    [_pathField addTarget:self action:@selector(pathFieldChanged)
         forControlEvents:UIControlEventEditingChanged];

    UIButton *goButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [goButton setImage:[UIImage systemImageNamed:@"arrow.right"]
              forState:UIControlStateNormal];
    // White disc with a black arrow on the grey input box.
    // surfaceColor is the app's white card colour; labelColor is
    // black in light mode. Both are dynamic, so dark mode inverts
    // to a dark disc with a white arrow, still distinct from the
    // grey box behind it.
    goButton.tintColor = UIColor.labelColor;
    goButton.backgroundColor = WQMTheme.surfaceColor;
    goButton.layer.cornerRadius = 18;
    goButton.layer.cornerCurve = kCACornerCurveContinuous;
    goButton.accessibilityIdentifier = @"common-paths.go";
    goButton.accessibilityLabel = WQML(@"COMMON_PATHS_GO", @"前往");
    [goButton addTarget:self action:@selector(goTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_pathField, goButton]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:row];

    _errorLabel = [UILabel new];
    _errorLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.textColor = WQMTheme.dangerColor;
    _errorLabel.numberOfLines = 0;
    _errorLabel.hidden = YES;
    _errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_errorLabel];

    [NSLayoutConstraint activateConstraints:@[
        [box.topAnchor constraintEqualToAnchor:header.topAnchor constant:5],
        [box.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [box.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [box.heightAnchor constraintEqualToConstant:52],
        [row.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-8],
        [row.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [goButton.widthAnchor constraintEqualToConstant:36],
        [goButton.heightAnchor constraintEqualToConstant:36],
        [_errorLabel.topAnchor constraintEqualToAnchor:box.bottomAnchor constant:6],
        [_errorLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:20],
        [_errorLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-20],
        [_errorLabel.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-2],
    ]];
    return header;
}

- (void)showError:(NSString *)message
{
    _errorLabel.text = message;
    _errorLabel.hidden = !message.length;
    _headerLayoutDirty = YES;
    [self.view setNeedsLayout];
}

#pragma mark - Data

/// 预置常用位置：只显示路径（我的iPhone 显示文字），不要标题不要大小。
/// display 为行里显示的文字，name 为打开后的页面标题。
- (NSArray<NSDictionary<NSString *, NSString *> *> *)presetsWithMyPhonePath:(NSString *)myPhonePath
{
    NSString *myPhoneName = WQML(@"COMMON_PRESET_MY_PHONE", @"我的iPhone");
    return @[
        @{@"name": myPhoneName, @"display": myPhoneName,
          @"path": myPhonePath ?: @""},
        @{@"name": @"Application",
          @"display": @"/private/var/mobile/Containers/Data/Application",
          @"path": @"/private/var/mobile/Containers/Data/Application"},
        @{@"name": @"AppGroup",
          @"display": @"/private/var/mobile/Containers/Shared/AppGroup",
          @"path": @"/private/var/mobile/Containers/Shared/AppGroup"},
        @{@"name": @"Media", @"display": @"/private/var/mobile/Media",
          @"path": @"/private/var/mobile/Media"},
        @{@"name": @"Library", @"display": @"/private/var/mobile/Library",
          @"path": @"/private/var/mobile/Library"},
        @{@"name": @"WebClips",
          @"display": @"/private/var/mobile/Library/WebClips",
          @"path": @"/private/var/mobile/Library/WebClips"},
        @{@"name": @"SpringBoard",
          @"display": @"/private/var/mobile/Library/SpringBoard",
          @"path": @"/private/var/mobile/Library/SpringBoard"},
        @{@"name": @"default",
          @"display": @"/private/var/mobile/Library/CallServices/Greetings/default",
          @"path": @"/private/var/mobile/Library/CallServices/Greetings/default"},
        @{@"name": @"mobilegestaltcache",
          @"display": @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches",
          @"path": @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches"},
    ];
}

/// 按上次检查的缓存先显示常用位置组（第一帧页面完整，不等
/// 检查）；无缓存（首次安装）时组里先放一行「正在检查…」。
- (void)loadCachedPresets
{
    NSDictionary *cache = [WQMCommonPathsStore cachedPresetCheck];
    _hasPresetCache = cache != nil;
    if (!cache) return;
    NSSet<NSString *> *visiblePaths =
        [NSSet setWithArray:cache[@"visiblePaths"] ?: @[]];
    NSMutableArray *visible = [NSMutableArray array];
    for (NSDictionary *preset in [self presetsWithMyPhonePath:cache[@"myPhonePath"]]) {
        if ([visiblePaths containsObject:preset[@"path"]])
            [visible addObject:preset];
    }
    _visiblePresets = visible;
}

/// 实际试读一条路径：申请权限后能列目录才算有权限（空目录
/// 算有权限）。后台线程调用。
- (BOOL)probePresetPath:(NSString *)path
{
    if (!path.length) return NO;
    BOOL borrowed = wq_grant_acquire(path);
    NSError *error = nil;
    NSArray *names = borrowed ? [NSFileManager.defaultManager
        contentsOfDirectoryAtPath:path error:&error] : nil;
    if (borrowed) wq_grant_release(path);
    return names && !error;
}

/// 常用位置权限检查：显示先用缓存（见 loadCachedPresets），
/// 这里后台复查全部预置，查完与显示不一致才更新（没权限撤
/// 行、恢复补行）并刷新缓存。全部并行试读；我的iPhone 优先
/// 用缓存的容器路径试读，读不了才按 Group 标识符现查容器
/// （慢枚举），不每次都跑。
- (void)checkPresetsAccessibility
{
    NSUInteger generation = ++_presetCheckGeneration;
    NSString *cachedMyPhonePath =
        [WQMCommonPathsStore cachedPresetCheck][@"myPhonePath"];
    NSArray<NSDictionary<NSString *, NSString *> *> *allPresets =
        [self presetsWithMyPhonePath:nil];
    NSArray<NSDictionary<NSString *, NSString *> *> *fixed =
        [allPresets subarrayWithRange:NSMakeRange(1, allPresets.count - 1)];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        // Slot 0 is 我的iPhone (path resolved inside its probe);
        // the rest are the fixed presets in display order, however
        // many there are.
        NSMutableArray<id> *slots =
            [NSMutableArray arrayWithCapacity:allPresets.count];
        for (NSUInteger i = 0; i < allPresets.count; i++)
            [slots addObject:NSNull.null];
        dispatch_group_t group = dispatch_group_create();
        dispatch_queue_t queue =
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        __block NSString *resolvedMyPhonePath = nil;
        dispatch_group_async(group, queue, ^{
            NSString *path = cachedMyPhonePath;
            BOOL readable = [self probePresetPath:path];
            if (!readable) {
                NSString *root = [WQMCommonPathsStore
                    groupContainerPathForIdentifier:
                        @"group.com.apple.FileProvider.LocalStorage"];
                NSString *resolved = root.length
                    ? [root stringByAppendingPathComponent:@"File Provider Storage"]
                    : nil;
                if (resolved.length && ![resolved isEqualToString:path]) {
                    path = resolved;
                    readable = [self probePresetPath:path];
                } else if (resolved.length) {
                    path = resolved;
                }
            }
            if (readable && path.length) {
                NSDictionary *preset =
                    [self presetsWithMyPhonePath:path].firstObject;
                @synchronized (slots) { slots[0] = preset; }
            }
            // Keep the resolved path for the cache even when it is
            // not readable now, so the next check probes it first
            // instead of re-running the container enumeration.
            resolvedMyPhonePath = path;
        });
        [fixed enumerateObjectsUsingBlock:
            ^(NSDictionary *preset, NSUInteger index, BOOL *stop) {
            dispatch_group_async(group, queue, ^{
                if ([self probePresetPath:preset[@"path"]]) {
                    @synchronized (slots) { slots[index + 1] = preset; }
                }
            });
        }];
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        NSMutableArray *visible = [NSMutableArray array];
        NSMutableArray<NSString *> *visiblePaths = [NSMutableArray array];
        for (id slot in slots) {
            if (slot == NSNull.null) continue;
            NSDictionary *preset = slot;
            [visible addObject:preset];
            [visiblePaths addObject:preset[@"path"]];
        }
        [WQMCommonPathsStore saveCachedPresetCheckWithVisiblePaths:visiblePaths
                                                       myPhonePath:resolvedMyPhonePath];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_presetCheckGeneration) return;
            self->_hasPresetCache = YES;
            self->_presetCheckFinished = YES;
            // Only touch the table when the recheck actually
            // changes what is shown.
            if (![visible isEqualToArray:self->_visiblePresets ?: @[]]) {
                self->_visiblePresets = visible;
                [self reloadSections];
            } else if (!self->_visiblePresets) {
                self->_visiblePresets = visible;
                [self reloadSections];
            }
        });
    });
}

- (void)computeSections
{
    NSMutableArray *sections = [NSMutableArray array];
    if (_suggestions.count) [sections addObject:@(WQMCommonSectionSuggestions)];
    if ([WQMCommonPathsStore recentPaths].count) [sections addObject:@(WQMCommonSectionRecent)];
    // Presets show from cache at once; with no cache yet (first
    // install) the group holds one 正在检查… row until the first
    // check lands, so the page is never blank below the input box.
    if (_visiblePresets.count || (!_hasPresetCache && !_presetCheckFinished))
        [sections addObject:@(WQMCommonSectionPresets)];
    _sections = sections;
}

- (void)reloadSections
{
    [self computeSections];
    [self.tableView reloadData];
}

#pragma mark - Opening paths

/// 打开一个目录；fileName 非空时定位到该文件。读不了时浏览器页自显无法读取。
- (void)openDirectory:(NSString *)path title:(NSString *)title highlightFileName:(NSString *)fileName
{
    WQMSpaceLensViewController *browser = fileName.length
        ? [[WQMSpaceLensViewController alloc] initWithPath:path
                                                     title:title
                                         highlightFileName:fileName]
        : [[WQMSpaceLensViewController alloc] initWithPath:path title:title];
    [self.navigationController pushViewController:browser animated:YES];
}

/// 校验并打开输入/最近路径。先逐层校正成磁盘实际大小写（整条
/// 路径任意大小写都能认），再申请权限确认存在。校正要列目录，
/// 放后台；成功记最近输入（存校正后的路径）并打开。
- (void)openInputPath:(NSString *)raw recordRecent:(BOOL)recordRecent
{
    NSString *normalized = [WQMCommonPathsStore normalizedInputPath:raw];
    if (!normalized.length) {
        [self showError:WQML(@"COMMON_PATHS_ERROR_FORMAT", @"路径格式不对，要以 / 开头的完整路径")];
        return;
    }
    if (_openingPath) return;
    _openingPath = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *path = [WQMCommonPathsStore caseCorrectedPath:normalized] ?: normalized;
        BOOL borrowed = wq_grant_acquire(path);
        BOOL isDirectory = NO;
        BOOL exists = borrowed && [NSFileManager.defaultManager
            fileExistsAtPath:path isDirectory:&isDirectory];
        BOOL parentExists = NO;
        if (!exists) {
            // 父目录存在但本身不存在，和父目录都进不去，分开说。
            NSString *parent = path.stringByDeletingLastPathComponent;
            BOOL parentBorrowed = wq_grant_acquire(parent);
            parentExists = parentBorrowed && [NSFileManager.defaultManager
                fileExistsAtPath:parent];
            if (parentBorrowed) wq_grant_release(parent);
        }
        if (borrowed) wq_grant_release(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_openingPath = NO;
            if (!exists) {
                [self showError:parentExists
                    ? WQML(@"COMMON_PATHS_ERROR_MISSING", @"路径不存在，检查拼写或容器 UUID 是否已变")
                    : WQML(@"COMMON_PATHS_ERROR_NO_ACCESS", @"无权访问或路径不存在，进不去这一层")];
                return;
            }
            [self showError:nil];
            self->_pathField.text = path;
            self->_suggestions = nil;
            if (recordRecent) [WQMCommonPathsStore addRecentPath:path];
            [self reloadSections];
            if (isDirectory) {
                [self openDirectory:path title:path.lastPathComponent highlightFileName:nil];
            } else {
                [self openDirectory:path.stringByDeletingLastPathComponent
                              title:path.stringByDeletingLastPathComponent.lastPathComponent
                  highlightFileName:path.lastPathComponent];
            }
        });
    });
}

- (void)goTapped
{
    [self.view endEditing:YES];
    [self openInputPath:_pathField.text recordRecent:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [self goTapped];
    return NO;
}

#pragma mark - Suggestions

- (void)pathFieldChanged
{
    [self showError:nil];
    NSString *raw = _pathField.text ?: @"";
    NSUInteger generation = ++_suggestionGeneration;
    if (![raw hasPrefix:@"/"]) {
        _suggestions = nil;
        [self reloadSections];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *suggestions = [self suggestionsForInput:raw];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_suggestionGeneration) return;
            if (![self->_pathField.text isEqualToString:raw]) return;
            self->_suggestions = suggestions;
            [self reloadSections];
        });
    });
}

/// 输入到哪层列哪层：以最后一个 / 切分，父目录里名字以已输入片段
/// 开头的文件夹即建议（完整路径补全）。匹配大小写不敏感（iOS 文件
/// 系统不区分大小写，同名不可能只差大小写）；输入完整文件夹名时
/// 该路径照样列出，不消失。输入以 / 结尾时列该层全部。
- (NSArray<NSString *> *)suggestionsForInput:(NSString *)raw
{
    NSString *input = [raw stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![input hasPrefix:@"/"]) return @[];
    NSString *parent;
    NSString *fragment;
    if ([input hasSuffix:@"/"]) {
        parent = [WQMCommonPathsStore normalizedInputPath:input];
        fragment = @"";
    } else {
        parent = [WQMCommonPathsStore normalizedInputPath:input.stringByDeletingLastPathComponent];
        fragment = input.lastPathComponent;
    }
    if (!parent.length) return @[];
    // 前面已输完的层级也逐层校正大小写：输入 media 时父目录校正成
    // Media 再申请权限读目录，建议显示实际大小写的路径。
    parent = [WQMCommonPathsStore caseCorrectedPath:parent] ?: parent;
    NSString *fragmentLower = fragment.lowercaseString;
    BOOL borrowed = wq_grant_acquire(parent);
    NSArray<NSString *> *names = borrowed ? [NSFileManager.defaultManager
        contentsOfDirectoryAtPath:parent error:nil] : nil;
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        if (fragmentLower.length &&
            ![name.lowercaseString hasPrefix:fragmentLower]) continue;
        NSString *candidate = [parent stringByAppendingPathComponent:name];
        BOOL isDirectory = NO;
        if (!borrowed || ![NSFileManager.defaultManager
            fileExistsAtPath:candidate isDirectory:&isDirectory])
            continue;
        if (!isDirectory) continue;
        [result addObject:[candidate stringByAppendingString:@"/"]];
        if (result.count >= 30) break;
    }
    if (borrowed) wq_grant_release(parent);
    return result;
}

#pragma mark - Table

- (WQMCommonSection)sectionKindAtIndex:(NSInteger)section
{
    return (WQMCommonSection)_sections[section].integerValue;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return _sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch ([self sectionKindAtIndex:section]) {
        case WQMCommonSectionSuggestions: return _suggestions.count;
        case WQMCommonSectionRecent: return [WQMCommonPathsStore recentPaths].count;
        case WQMCommonSectionPresets:
            return _visiblePresets.count ?: 1; // 正在检查… placeholder
    }
    return 0;
}

- (UIView *)sectionHeaderWithTitle:(NSString *)title
{
    UIView *header = WQMCardSectionHeaderView(title);
    // The shared card section header paints the old grey canvas
    // colour, which showed as a full-width grey strip on this
    // page after it flipped to white. Match the page background
    // (white, black in dark mode) instead.
    header.backgroundColor = UIColor.systemBackgroundColor;
    return header;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    switch ([self sectionKindAtIndex:section]) {
        case WQMCommonSectionSuggestions:
            return [self sectionHeaderWithTitle:WQML(@"COMMON_PATHS_SUGGESTIONS", @"建议")];
        case WQMCommonSectionRecent: {
            UIView *header = [self sectionHeaderWithTitle:WQML(@"COMMON_PATHS_RECENT", @"最近输入")];
            UIButton *clear = [UIButton buttonWithType:UIButtonTypeSystem];
            [clear setTitle:WQML(@"COMMON_PATHS_CLEAR_RECENT", @"清空") forState:UIControlStateNormal];
            clear.titleLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
            clear.tintColor = WQMTheme.accentColor;
            clear.contentEdgeInsets = UIEdgeInsetsZero;
            clear.translatesAutoresizingMaskIntoConstraints = NO;
            [clear addTarget:self action:@selector(clearRecentTapped)
                forControlEvents:UIControlEventTouchUpInside];
            [header addSubview:clear];
            // 清空 sits on the same line as 最近输入: align text
            // baselines with the header label instead of centering
            // the button in the header (its intrinsic height put
            // the text above the title's line). Trailing inset is
            // the old 16 plus one digit's width (width of "0" in
            // the button font), so it does not hug the right edge.
            UILabel *titleLabel = nil;
            for (UIView *subview in header.subviews) {
                if ([subview isKindOfClass:UILabel.class]) titleLabel = (UILabel *)subview;
            }
            CGFloat digitWidth = [@"0" sizeWithAttributes:
                @{NSFontAttributeName: clear.titleLabel.font}].width;
            NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithObject:
                [clear.trailingAnchor constraintEqualToAnchor:header.trailingAnchor
                                                      constant:-(16 + digitWidth)]];
            if (titleLabel) {
                [constraints addObject:
                    [clear.firstBaselineAnchor constraintEqualToAnchor:titleLabel.firstBaselineAnchor]];
            } else {
                [constraints addObject:
                    [clear.centerYAnchor constraintEqualToAnchor:header.centerYAnchor]];
            }
            [NSLayoutConstraint activateConstraints:constraints];
            return header;
        }
        case WQMCommonSectionPresets:
            return [self sectionHeaderWithTitle:WQML(@"COMMON_PATHS_PRESETS", @"常用位置")];
    }
    return nil;
}

- (void)clearRecentTapped
{
    [WQMCommonPathsStore clearRecentPaths];
    [self reloadSections];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMCommonPathCell *cell = [tableView dequeueReusableCellWithIdentifier:@"path"
                                                              forIndexPath:indexPath];
    switch ([self sectionKindAtIndex:indexPath.section]) {
        case WQMCommonSectionSuggestions:
            [cell configureText:_suggestions[indexPath.row] symbol:@"folder"];
            [cell setAccessorySymbol:nil];
            break;
        case WQMCommonSectionRecent:
            [cell configureText:[WQMCommonPathsStore recentPaths][indexPath.row]
                         symbol:@"clock.arrow.circlepath"];
            [cell setAccessorySymbol:@"chevron.right"];
            break;
        case WQMCommonSectionPresets: {
            if (!_visiblePresets.count) {
                [cell configureText:WQML(@"COMMON_PATHS_CHECKING", @"正在检查…")
                             symbol:@"hourglass"];
                [cell setAccessorySymbol:nil];
                break;
            }
            NSDictionary *preset = _visiblePresets[indexPath.row];
            // 我的iPhone label row in the regular font (see cell):
            // monospaced rendering left a gap that read as a space.
            [cell configureText:preset[@"display"] symbol:@"folder"
                     monospaced:[preset[@"display"] hasPrefix:@"/"]];
            [cell setAccessorySymbol:@"chevron.right"];
            break;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch ([self sectionKindAtIndex:indexPath.section]) {
        case WQMCommonSectionSuggestions: {
            _pathField.text = _suggestions[indexPath.row];
            [self pathFieldChanged];
            break;
        }
        case WQMCommonSectionRecent: {
            NSString *path = [WQMCommonPathsStore recentPaths][indexPath.row];
            _pathField.text = path;
            [self openInputPath:path recordRecent:YES];
            break;
        }
        case WQMCommonSectionPresets: {
            if (!_visiblePresets.count) break; // 正在检查… placeholder
            NSDictionary *preset = _visiblePresets[indexPath.row];
            // Push at once, no synchronous existence precheck: granting
            // access waits on the serial query lock behind a home scan,
            // which froze the tap. An unreadable directory shows its own
            // "无法读取这个目录" state in the browser.
            [self openDirectory:preset[@"path"] title:preset[@"name"] highlightFileName:nil];
            break;
        }
    }
}

#pragma mark - Swipe actions

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([self sectionKindAtIndex:indexPath.section] != WQMCommonSectionRecent) return nil;
    NSString *path = [WQMCommonPathsStore recentPaths][indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:nil
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        [WQMCommonPathsStore removeRecentPath:path];
        // Take the row out with the system delete animation; only when
        // it was the last recent path does its whole section go, and
        // that reloads as before.
        if ([WQMCommonPathsStore recentPaths].count) {
            void (^update)(void) = ^{
                [weakSelf.tableView deleteRowsAtIndexPaths:@[indexPath]
                                          withRowAnimation:UITableViewRowAnimationFade];
            };
            if (WQMTheme.shouldReduceMotion) {
                [UIView performWithoutAnimation:^{
                    [weakSelf.tableView performBatchUpdates:update completion:nil];
                }];
            } else {
                [weakSelf.tableView performBatchUpdates:update completion:nil];
            }
        } else {
            [weakSelf reloadSections];
        }
        completion(YES);
    }];
    delete.image = [UIImage systemImageNamed:@"trash"];
    return [UISwipeActionsConfiguration configurationWithActions:@[delete]];
}

@end
