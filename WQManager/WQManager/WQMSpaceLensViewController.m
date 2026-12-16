//
//  WQMSpaceLensViewController.m
//  WQManager
//

#import "WQMSpaceLensViewController.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQAccess.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQMPathBarView.h"
#import "WQMSafetyPolicy.h"
#import "WQMOperationStore.h"
#import "WQMDataRefresh.h"
#import "WQMTrashStore.h"
#import "WQMSafeTrashMover.h"
#import "WQMContainerAccess.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMAppClosedPrompt.h"
#import "WQMFilePreviewViewController.h"
#import "WQMFileOperations.h"
#import "WQMFileAccessMark.h"
#import "WQMFileExport.h"
#import "WQMExtraTools.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface WQMSpaceLensViewController () <UITableViewDataSource, UITableViewDelegate,
                                              UIGestureRecognizerDelegate, UISearchBarDelegate,
                                              UIDocumentPickerDelegate>
- (BOOL)writeRefusedForPath:(NSString *)path;
- (void)stagePaths:(NSArray<NSString *> *)paths move:(BOOL)move;
- (UIMenu *)pasteMenu;
- (void)updateTopBar;
- (void)clearSearch;
- (void)runSearch;
- (NSString *)pathForChild:(NSDictionary<NSString *, id> *)child;
- (void)promptRenamePath:(NSString *)path name:(NSString *)name;
@end


/// Glyph rules for list rows: the same symbol and colour per kind of item.
static NSString *WQMFileSymbolName(NSString *name, BOOL directory)
{
    if (directory) return @"folder.fill";
    NSString *extension = name.pathExtension.lowercaseString;
    if ([@[@"db", @"sqlite", @"sqlite3", @"realm"] containsObject:extension]) return @"cylinder.split.1x2.fill";
    if ([@[@"mp4", @"mov", @"m4v", @"avi", @"mkv"] containsObject:extension]) return @"film.fill";
    if ([@[@"jpg", @"jpeg", @"png", @"heic", @"gif", @"webp"] containsObject:extension]) return @"photo.fill";
    if ([@[@"mp3", @"m4a", @"wav", @"aac"] containsObject:extension]) return @"waveform";
    if ([@[@"zip", @"tar", @"gz", @"rar", @"7z", @"wqbackup"] containsObject:extension]) return @"archivebox.fill";
    if ([@[@"app", @"appex"] containsObject:extension]) return @"square.stack.3d.up.fill";
    return @"doc.text.fill";
}

static UIColor *WQMFileTint(NSString *name, BOOL directory)
{
    if (directory) return [UIColor colorWithRed:0.16 green:0.62 blue:1.00 alpha:1.0];
    NSString *extension = name.pathExtension.lowercaseString;
    if ([@[@"db", @"sqlite", @"sqlite3", @"realm"] containsObject:extension])
        return [UIColor colorWithRed:1.00 green:0.62 blue:0.26 alpha:1.0];
    if ([@[@"mp4", @"mov", @"m4v", @"avi", @"mkv"] containsObject:extension])
        return [UIColor colorWithRed:1.00 green:0.47 blue:0.62 alpha:1.0];
    if ([@[@"jpg", @"jpeg", @"png", @"heic", @"gif", @"webp"] containsObject:extension])
        return [UIColor colorWithRed:0.16 green:0.68 blue:0.38 alpha:1.0];
    if ([@[@"mp3", @"m4a", @"wav", @"aac"] containsObject:extension])
        return [UIColor colorWithRed:0.25 green:0.55 blue:0.95 alpha:1.0];
    if ([@[@"zip", @"tar", @"gz", @"rar", @"7z", @"wqbackup"] containsObject:extension])
        return [UIColor colorWithRed:0.85 green:0.62 blue:0.16 alpha:1.0];
    if ([@[@"app", @"appex"] containsObject:extension])
        return [UIColor colorWithRed:0.38 green:0.52 blue:0.95 alpha:1.0];
    // Not near-white: on the white card that read as no icon at all.
    return [UIColor colorWithRed:0.42 green:0.47 blue:0.56 alpha:1.0];
}

@interface WQMLensCell : UITableViewCell
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIImageView *chevronView;
@property (nonatomic, strong) UIImageView *lockView;
@property (nonatomic, strong) UIImageView *checkView;
@property (nonatomic) BOOL showsDisclosure;
- (void)configureTitle:(NSString *)title subtitle:(NSString *)subtitle
             directory:(BOOL)directory noAccess:(BOOL)noAccess;
- (void)setPicking:(BOOL)picking picked:(BOOL)picked;
@end

@implementation WQMLensCell {
    NSLayoutConstraint *_lockWidth;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _card = [UIView new];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    _card.backgroundColor = [WQMTheme.surfaceColor colorWithAlphaComponent:0.75];
    _card.layer.cornerRadius = 16;
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    [self.contentView addSubview:_card];

    _iconView = [UIImageView new];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _iconView.tintColor = WQMTheme.textSecondaryColor;
    [_card addSubview:_iconView];

    _titleLabel = [UILabel new];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _titleLabel.textColor = WQMTheme.textPrimaryColor;
    // A long name wraps in full instead of truncating; the row grows with it.
    _titleLabel.numberOfLines = 0;
    _titleLabel.lineBreakMode = NSLineBreakByCharWrapping;
    [_card addSubview:_titleLabel];

    _subtitleLabel = [UILabel new];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = WQMTheme.textSecondaryColor;
    _subtitleLabel.numberOfLines = 0;
    _subtitleLabel.lineBreakMode = NSLineBreakByCharWrapping;
    [_card addSubview:_subtitleLabel];

    _chevronView = [UIImageView new];
    _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
    _chevronView.image = [UIImage systemImageNamed:@"chevron.right"];
    _chevronView.contentMode = UIViewContentModeScaleAspectFit;
    _chevronView.tintColor = WQMTheme.separatorColor;
    [_card addSubview:_chevronView];

    _lockView = [UIImageView new];
    _lockView.translatesAutoresizingMaskIntoConstraints = NO;
    _lockView.contentMode = UIViewContentModeScaleAspectFit;
    _lockView.image = WQMNoAccessLockImage();
    _lockView.tintColor = WQMTheme.textSecondaryColor;
    _lockView.hidden = YES;
    [_card addSubview:_lockView];

    _checkView = [UIImageView new];
    _checkView.translatesAutoresizingMaskIntoConstraints = NO;
    _checkView.contentMode = UIViewContentModeScaleAspectFit;
    _checkView.image = [UIImage systemImageNamed:@"circle"];
    _checkView.tintColor = WQMTheme.textSecondaryColor;
    _checkView.hidden = YES;
    [_card addSubview:_checkView];

    [NSLayoutConstraint activateConstraints:@[
        [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:3],
        [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-3],
        [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],

        [_iconView.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:16],
        [_iconView.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:22],
        [_iconView.heightAnchor constraintEqualToConstant:22],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
        [_titleLabel.topAnchor constraintEqualToAnchor:_card.topAnchor constant:12],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_lockView.leadingAnchor constant:-8],

        [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
        [_subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_lockView.leadingAnchor constant:-8],
        [_subtitleLabel.bottomAnchor constraintLessThanOrEqualToAnchor:_card.bottomAnchor constant:-12],
        [_card.heightAnchor constraintGreaterThanOrEqualToConstant:68],

        [_lockView.trailingAnchor constraintEqualToAnchor:_chevronView.leadingAnchor constant:-6],
        [_lockView.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        (_lockWidth = [_lockView.widthAnchor constraintEqualToConstant:0]),
        [_lockView.heightAnchor constraintEqualToConstant:14],

        [_chevronView.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-14],
        [_chevronView.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        [_chevronView.widthAnchor constraintEqualToConstant:12],
        [_chevronView.heightAnchor constraintEqualToConstant:20],

        [_checkView.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-14],
        [_checkView.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        [_checkView.widthAnchor constraintEqualToConstant:22],
        [_checkView.heightAnchor constraintEqualToConstant:22],
    ]];
    return self;
}

- (void)configureTitle:(NSString *)title subtitle:(NSString *)subtitle
             directory:(BOOL)directory noAccess:(BOOL)noAccess
{
    self.titleLabel.text = title;
    self.subtitleLabel.text = WQMSubtitleWithNoAccess(subtitle, noAccess);
    // No access: greyed, with the lock; a reused cell gets its colours back.
    self.titleLabel.textColor = noAccess ? WQMTheme.textSecondaryColor : WQMTheme.textPrimaryColor;
    self.lockView.hidden = !noAccess;
    _lockWidth.constant = noAccess ? 14 : 0;
    self.iconView.image = [UIImage systemImageNamed:WQMFileSymbolName(title, directory)];
    self.iconView.tintColor = noAccess ? WQMTheme.textSecondaryColor
        : WQMFileTint(title, directory);
    self.showsDisclosure = directory;
    self.chevronView.hidden = !directory;
    self.checkView.hidden = YES;
}

- (void)setPicking:(BOOL)picking picked:(BOOL)picked
{
    self.checkView.hidden = !picking;
    self.chevronView.hidden = picking || !self.showsDisclosure;
    self.checkView.image = [UIImage systemImageNamed:picked ? @"checkmark.circle.fill" : @"circle"];
    self.checkView.tintColor = picked ? WQMTheme.accentColor : WQMTheme.textSecondaryColor;
}

@end

@implementation WQMSpaceLensViewController {
    WQMAppModel *_app;
    NSString *_standaloneTitle;
    /// The folder this page was opened at (initWithPath): the trash
    /// container root. Deriving it from the breadcrumb hid the wrong
    /// level for paths outside the fixed container prefixes (the Debug
    /// fixtures under tmp derived @"/", and nothing could leave).
    NSString *_standaloneRootPath;
    UITableView *_tableView;
    WQMPathBarView *_pathBar;
    NSMutableArray<NSNumber *> *_crumbLevels;
    UIButton *_importButton;
    UILabel *_summaryLabel;
    UILabel *_footnoteLabel;
    UIButton *_backButton;
    // The top bar: one compact capsule holding, in order, paste (only while
    // something is staged), select, search, new folder and refresh.
    UIView *_topBarCapsule;
    UIButton *_pasteButton;
    UIButton *_selectButton;
    UIButton *_searchButton;
    UIButton *_newFolderButton;
    UISearchBar *_searchBar;
    NSString *_searchQuery;
    /// Recursive search of the current folder: matches from every level
    /// below it, each row carrying its absolute and relative path.
    NSArray<NSDictionary<NSString *, id> *> *_searchResults;
    BOOL _searching;
    BOOL _searchTruncated;
    BOOL _searchPartial;
    NSUInteger _searchGeneration;
    WQScanCancellation *_searchCancellation;
    dispatch_queue_t _searchQueue;
    NSMutableDictionary<NSString *, NSSet<NSString *> *> *_noAccessCache;
    WQScanCancellation *_cancellation;
    dispatch_queue_t _scanQueue;
    NSMutableArray<NSString *> *_titles;
    NSMutableArray<NSString *> *_paths;
    /// Leading breadcrumb levels hidden on the go-to-path page: the fixed
    /// container prefix nobody can open, so the crumbs start at the
    /// container UUID. The levels stay in _paths (copy path, jumping and
    /// the current folder are unchanged); only the display skips them.
    NSUInteger _hiddenCrumbCount;
    /// Root label shown instead of the hidden prefix (App共享容器 /
    /// 系统共享容器), or nil.
    NSString *_crumbRootLabel;
    NSMutableDictionary<NSString *, NSArray<NSDictionary<NSString *, id> *> *> *_cache;
    NSArray<NSDictionary<NSString *, id> *> *_children;
    BOOL _lensDebugFinished;
    BOOL _loading;
    UIView *_actionBar;
    UILabel *_actionLabel;
    UIButton *_copyButton;
    UIButton *_cutButton;
    UIButton *_exportButton;
    UIButton *_deleteButton;
    NSMutableIndexSet *_picked;
    BOOL _picking;
    BOOL _needsDataRefresh;
    BOOL _browsingCache;
    BOOL _readOnly;
    NSArray<NSString *> *_displayPrefixSegments;
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _app = app;
        _titles = [NSMutableArray new];
        _paths = [NSMutableArray new];
        _cache = [NSMutableDictionary new];
        _noAccessCache = [NSMutableDictionary new];
        _scanQueue = dispatch_queue_create("com.wqmanager.spacelens", DISPATCH_QUEUE_SERIAL);
        _searchQueue = dispatch_queue_create("com.wqmanager.spacelens.search", DISPATCH_QUEUE_SERIAL);
        if (app.containerPath.length) {
            // The breadcrumb root is the app itself, named and bold:
            // "LCSign / Documents", not a generic container label.
            [_titles addObject:app.displayName.length ? app.displayName
                : (app.bundleIdentifier.length ? app.bundleIdentifier
                                               : app.containerPath.lastPathComponent)];
            [_paths addObject:app.containerPath];
        }
    }
    return self;
}

- (instancetype)initWithApp:(WQMAppModel *)app relativePath:(NSString *)relativePath
{
    self = [self initWithApp:app];
    if (self && relativePath.length && !relativePath.isAbsolutePath) {
        NSString *current = app.containerPath;
        for (NSString *component in [relativePath componentsSeparatedByString:@"/"]) {
            if (!component.length || [component isEqualToString:@"."] || [component isEqualToString:@".."]) break;
            current = [current stringByAppendingPathComponent:component];
            [_paths addObject:current]; [_titles addObject:component];
        }
    }
    return self;
}

- (instancetype)initWithCacheForApp:(WQMAppModel *)app
{
    self = [self initWithApp:app];
    if (self) {
        _browsingCache = YES;
        // 缓存是这个入口的起点，返回一次就离开页面，不必先退两层目录。
        [_paths removeAllObjects];
        [_titles removeAllObjects];
        if (app.containerPath.length) {
            [_paths addObject:[app.containerPath stringByAppendingPathComponent:@"Library/Caches"]];
            [_titles addObject:@"Library/Caches"];
        }
    }
    return self;
}

- (instancetype)initWithPath:(NSString *)path title:(NSString *)title
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _standaloneTitle = title.length ? title : path.lastPathComponent;
        _standaloneRootPath = [path copy];
        _titles = [NSMutableArray new];
        _paths = [NSMutableArray new];
        _cache = [NSMutableDictionary new];
        _noAccessCache = [NSMutableDictionary new];
        _scanQueue = dispatch_queue_create("com.wqmanager.spacelens", DISPATCH_QUEUE_SERIAL);
        _searchQueue = dispatch_queue_create("com.wqmanager.spacelens.search", DISPATCH_QUEUE_SERIAL);
        // One breadcrumb segment per real path component, so tapping a
        // segment jumps there and a long path wraps instead of truncating.
        NSString *current = @"";
        for (NSString *component in path.pathComponents) {
            if ([component isEqualToString:@"/"]) {
                current = @"/";
                [_titles addObject:@"/"];
            } else {
                current = [current stringByAppendingPathComponent:component];
                [_titles addObject:component];
            }
            [_paths addObject:current];
        }
        if (!_paths.count) {
            [_titles addObject:_standaloneTitle ?: @"/"];
            [_paths addObject:path.length ? path : @"/"];
        }
        // Hide the fixed container prefix (/private/var/mobile/Containers/
        // Data/Application/ and its siblings): those levels cannot be
        // opened anyway, so the breadcrumb starts at the container UUID.
        for (NSString *prefix in @[@"/private/var/mobile/Containers/Data/Application/",
                                   @"/var/mobile/Containers/Data/Application/",
                                   @"/private/var/mobile/Containers/Shared/AppGroup/",
                                   @"/var/mobile/Containers/Shared/AppGroup/",
                                   @"/private/var/containers/Bundle/Application/",
                                   @"/var/containers/Bundle/Application/",
                                   @"/private/var/containers/Shared/SystemGroup/",
                                   @"/var/containers/Shared/SystemGroup/"]) {
            if ([path hasPrefix:prefix] && path.length > prefix.length) {
                // pathComponents counts the trailing slash as a component,
                // so the prefix itself is one less; counting it hid the
                // first shown level too and left the row empty.
                _hiddenCrumbCount = prefix.pathComponents.count - 1;
                break;
            }
        }
        // Inside a shared container the breadcrumb starts with the area
        // name (App共享容器 / 系统共享容器) instead of the full prefix,
        // like an app's files start with the app name (Tina 2026-12-15).
        for (NSString *area in @[@"/private/var/mobile/Containers/Shared/AppGroup/",
                                 @"/var/mobile/Containers/Shared/AppGroup/"]) {
            if ([path hasPrefix:area]) _crumbRootLabel = WQML(@"APP_TOOL_SHARED_DATA", @"App共享容器");
        }
        for (NSString *area in @[@"/private/var/containers/Shared/SystemGroup/",
                                 @"/var/containers/Shared/SystemGroup/"]) {
            if ([path hasPrefix:area]) _crumbRootLabel = WQML(@"SYSTEM_GROUP", @"系统共享容器");
        }
        if (_hiddenCrumbCount >= _titles.count)
            _hiddenCrumbCount = _titles.count ? _titles.count - 1 : 0;
    }
    return self;
}

- (instancetype)initWithReadOnlyPath:(NSString *)path
                               title:(NSString *)title
             displayPrefixSegments:(NSArray<NSString *> *)segments
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _readOnly = YES;
        _displayPrefixSegments = [segments copy];
        _standaloneTitle = title.length ? title : path.lastPathComponent;
        _standaloneRootPath = [path copy];
        _titles = [NSMutableArray arrayWithObject:path.lastPathComponent ?: @""];
        _paths = [NSMutableArray arrayWithObject:path ?: @"/"];
        _cache = [NSMutableDictionary new];
        _noAccessCache = [NSMutableDictionary new];
        _scanQueue = dispatch_queue_create("com.wqmanager.spacelens", DISPATCH_QUEUE_SERIAL);
        _searchQueue = dispatch_queue_create("com.wqmanager.spacelens.search", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    // A custom left bar item hides the system back button, which also switches the
    // edge-swipe gesture off; re-enable it so the map still swipes back.
    [self updateEdgeNavigation];
    [self updateTopBar];
    [_tableView reloadData];
    [self refreshChangedDataIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    // Swiped or tapped back: stop measuring now. The measuring block holds this
    // controller, so waiting for dealloc would let it run on for up to its budget.
    if (self.isMovingFromParentViewController || self.isBeingDismissed ||
        self.navigationController.isBeingDismissed) {
        [_cancellation cancel];
        [_searchCancellation cancel];
    }
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_cancellation cancel];
    [_searchCancellation cancel];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record] : [WQMDataRefreshPlan planForRecord:nil];
    if (!_app || ![plan affectsAppWithBundleIdentifier:_app.bundleIdentifier]) return;
    _needsDataRefresh = YES;
    // 正在读的旧结果也要丢弃；页面隐藏时保留标记，回来后再读。
    [_cancellation cancel];
    [_cache removeAllObjects];
    [_noAccessCache removeAllObjects];
    if (self.navigationController.topViewController == self && !self.presentedViewController) {
        [self refreshChangedDataIfNeeded];
    }
}

- (void)refreshChangedDataIfNeeded
{
    if (!_needsDataRefresh || !self.viewIfLoaded.window) return;
    _needsDataRefresh = NO;
    [_cache removeAllObjects];
    [_noAccessCache removeAllObjects];
    if (_picking) [self setPicking:NO];
    [self reloadCurrentLevel];
    if (_searchQuery.length) [self runSearch];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer
{
    if (gestureRecognizer == self.navigationController.interactivePopGestureRecognizer) {
        // The edge swipe leaves this page for the previous one, however
        // deep the folder stack inside it is; stepping up one folder is
        // the breadcrumb chevron's job.
        return self.navigationController.viewControllers.count > 1;
    }
    return YES;
}

/// One compact capsule for the whole top bar, in the order: paste (only
/// while something is staged), select, search, new folder, refresh.
- (void)buildTopBar
{
    UIButton *(^iconButton)(NSString *, NSString *, NSString *, SEL) =
        ^UIButton *(NSString *symbol, NSString *label, NSString *identifier, SEL action) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
        button.tintColor = WQMTheme.textPrimaryColor;
        button.accessibilityLabel = label;
        button.accessibilityIdentifier = identifier;
        [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
        [button.widthAnchor constraintEqualToConstant:32].active = YES;
        [button.heightAnchor constraintEqualToConstant:40].active = YES;
        return button;
    };
    // Tap pastes; a long press offers paste and clearing the staged items.
    _pasteButton = iconButton(@"doc.on.clipboard", WQML(@"BROWSER_PASTE", @"粘贴"),
                              @"space.lens.paste", @selector(pasteStaged));
    _pasteButton.showsMenuAsPrimaryAction = NO;
    _selectButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _selectButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_selectButton setImage:[UIImage systemImageNamed:@"checkmark.circle"]
                   forState:UIControlStateNormal];
    _selectButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _selectButton.tintColor = WQMTheme.textPrimaryColor;
    _selectButton.accessibilityLabel = WQML(@"LENS_SELECT", @"选择");
    _selectButton.accessibilityIdentifier = @"space.lens.select";
    [_selectButton addTarget:self action:@selector(togglePicking:)
            forControlEvents:UIControlEventTouchUpInside];
    [_selectButton.heightAnchor constraintEqualToConstant:40].active = YES;
    [_selectButton.widthAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
    _searchButton = iconButton(@"magnifyingglass", WQML(@"LENS_SEARCH", @"搜索"),
                               @"space.lens.search", @selector(searchTapped:));
    // One tap, straight to naming the new folder; no menu in between.
    _newFolderButton = iconButton(@"folder.badge.plus", WQML(@"BROWSER_NEW_FOLDER", @"新建文件夹"),
                                  @"space.lens.newFolder", @selector(newFolderTapped:));
    _importButton = iconButton(@"plus", WQML(@"BROWSER_IMPORT", @"导入文件"),
                               @"space.lens.import", @selector(importTapped:));

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _pasteButton, _selectButton, _searchButton, _newFolderButton, _importButton]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    // Sort and bubble buttons are gone; the remaining buttons breathe.
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    _topBarCapsule = [UIView new];
    // The bar sizes this custom view from its constraints; leaving the
    // autoresizing mask on adds a second, zero-frame set of constraints
    // fighting the stack inside it.
    _topBarCapsule.translatesAutoresizingMaskIntoConstraints = NO;
    // No background of its own: the navigation bar's glass capsule behind
    // the custom view is the one and only background.
    _topBarCapsule.backgroundColor = UIColor.clearColor;
    [_topBarCapsule addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:_topBarCapsule.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:_topBarCapsule.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:_topBarCapsule.leadingAnchor constant:10],
        [stack.trailingAnchor constraintEqualToAnchor:_topBarCapsule.trailingAnchor constant:-10],
        [_topBarCapsule.heightAnchor constraintEqualToConstant:40],
    ]];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithCustomView:_topBarCapsule];
}

/// Shows or hides each capsule button for the current state. While picking,
/// only 完成 stays: searching mid-selection would silently change what the
/// picked indexes mean.
- (void)updateTopBar
{
    if (!_topBarCapsule) return;
    _pasteButton.hidden = _readOnly || _picking || !WQMFilePasteboard.shared.hasItems;
    _pasteButton.menu = [self pasteMenu];
    _searchButton.hidden = _picking;
    _newFolderButton.hidden = _readOnly || _picking;
    _newFolderButton.enabled = ![self writeRefusedForPath:[self currentPath]];
    _importButton.hidden = _readOnly || _picking;
    _importButton.enabled = ![self writeRefusedForPath:[self currentPath]];
    [self updateFavoriteButton];
}

- (void)newFolderTapped:(id)sender
{
    if ([self writeRefusedForPath:[self currentPath]]) {
        [self presentMessage:WQML(@"BROWSER_NEW_FOLDER_FAILED", @"新建文件夹失败")
                        body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
        return;
    }
    [self promptNewFolder];
}

#pragma mark - Search this folder and below

- (void)searchTapped:(id)sender
{
    BOOL opening = _searchBar.hidden;
    _searchBar.hidden = !opening;
    if (opening) {
        [_searchBar becomeFirstResponder];
    } else {
        [self clearSearch];
    }
}

- (void)clearSearch
{
    _searchQuery = nil;
    _searchResults = nil;
    _searching = NO;
    _searchTruncated = NO;
    _searchPartial = NO;
    _searchGeneration++;
    [_searchCancellation cancel];
    _searchBar.text = nil;
    _searchBar.hidden = YES;
    [_searchBar resignFirstResponder];
    [_tableView reloadData];
    [self updateSummary];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    _searchQuery = searchText;
    if (!searchText.length) {
        _searchResults = nil;
        _searching = NO;
        _searchTruncated = NO;
        _searchPartial = NO;
        _searchGeneration++;
        [_searchCancellation cancel];
        [_tableView reloadData];
        [self updateSummary];
        return;
    }
    [self runSearch];
}

/// Recursive name search under the current folder, off the main thread:
/// the walk itself is the expensive part in a big container, so it runs
/// on its own serial queue, debounced, with the previous walk cancelled
/// whenever the query or the folder changes. Matches are files and
/// folders whose own name contains the query; links and special files
/// are skipped and never followed, as in the file finder. Bounded like
/// the file catalog (100,000 entries, 64 levels); at most 1,000 rows
/// are shown and the footnote says when more matched or the walk was
/// cut short. Each row carries its absolute path, its path relative to
/// the searched folder, and its no-access verdict judged while the
/// folder's grant is borrowed, so taps and long presses act on the
/// item itself wherever below the current folder it lives.
- (void)runSearch
{
    NSString *query = [_searchQuery copy];
    NSString *root = [[self currentPath] copy];
    if (!query.length || !root.length) return;
    NSUInteger generation = ++_searchGeneration;
    [_searchCancellation cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _searchCancellation = token;
    _searching = YES;
    [self updateSummary];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_searchGeneration) return;
        dispatch_async(self->_searchQueue, ^{
            NSMutableArray<NSDictionary<NSString *, id> *> *matches = [NSMutableArray new];
            NSUInteger totalMatches = 0;
            NSUInteger visited = 0;
            BOOL partial = NO;
            BOOL borrowed = wq_grant_acquire(root);
            // Iterative walk: relative directory paths still to visit.
            NSMutableArray<NSString *> *pending = [NSMutableArray arrayWithObject:@""];
            while (pending.count && !token.isCancelled) {
                NSString *relativeDir = pending.lastObject;
                [pending removeLastObject];
                NSString *dir = relativeDir.length
                    ? [root stringByAppendingPathComponent:relativeDir] : root;
                NSArray<NSString *> *names = wq_list(dir, NULL);
                if (!names) { partial = YES; continue; }
                for (NSString *name in names) {
                    if (token.isCancelled) break;
                    if (++visited > 100000) { partial = YES; break; }
                    NSString *relative = relativeDir.length
                        ? [relativeDir stringByAppendingPathComponent:name] : name;
                    NSString *path = [root stringByAppendingPathComponent:relative];
                    struct stat st;
                    if (!wq_stat(path, &st)) continue;
                    BOOL directory = S_ISDIR(st.st_mode);
                    if (!directory && !S_ISREG(st.st_mode)) continue;
                    if (directory && relative.pathComponents.count < 64) {
                        [pending addObject:relative];
                    } else if (directory) {
                        partial = YES;
                    }
                    if ([name rangeOfString:query
                                    options:NSCaseInsensitiveSearch |
                                            NSDiacriticInsensitiveSearch].location == NSNotFound) {
                        continue;
                    }
                    totalMatches++;
                    if (matches.count >= 5000) continue;
                    [matches addObject:@{
                        WQChildNameKey: name,
                        WQChildPathKey: path,
                        WQChildIsDirectoryKey: @(directory),
                        WQChildBytesKey: @(directory ? 0 : (unsigned long long)st.st_size),
                        @"WQMRelativePath": relative,
                        @"WQMNoAccess": @(borrowed && WQMPathHasNoAccess(path, directory)),
                    }];
                }
                if (visited > 100000) break;
            }
            if (borrowed) wq_grant_release(root);
            BOOL bySize = self->_readOnly;
            [matches sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                if (bySize) {
                    unsigned long long aBytes = [a[WQChildBytesKey] unsignedLongLongValue];
                    unsigned long long bBytes = [b[WQChildBytesKey] unsignedLongLongValue];
                    if (aBytes != bBytes) return aBytes > bBytes ? NSOrderedAscending : NSOrderedDescending;
                } else {
                    BOOL aDir = [a[WQChildIsDirectoryKey] boolValue];
                    BOOL bDir = [b[WQChildIsDirectoryKey] boolValue];
                    if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
                }
                NSComparisonResult byName =
                    [a[WQChildNameKey] localizedStandardCompare:b[WQChildNameKey]];
                if (byName != NSOrderedSame) return byName;
                return [a[@"WQMRelativePath"] localizedStandardCompare:b[@"WQMRelativePath"]];
            }];
            BOOL truncated = totalMatches > 1000;
            NSArray<NSDictionary<NSString *, id> *> *rows = matches.count > 1000
                ? [matches subarrayWithRange:NSMakeRange(0, 1000)] : matches;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_searchGeneration || token.isCancelled) return;
                self->_searching = NO;
                self->_searchResults = rows;
                self->_searchTruncated = truncated;
                self->_searchPartial = partial;
                [self->_tableView reloadData];
                [self updateSummary];
            });
        });
    });
}

/// The item itself, wherever it lives: a search row carries its absolute
/// path, a plain child sits directly in the current folder.
- (NSString *)pathForChild:(NSDictionary<NSString *, id> *)child
{
    NSString *path = child[WQChildPathKey];
    if (path.length) return path;
    return [[self currentPath] stringByAppendingPathComponent:child[WQChildNameKey] ?: @""];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [searchBar resignFirstResponder];
}

/// The line under the breadcrumb: everything in this folder, or what the
/// search left of it. An empty search says so in the footnote.
- (void)updateSummary
{
    if (!_summaryLabel) return;
    if (_searchQuery.length) {
        NSArray<NSDictionary<NSString *, id> *> *rows = [self rows];
        unsigned long long total = 0;
        for (NSDictionary *child in rows) total += [child[WQChildBytesKey] unsignedLongLongValue];
        _summaryLabel.text = _searching && !rows.count
            ? WQML(@"LENS_SEARCHING", @"正在搜索…")
            : [NSString stringWithFormat:WQML(@"LENS_SUMMARY", @"%lu 项 · %@"),
               (unsigned long)rows.count, WQMFormatBytes(total)];
        NSString *footnote = nil;
        if (!_searching && _searchTruncated) {
            footnote = WQML(@"LENS_SEARCH_TRUNCATED", @"结果较多，只显示前 1000 项");
        } else if (!_searching && _searchPartial) {
            footnote = WQML(@"LENS_PARTIAL", @"测量被截断，显示的是部分数据。");
        } else if (!_searching && !rows.count) {
            footnote = WQML(@"LENS_SEARCH_EMPTY", @"没有匹配的文件或文件夹");
        }
        _footnoteLabel.hidden = !footnote.length;
        if (footnote.length) _footnoteLabel.text = footnote;
        return;
    }
    unsigned long long total = 0;
    for (NSDictionary *child in _children) total += [child[WQChildBytesKey] unsignedLongLongValue];
    _summaryLabel.text = _children.count
        ? [NSString stringWithFormat:WQML(@"LENS_SUMMARY", @"%lu 项 · %@"),
           (unsigned long)_children.count, WQMFormatBytes(total)]
        : @"";
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(operationStoreDidChange:)
        name:WQMOperationStoreDidChangeNotification object:nil];
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.view.accessibilityIdentifier = @"space.lens.screen";
    // No large title: the app name lives bold at the head of the
    // breadcrumb below, and the top-left corner is a plain back chevron
    // that leaves this page. The breadcrumb's own chevron steps up one
    // folder at a time.
    self.navigationItem.title = nil;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [WQMTheme configureNavigationBar:self.navigationController.navigationBar];

    [self buildTopBar];
    _picked = [NSMutableIndexSet new];
    self.navigationItem.hidesBackButton = YES;
    UIBarButtonItem *backItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"chevron.left"]
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(dismissSelf)];
    backItem.accessibilityLabel = WQML(@"LENS_BACK", @"返回");
    backItem.accessibilityIdentifier = @"space.lens.back";
    self.navigationItem.leftBarButtonItem = backItem;

    // One scrolling path row: segments on a single line, scrolled to the
    // last one, copy and favorite fixed at the right (Tina 2026-12-15).
    _pathBar = [WQMPathBarView new];
    _crumbLevels = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    _pathBar.segmentHandler = ^(NSInteger index) { [weakSelf crumbDisplayIndexTapped:index]; };
    _pathBar.copyHandler = ^{ [weakSelf copyCurrentPath]; };
    _pathBar.favoriteHandler = ^{ [weakSelf favoriteCurrentPath]; };
    [_pathBar setCopyAccessibilityIdentifier:@"space.lens.copyPath"
             favoriteAccessibilityIdentifier:@"space.lens.favorite"
                     locationSegmentIndex:-1];

    _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    _backButton.tintColor = WQMTheme.textSecondaryColor;
    [_backButton addTarget:self action:@selector(goUp:) forControlEvents:UIControlEventTouchUpInside];
    _backButton.accessibilityLabel = WQML(@"LENS_UP", @"上一级");
    [_backButton.widthAnchor constraintEqualToConstant:28].active = YES;

    UIStackView *crumbs = [[UIStackView alloc]
        initWithArrangedSubviews:@[_backButton, _pathBar]];
    crumbs.axis = UILayoutConstraintAxisHorizontal;
    crumbs.alignment = UIStackViewAlignmentCenter;
    crumbs.spacing = 6;

    _summaryLabel = [UILabel new];
    _summaryLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _summaryLabel.textColor = WQMTheme.textSecondaryColor;

    _footnoteLabel = [UILabel new];
    _footnoteLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
    _footnoteLabel.textColor = WQMTheme.textSecondaryColor;
    _footnoteLabel.numberOfLines = 2;
    _footnoteLabel.textAlignment = NSTextAlignmentCenter;
    _footnoteLabel.hidden = YES;
    _footnoteLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.contentInset = UIEdgeInsetsMake(12, 0, 12, 0);
    _tableView.backgroundColor = UIColor.clearColor;
    _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.accessibilityIdentifier = @"space.lens.table";
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _tableView.rowHeight = UITableViewAutomaticDimension;
    // 预估行高等于实际行高 74（卡片最小高 68 + 上下各 3）。
    _tableView.estimatedRowHeight = 74;
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [_tableView registerClass:[WQMLensCell class] forCellReuseIdentifier:@"cell"];
    UIRefreshControl *pull = [UIRefreshControl new];
    [pull addTarget:self action:@selector(refreshPulled:) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = pull;

    _actionBar = [UIView new];
    _actionBar.translatesAutoresizingMaskIntoConstraints = NO;
    _actionBar.backgroundColor = WQMTheme.raisedSurfaceColor;
    _actionBar.layer.cornerRadius = 18;
    _actionBar.layer.cornerCurve = kCACornerCurveContinuous;
    _actionBar.hidden = YES;

    _actionLabel = [UILabel new];
    _actionLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _actionLabel.textColor = WQMTheme.textSecondaryColor;

    _copyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_copyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    _copyButton.accessibilityLabel = WQML(@"BROWSER_COPY", @"复制");
    _copyButton.accessibilityIdentifier = @"space.lens.copy";
    [_copyButton addTarget:self action:@selector(copyPicked) forControlEvents:UIControlEventTouchUpInside];

    _cutButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_cutButton setImage:[UIImage systemImageNamed:@"scissors"] forState:UIControlStateNormal];
    _cutButton.accessibilityLabel = WQML(@"BROWSER_CUT", @"剪切");
    _cutButton.accessibilityIdentifier = @"space.lens.cut";
    [_cutButton addTarget:self action:@selector(cutPicked) forControlEvents:UIControlEventTouchUpInside];

    _exportButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_exportButton setImage:[UIImage systemImageNamed:@"square.and.arrow.up"] forState:UIControlStateNormal];
    _exportButton.accessibilityLabel = WQML(@"LENS_EXPORT", @"导出");
    [_exportButton addTarget:self action:@selector(exportPicked) forControlEvents:UIControlEventTouchUpInside];

    _deleteButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_deleteButton setImage:[UIImage systemImageNamed:@"trash"] forState:UIControlStateNormal];
    _deleteButton.tintColor = WQMTheme.dangerColor;
    _deleteButton.accessibilityLabel = WQML(@"LENS_DELETE", @"删除");
    [_deleteButton addTarget:self action:@selector(deletePicked) forControlEvents:UIControlEventTouchUpInside];

    _copyButton.enabled = NO;
    _cutButton.enabled = NO;
    _exportButton.enabled = NO;
    _deleteButton.enabled = NO;

    _searchBar = [UISearchBar new];
    _searchBar.delegate = self;
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.placeholder = WQML(@"LENS_SEARCH_PLACEHOLDER", @"搜索当前文件夹及子文件夹");
    _searchBar.returnKeyType = UIReturnKeySearch;
    _searchBar.hidden = YES;
    _searchBar.accessibilityIdentifier = @"space.lens.searchField";

    // The summary line starts under the breadcrumb text, not under the
    // back chevron: indent it by the chevron plus the crumbs spacing.
    UIView *summaryIndent = [UIView new];
    [summaryIndent.widthAnchor constraintEqualToConstant:34].active = YES;
    UIStackView *summaryRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[summaryIndent, _summaryLabel]];
    summaryRow.axis = UILayoutConstraintAxisHorizontal;
    summaryRow.alignment = UIStackViewAlignmentCenter;

    UIStackView *header = [[UIStackView alloc]
        initWithArrangedSubviews:@[crumbs, summaryRow, _searchBar]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 4;
    header.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:header];
    [self.view addSubview:_tableView];
    [self.view addSubview:_footnoteLabel];
    // No custom edge gesture: the system pop gesture takes the left edge
    // straight back to the previous page (see updateEdgeNavigation).

    [self.view addSubview:_actionBar];
    [_actionBar addSubview:_actionLabel];
    [_actionBar addSubview:_copyButton];
    if (!_readOnly) [_actionBar addSubview:_cutButton];
    [_actionBar addSubview:_exportButton];
    if (!_readOnly) [_actionBar addSubview:_deleteButton];
    _actionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _copyButton.translatesAutoresizingMaskIntoConstraints = NO;
    _cutButton.translatesAutoresizingMaskIntoConstraints = NO;
    _exportButton.translatesAutoresizingMaskIntoConstraints = NO;
    _deleteButton.translatesAutoresizingMaskIntoConstraints = NO;

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:guide.topAnchor constant:10],
        [header.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:20],
        [header.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-20],

        [_tableView.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:8],
        [_tableView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [_tableView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [_tableView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],

        [_footnoteLabel.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:24],
        [_footnoteLabel.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-24],
        [_footnoteLabel.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-8],

        [_actionBar.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [_actionBar.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [_actionBar.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-8],
        [_actionBar.heightAnchor constraintEqualToConstant:48],

        [_actionLabel.leadingAnchor constraintEqualToAnchor:_actionBar.leadingAnchor constant:16],
        [_actionLabel.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_actionLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_copyButton.leadingAnchor constant:-8],

        [_copyButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_copyButton.widthAnchor constraintEqualToConstant:34],
        [_copyButton.heightAnchor constraintEqualToConstant:34],

        [_exportButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
        [_exportButton.widthAnchor constraintEqualToConstant:34],
        [_exportButton.heightAnchor constraintEqualToConstant:34],
    ]];
    if (_readOnly) {
        [NSLayoutConstraint activateConstraints:@[
            [_copyButton.trailingAnchor constraintEqualToAnchor:_exportButton.leadingAnchor constant:-18],
            [_exportButton.trailingAnchor constraintEqualToAnchor:_actionBar.trailingAnchor constant:-16],
        ]];
    } else {
        [NSLayoutConstraint activateConstraints:@[
            [_copyButton.trailingAnchor constraintEqualToAnchor:_cutButton.leadingAnchor constant:-18],
            [_cutButton.trailingAnchor constraintEqualToAnchor:_exportButton.leadingAnchor constant:-18],
            [_cutButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
            [_cutButton.widthAnchor constraintEqualToConstant:34],
            [_cutButton.heightAnchor constraintEqualToConstant:34],
            [_exportButton.trailingAnchor constraintEqualToAnchor:_deleteButton.leadingAnchor constant:-18],
            [_deleteButton.trailingAnchor constraintEqualToAnchor:_actionBar.trailingAnchor constant:-16],
            [_deleteButton.centerYAnchor constraintEqualToAnchor:_actionBar.centerYAnchor],
            [_deleteButton.widthAnchor constraintEqualToConstant:34],
            [_deleteButton.heightAnchor constraintEqualToConstant:34],
        ]];
    }

    [self reloadCurrentLevel];
}

#pragma mark - Level loading

- (NSString *)currentPath
{
    return _paths.lastObject;
}

- (void)copyCurrentPath
{
    NSString *path = self.currentPath;
    if (!path.length) return;
    UIPasteboard.generalPasteboard.string = path;
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:WQML(@"LENS_COPIED_PATH", @"已复制路径")];
}

- (void)updateFavoriteButton
{
    if (!_pathBar) return;
    _pathBar.favoriteSelected = [WQMExtraTools isFavoritePath:self.currentPath];
}

- (void)favoriteCurrentPath
{
    NSString *path = self.currentPath;
    if (!path.length) return;
    BOOL now = [WQMExtraTools toggleFavoritePath:path];
    [self updateFavoriteButton];
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:now ? WQML(@"FAVORITE_ADDED", @"已收藏")
                                     : WQML(@"FAVORITE_REMOVED", @"已取消收藏")];
}

#pragma mark - Import

- (void)importTapped:(id)sender
{
    if ([self writeRefusedForPath:[self currentPath]]) {
        [self presentMessage:WQML(@"BROWSER_IMPORT_FAILED", @"导入失败")
                        body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
        return;
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    if (!urls.count) return;
    NSString *directory = [self currentPath];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(directory);
        NSFileManager *fm = NSFileManager.defaultManager;
        NSUInteger landed = 0;
        for (NSURL *url in urls) {
            BOOL scoped = [url startAccessingSecurityScopedResource];
            NSString *destination = [directory stringByAppendingPathComponent:
                                     url.lastPathComponent];
            if ([fm fileExistsAtPath:destination]) {
                NSString *base = destination.stringByDeletingPathExtension;
                NSString *ext = destination.pathExtension;
                for (NSUInteger i = 2; i < 1000; i++) {
                    NSString *candidate = ext.length
                        ? [NSString stringWithFormat:@"%@ %lu.%@", base,
                           (unsigned long)i, ext]
                        : [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)i];
                    if (![fm fileExistsAtPath:candidate]) { destination = candidate; break; }
                }
            }
            NSError *error = nil;
            if ([fm copyItemAtPath:url.path toPath:destination error:&error]) landed++;
            if (scoped) [url stopAccessingSecurityScopedResource];
        }
        if (borrowed) wq_grant_release(directory);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self refreshAfterFileOperation];
            if (landed == urls.count) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_IMPORTED", @"已导入")];
            } else {
                [self presentMessage:WQML(@"BROWSER_IMPORT_FAILED", @"导入失败")
                                body:[NSString stringWithFormat:
                    WQML(@"BROWSER_IMPORT_PARTIAL", @"导入了 %lu / %lu 项。"),
                    (unsigned long)landed, (unsigned long)urls.count]];
            }
        });
    });
}

/// Rebuilds the path row: a root label (app name / App共享容器 /
/// 系统共享容器) or the full path, then one segment per level below it.
- (void)rebuildCrumbs
{
    NSMutableArray<NSString *> *segments = [NSMutableArray new];
    [_crumbLevels removeAllObjects];
    BOOL rootIsBold = NO;
    NSInteger locationIndex = -1;
    if (_readOnly && _displayPrefixSegments.count) {
        // 缩写前缀不可点，末段是根目录本身；子层级接在后面。
        for (NSUInteger i = 0; i < _displayPrefixSegments.count; i++) {
            [segments addObject:_displayPrefixSegments[i]];
            [_crumbLevels addObject:i + 1 == _displayPrefixSegments.count ? @0 : @(-2)];
        }
        rootIsBold = YES;
        for (NSUInteger i = 1; i < _titles.count; i++) {
            [segments addObject:_titles[i]];
            [_crumbLevels addObject:@(i)];
        }
        locationIndex = 0;
    } else if (_browsingCache && _app.displayName.length) {
        [segments addObject:_app.displayName];
        [_crumbLevels addObject:@(-2)];
        rootIsBold = YES;
        for (NSUInteger i = 0; i < _titles.count; i++) {
            [segments addObject:_titles[i]];
            [_crumbLevels addObject:@(i)];
        }
        locationIndex = 1;
    } else if (_crumbRootLabel.length) {
        [segments addObject:_crumbRootLabel];
        [_crumbLevels addObject:@(-1)];
        rootIsBold = YES;
        for (NSUInteger i = _hiddenCrumbCount; i < _titles.count; i++) {
            [segments addObject:_titles[i]];
            [_crumbLevels addObject:@(i)];
        }
        locationIndex = 0;
    } else if (_hiddenCrumbCount > 0 || _app) {
        // App files start with the app name (already _titles[0]); other
        // container paths start at the container itself.
        for (NSUInteger i = _hiddenCrumbCount; i < _titles.count; i++) {
            [segments addObject:_titles[i]];
            [_crumbLevels addObject:@(i)];
        }
        rootIsBold = _app != nil;
        locationIndex = 0;
    } else {
        // A plain full path, with its leading slash shown once.
        for (NSUInteger i = 0; i < _titles.count; i++) {
            if ([_titles[i] isEqualToString:@"/"]) continue;
            [segments addObject:segments.count ? _titles[i]
                                               : [@"/" stringByAppendingString:_titles[i]]];
            [_crumbLevels addObject:@(i)];
        }
        locationIndex = 0;
    }
    if (!segments.count && _titles.count) {
        [segments addObject:_titles.lastObject];
        [_crumbLevels addObject:@(_titles.count - 1)];
        locationIndex = 0;
    }
    [_pathBar setCopyAccessibilityIdentifier:@"space.lens.copyPath"
             favoriteAccessibilityIdentifier:@"space.lens.favorite"
                     locationSegmentIndex:locationIndex];
    [_pathBar setSegments:segments rootIsBold:rootIsBold];
    [self updateFavoriteButton];
}

- (void)crumbDisplayIndexTapped:(NSInteger)index
{
    if (index < 0 || (NSUInteger)index >= _crumbLevels.count) return;
    NSInteger level = _crumbLevels[(NSUInteger)index].integerValue;
    if (level == -2) return;
    if (level == -1) {
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    [self crumbLevelTapped:(NSUInteger)level];
}

- (void)crumbLevelTapped:(NSUInteger)level
{
    if (level >= _paths.count) return;
    if (level < _hiddenCrumbCount) {
        // Above the container: back to the list page (App共享容器 /
        // 系统共享容器 / 系统数据), which is the previous page.
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    if (level == _paths.count - 1) {
        // At the cache root the one segment is the switch between the
        // cache and tmp folders, as the old jump menu offered.
        if (_browsingCache && _paths.count <= 1) {
            NSString *current = _titles.firstObject;
            NSString *other = [current isEqualToString:@"tmp"] ? @"Library/Caches" : @"tmp";
            [self setPicking:NO];
            [_paths setArray:@[[_app.containerPath stringByAppendingPathComponent:other]]];
            [_titles setArray:@[other]];
            [self reloadCurrentLevel];
        }
        return;
    }
    [self jumpToLevel:level];
}

- (void)jumpToLevel:(NSUInteger)level
{
    if (level >= _paths.count || level == _paths.count - 1) return;
    [self clearSearch];
    while (_paths.count > level + 1) {
        [_paths removeLastObject];
        [_titles removeLastObject];
    }
    [self reloadCurrentLevel];
}

- (void)updateEdgeNavigation
{
    // A custom left bar item switches the system edge-swipe off; turn it
    // back on so a swipe from the left edge returns to the previous page
    // directly, instead of stepping up one folder at a time.
    UIGestureRecognizer *pop = self.navigationController.interactivePopGestureRecognizer;
    pop.enabled = self.navigationController.viewControllers.count > 1;
    pop.delegate = self;
}

- (void)goUp:(id)sender
{
    [self clearSearch];
    // Never step up into the hidden prefix: from the first shown level
    // (the container UUID) going up leaves the page.
    if (_paths.count > _hiddenCrumbCount + 1) {
        [_paths removeLastObject];
        [_titles removeLastObject];
        [self reloadCurrentLevel];
        return;
    }
    [self dismissSelf];
}

- (void)dismissSelf
{
    [_cancellation cancel];
    if (self.navigationController.presentingViewController) {
        [self.navigationController dismissViewControllerAnimated:YES completion:nil];
    } else {
        [self.navigationController popViewControllerAnimated:YES];
    }
}

- (void)reloadCurrentLevel
{
    NSString *path = [self currentPath];
    if (!path.length) {
        [self showUnavailable:WQMeasureResultMissing];
        return;
    }
    _backButton.hidden = NO;
    [self rebuildCrumbs];
    [self updateEdgeNavigation];
    [self updateTopBar];
    NSArray<NSDictionary<NSString *, id> *> *cached = _cache[path];
    if (cached) {
        [self applyChildren:cached result:WQMeasureResultKnown];
        return;
    }
    [self loadChildrenAtPath:path];
}

- (void)loadChildrenAtPath:(NSString *)path
{
    [_cancellation cancel];
    _cancellation = [WQScanCancellation new];
    WQScanCancellation *token = _cancellation;
    _loading = YES;
    NSString *name = [_titles.lastObject length] ? _titles.lastObject : (_app.displayName ?: _standaloneTitle);
    _summaryLabel.text = [NSString stringWithFormat:WQML(@"LENS_MEASURING", @"正在测量 %@"), name];
    _footnoteLabel.hidden = YES;

    dispatch_async(_scanQueue, ^{
        WQMeasureBudget budget = {0, 20.0};
        WQMeasureResult result = WQMeasureResultMissing;
        WQM_PERF_BEGIN(perfLevel);
        NSArray<NSDictionary<NSString *, id> *> *children =
            wq_measure_children(path, token, budget, &result);
        WQM_PERF_END(perfLevel, @"lens.level", @"depth %lu, %lu children, result %ld%@",
                     (unsigned long)path.pathComponents.count, (unsigned long)children.count, (long)result,
                     token.isCancelled ? @", cancelled" : @"");
        // Which children refuse access, judged now while the grant the
        // measurement took is held; judging later, after it may have been
        // evicted, would mark readable rows.
        NSMutableSet<NSString *> *noAccess = [NSMutableSet new];
        // Borrow the grant for the judgement: the measurement's own grant
        // sits in a capped table and can be evicted by a concurrent scan,
        // which would mark readable rows. No borrow, no marks.
        BOOL borrowed = wq_grant_acquire(path);
        if (borrowed) {
            for (NSDictionary<NSString *, id> *child in children) {
                NSString *childName = child[WQChildNameKey];
                if (childName.length &&
                    WQMPathHasNoAccess([path stringByAppendingPathComponent:childName],
                                       [child[WQChildIsDirectoryKey] boolValue])) {
                    [noAccess addObject:childName];
                }
            }
            wq_grant_release(path);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token.isCancelled) return;
            self->_loading = NO;
            if (!children) {
                [self showUnavailable:result];
                return;
            }
            self->_cache[path] = children;
            self->_noAccessCache[path] = noAccess;
            [self applyChildren:children result:result];
        });
    });
}

- (void)showUnavailable:(WQMeasureResult)result
{
    _children = @[];
    [_tableView reloadData];
    _footnoteLabel.hidden = NO;
    _footnoteLabel.text = _browsingCache && result == WQMeasureResultMissing
        ? WQML(@"APP_CACHE_FOLDER_MISSING", @"这个缓存目录尚未创建")
        : result == WQMeasureResultCancelled
        ? WQML(@"LENS_CANCELLED", @"已取消测量。")
        : WQML(@"LENS_UNREADABLE", @"无法读取这个目录。");
    _summaryLabel.text = @"";
}

- (void)applyChildren:(NSArray<NSDictionary<NSString *, id> *> *)children result:(WQMeasureResult)result
{
    _children = children;
    [self updateSummary];

    if (children.count == 0) {
        [self showUnavailable:WQMeasureResultMissing];
        _footnoteLabel.text = WQML(@"LENS_EMPTY", @"这个目录是空的。");
        return;
    }


    BOOL partial = result == WQMeasureResultLimited || result == WQMeasureResultBudgetExceeded;
    _footnoteLabel.hidden = !partial;
    _footnoteLabel.text = WQML(@"LENS_PARTIAL", @"测量被截断，显示的是部分数据。");
    [_tableView reloadData];
    [self updateSummary];

#if DEBUG
    [self applyLensDebugHooksForChildren:children];
#endif
}

#if DEBUG
- (void)applyLensDebugHooksForChildren:(NSArray<NSDictionary<NSString *, id> *> *)children
{
    if (_lensDebugFinished) return;
    NSString *drill = NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_DRILL"];
    NSArray<NSString *> *steps = drill.length ? [drill componentsSeparatedByString:@"/"] : @[];
    NSUInteger depth = _paths.count - 1;
    if (depth < steps.count) {
        NSString *wanted = steps[depth];
        for (NSDictionary<NSString *, id> *child in children) {
            if (![child[WQChildIsDirectoryKey] boolValue]) continue;
            if (![child[WQChildNameKey] isEqualToString:wanted]) continue;
            [_titles addObject:wanted];
            [_paths addObject:[[self currentPath] stringByAppendingPathComponent:wanted]];
            BOOL done = depth + 1 >= steps.count;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reloadCurrentLevel];
                if (done) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{ [self applyLensInteractionDebugHooks]; });
                }
            });
            _lensDebugFinished = done;
            return;
        }
        _lensDebugFinished = YES;
    }
    [self applyLensInteractionDebugHooks];
}

- (void)applyLensInteractionDebugHooks
{
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_LIST"] boolValue]) {
        NSInteger picks = [NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_PICK"] integerValue];
        if (picks > 0) {
            [self setPicking:YES];
            NSInteger count = MIN(picks, (NSInteger)[self rows].count);
            for (NSInteger i = 0; i < count; i++) [_picked addIndex:(NSUInteger)i];
            [_tableView reloadData];
            [self updateActionBar];
        }
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_EXPORT"] boolValue]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self exportPicked]; });
        }
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_DELETE_PROMPT"] boolValue]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self deletePicked]; });
        }
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_DELETE_NOW"] boolValue]) {
            NSArray *target = [[self pickedChildren] copy];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self confirmDeletionOfChildren:target];
            });
        }
    }
    NSInteger backs = [NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_BACK"] integerValue];
    for (NSInteger i = 0; i < backs; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.9 + 0.7 * i) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self goUp:nil]; });
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_MENU_LOG"] boolValue] && _children.count) {
        NSDictionary *first = _children.firstObject;
        UIMenu *menu = [self menuForChild:first];
        NSMutableArray<NSString *> *titles = [NSMutableArray new];
        for (UIMenuElement *element in menu.children) [titles addObject:element.title];
        NSLog(@"[lens] menu: %@", [titles componentsJoinedByString:@", "]);
    }
    NSString *previewName = NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_PREVIEW"];
    if (previewName.length) {
        NSString *path = [[self currentPath] stringByAppendingPathComponent:previewName];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self openPreviewForPath:path name:previewName]; });
    }
}
#endif

#pragma mark - Selection

- (void)openPreviewForPath:(NSString *)path name:(NSString *)name
{
    WQMFilePreviewViewController *preview = [[WQMFilePreviewViewController alloc] initWithFilePath:path
                                                                                             name:name];
    if (self.navigationController) {
        [self.navigationController pushViewController:preview animated:YES];
        return;
    }
    UINavigationController *wrapper = [[UINavigationController alloc] initWithRootViewController:preview];
    [self presentViewController:wrapper animated:YES completion:nil];
}

- (void)presentFileInfo:(NSString *)path name:(NSString *)name
{
    [self openPreviewForPath:path name:name];
}

#pragma mark - Sorting and refreshing

- (NSArray<NSDictionary<NSString *, id> *> *)rows
{
    // Searching replaces the level listing with the recursive matches,
    // already sorted folders-first by name when the walk finished.
    if (_searchQuery.length) return _searchResults ?: @[];
    NSArray<NSDictionary<NSString *, id> *> *rows = _children ?: @[];
    // Folders above files, each group A-Z.
    rows = [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL aDir = [a[WQChildIsDirectoryKey] boolValue];
        BOOL bDir = [b[WQChildIsDirectoryKey] boolValue];
        if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
        return [a[WQChildNameKey] localizedStandardCompare:b[WQChildNameKey]];
    }];
    return rows;
}

- (void)refreshPulled:(UIRefreshControl *)control
{
    NSString *path = [self currentPath];
    if (path.length) {
        [_cache removeObjectForKey:path];
        [_noAccessCache removeObjectForKey:path];
    }
    [control endRefreshing];
    [self reloadCurrentLevel];
    if (_searchQuery.length) [self runSearch];
}

#pragma mark - Picking

- (void)togglePicking:(id)sender
{
    [self setPicking:!_picking];
}

- (void)setPicking:(BOOL)picking
{
    _picking = picking;
    if (!picking) [_picked removeAllIndexes];
    [_selectButton setTitle:picking ? WQML(@"LENS_DONE", @"完成") : nil
                   forState:UIControlStateNormal];
    [_selectButton setImage:picking ? nil : [UIImage systemImageNamed:@"checkmark.circle"]
                   forState:UIControlStateNormal];
    _selectButton.accessibilityLabel = picking ? WQML(@"LENS_DONE", @"完成")
                                               : WQML(@"LENS_SELECT", @"选择");
    // The query must not change under a selection: picked rows are indexes
    // into the filtered list.
    _searchBar.userInteractionEnabled = !picking;
    _tableView.contentInset = UIEdgeInsetsMake(12, 0, picking ? 64 : 12, 0);
    [self updateTopBar];
    _tableView.refreshControl.enabled = !picking;
    [self updateActionBar];
    [_tableView reloadData];
}

- (NSArray<NSDictionary<NSString *, id> *> *)pickedChildren
{
    NSArray<NSDictionary<NSString *, id> *> *rows = [self rows];
    NSMutableArray<NSDictionary<NSString *, id> *> *picked = [NSMutableArray new];
    [_picked enumerateIndexesUsingBlock:^(NSUInteger idx, __unused BOOL *stop) {
        if (idx < rows.count) [picked addObject:rows[idx]];
    }];
    return picked;
}

- (void)updateActionBar
{
    _actionBar.hidden = !_picking;
    NSArray<NSDictionary<NSString *, id> *> *picked = [self pickedChildren];
    unsigned long long bytes = 0;
    for (NSDictionary *child in picked) bytes += [child[WQChildBytesKey] unsignedLongLongValue];
    _actionLabel.text = picked.count
        ? [NSString stringWithFormat:WQML(@"LENS_SELECTED", @"已选 %lu 项 · %@"),
           (unsigned long)picked.count, WQMFormatBytes(bytes)]
        : WQML(@"LENS_NOTHING_SELECTED", @"请先选择项目。");
    _copyButton.enabled = picked.count > 0;
    _cutButton.enabled = picked.count > 0 && ![self writeRefusedForPath:[self currentPath]];
    _exportButton.enabled = picked.count > 0;
    _deleteButton.enabled = picked.count > 0;
}

#pragma mark - Export and delete

- (void)exportPicked
{
    NSArray<NSDictionary<NSString *, id> *> *picked = [self pickedChildren];
    if (!picked.count) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    unsigned long long bytes = 0;
    for (NSDictionary<NSString *, id> *child in picked) {
        NSString *name = child[WQChildNameKey];
        if (!name.length) continue;
        [paths addObject:[self pathForChild:child]];
        bytes += [child[WQChildBytesKey] unsignedLongLongValue];
    }
    if (!paths.count) return;
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindExport
                                                          appName:_app.displayName ?: _standaloneTitle
                                                 bundleIdentifier:_app.bundleIdentifier ?: @""];
    record.scope = [_titles componentsJoinedByString:@" / "];
    [WQMOperationStore updateRecord:record];
    // Export to the Files app, not the share sheet: the share sheet
    // cannot read another app's container and comes up blank.
    [WQMFileExport exportPaths:paths from:self completion:^(BOOL exported, NSUInteger count) {
        record.bytes = exported ? bytes : 0;
        record.finishedAt = NSDate.date;
        record.status = exported ? WQMOperationStatusSuccess
                        : count ? WQMOperationStatusCancelled : WQMOperationStatusFailure;
        record.message = [NSString stringWithFormat:WQML(@"EXPORT_HISTORY_ITEMS", @"导出 %lu 项"),
                          (unsigned long)(exported ? count : 0)];
        if (!count) record.errorMessage = WQML(@"LENS_UNREADABLE", @"无法读取这个目录。");
        [WQMOperationStore updateRecord:record];
    }];
}

- (void)deletePicked
{
    [self confirmDeletionOfChildren:[self pickedChildren]];
}

- (void)confirmDeletionOfChildren:(NSArray<NSDictionary<NSString *, id> *> *)picked
{
    if (!picked.count) return;
    // Search rows can live in different folders below this one; the bin
    // captures items per level, so group by each item's own parent.
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary<NSString *, id> *> *> *byParent =
        [NSMutableDictionary new];
    NSMutableArray<NSString *> *parents = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *child in picked) {
        NSString *parent = [self pathForChild:child].stringByDeletingLastPathComponent;
        if (!parent.length) continue;
        if (!byParent[parent]) {
            byParent[parent] = [NSMutableArray new];
            [parents addObject:parent];
        }
        [byParent[parent] addObject:child];
    }
    if (!parents.count) return;
    for (NSString *parent in parents) {
        if ([self writeRefusedForPath:parent]) {
            [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                            body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
            return;
        }
    }
    // No confirmation dialogs: delete straight into the bin (restorable
    // there) and say so with the top toast when it lands.
    NSMutableArray<NSArray<WQMSafeTrashItem *> *> *groups = [NSMutableArray new];
    for (NSString *parent in parents) {
        [groups addObject:[self captureChildrenForTrash:byParent[parent] level:parent]];
    }
    [self performDeleteGroups:groups levels:parents operation:NSUUID.UUID.UUIDString];
}

/// The container exactly as the scan recorded it. Nil when its identity was
/// never established, in which case nothing may leave it.
- (nullable WQMSafeTrashContainer *)trashContainer
{
    if (!_app) {
        // Arbitrary path from go-to-path or a shared container: the folder
        // this page was opened at is the container, its identity captured
        // now like a shared container's.
        return [WQMSafeTrashContainer captureAtPath:_standaloneRootPath
                                         identifier:nil
                           runningBundleIdentifiers:@[]];
    }
    if (!_app.accessAvailable || !_app.identityKnown || !_app.bundleIdentifier.length ||
        !_app.containerPath.length) return nil;
    NSString *identifier = WQMAppContainerIsUIFixture(_app) ? nil : _app.bundleIdentifier;
    return [[WQMSafeTrashContainer alloc] initWithPath:_app.containerPath
                                                device:_app.containerDevice
                                                 inode:_app.containerInode
                                            identifier:identifier
                              runningBundleIdentifiers:@[_app.bundleIdentifier]];
}

- (NSArray<WQMSafeTrashItem *> *)captureChildrenForTrash:(NSArray<NSDictionary<NSString *, id> *> *)children
                                                   level:(NSString *)level
{
    WQMSafeTrashContainer *container = [self trashContainer];
    if (!container || !level.length) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableArray<NSNumber *> *bytes = [NSMutableArray new];
    for (NSDictionary *child in children) {
        NSString *name = child[WQChildNameKey];
        if (!name.length) continue;
        [names addObject:name];
        [bytes addObject:child[WQChildBytesKey] ?: @0];
    }
    NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:names inLevel:level container:container];
    for (NSUInteger i = 0; i < items.count; i++) items[i].bytes = bytes[i].unsignedLongLongValue;
    return items;
}

/// One app-closed confirmation for the whole deletion, then each level's
/// group moves in turn (the banner admits one operation at a time).
- (void)performDeleteGroups:(NSArray<NSArray<WQMSafeTrashItem *> *> *)groups
                     levels:(NSArray<NSString *> *)levels
                  operation:(NSString *)operation
{
    NSUInteger total = 0;
    for (NSArray<WQMSafeTrashItem *> *group in groups) total += group.count;
    if (!total) return;
    // The app must be closed; when the system will not say, the user vouches for it.
    __weak typeof(self) weakSelf = self;
    [WQMAppClosedPrompt confirmClosedForContainerApps:@{_app.bundleIdentifier ?: @"": _app.displayName ?: @""}
                                              proceed:^(BOOL confirmedClosed) {
        [weakSelf moveGroupsToTrash:groups levels:levels index:0 operation:operation
               appsConfirmedClosed:confirmedClosed];
    } cancel:nil];
}

- (void)moveGroupsToTrash:(NSArray<NSArray<WQMSafeTrashItem *> *> *)groups
                   levels:(NSArray<NSString *> *)levels
                    index:(NSUInteger)index
                operation:(NSString *)operation
     appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    if (index >= groups.count) return;
    __weak typeof(self) weakSelf = self;
    [self moveToTrash:groups[index] level:levels[index] operation:operation
        appsConfirmedClosed:appsConfirmedClosed
                   lastGroup:index + 1 >= groups.count
                  completion:^{
        [weakSelf moveGroupsToTrash:groups levels:levels index:index + 1 operation:operation
               appsConfirmedClosed:appsConfirmedClosed];
    }];
}

- (void)moveToTrash:(NSArray<WQMSafeTrashItem *> *)items
              level:(NSString *)level
          operation:(NSString *)operation
appsConfirmedClosed:(BOOL)appsConfirmedClosed
          lastGroup:(BOOL)lastGroup
         completion:(dispatch_block_t)completion
{
    WQMSafeTrashContainer *container = [self trashContainer];
    if (!container) {
        [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                        body:[WQMSafeTrashMover failureSummaryForOutcomes:@[@(WQMSafeTrashOutcomeContainerChanged)]]];
        if (completion) completion();
        return;
    }
    if (!items.count) {
        if (completion) completion();
        return;
    }
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil cancelHandler:nil]) {
        if (completion) completion();
        return;
    }
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray new];
    for (WQMSafeTrashItem *item in items) {
        if (item.captured) [planned addObject:[item manifestEntryForContainer:container]];
    }
    NSString *trash = nil;
    if (planned.count) {
        trash = [WQMTrashStore prepareSessionForLevel:level source:level items:planned];
        if (!trash) {
            [WQMLongOperationBanner.shared hide];
            [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                            body:WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")];
            if (completion) completion();
            return;
        }
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                          appName:_app.displayName ?: _standaloneTitle
                                                 bundleIdentifier:_app.bundleIdentifier ?: @""];
    record.scope = [_titles componentsJoinedByString:@" / "];
    record.safetyBackupPath = trash ?: @"";
    [WQMOperationStore updateRecord:record];
    [self setPicking:NO];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<NSNumber *> *outcomes = [NSMutableArray new];
        if (trash) {
            [outcomes addObjectsFromArray:[WQMSafeTrashMover moveItems:items fromContainer:container intoSession:trash
                                                    appsConfirmedClosed:appsConfirmedClosed]];
        } else {
            for (NSUInteger i = 0; i < items.count; i++) [outcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        unsigned long long freed = 0;
        NSUInteger removed = 0;
        NSMutableSet<NSString *> *names = [NSMutableSet new];
        for (NSUInteger i = 0; i < items.count; i++) {
            if (outcomes[i].integerValue != WQMSafeTrashOutcomeMoved) continue;
            freed += items[i].bytes;
            removed += 1;
            [names addObject:items[i].displayName];
        }
        if (trash && !removed) [WQMTrashStore discardEmptySessionAtPath:trash];
        NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:outcomes];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            if (!removed) record.safetyBackupPath = @"";
            record.bytes = freed;
            record.finishedAt = NSDate.date;
            record.status = removed == items.count ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            record.message = [NSString stringWithFormat:WQML(@"LENS_DELETE_DONE", @"删除 %lu 项"), (unsigned long)removed];
            if (record.status == WQMOperationStatusFailure) {
                record.errorMessage = summary ?: [NSString stringWithFormat:WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                                                  (unsigned long)(items.count - removed)];
            }
            [WQMOperationStore updateRecord:record];

            __strong typeof(weakSelf) self = weakSelf;
            if (!self) {
                if (completion) completion();
                return;
            }
            NSArray<NSDictionary<NSString *, id> *> *source = self->_cache[level] ?: @[];
            if ([[self currentPath] isEqualToString:level]) source = self->_children ?: source;
            NSMutableArray<NSDictionary<NSString *, id> *> *kept = [NSMutableArray new];
            for (NSDictionary<NSString *, id> *child in source) {
                if (![names containsObject:child[WQChildNameKey] ?: @""]) [kept addObject:child];
            }
            if (level.length) self->_cache[level] = kept;
            if ([[self currentPath] isEqualToString:level]) self->_children = kept;
            // Deleted search rows leave the results at once; the walk is
            // not rerun for what is already known to be gone.
            if (self->_searchResults.count && names.count) {
                NSMutableArray<NSDictionary<NSString *, id> *> *keptResults = [NSMutableArray new];
                for (NSDictionary<NSString *, id> *child in self->_searchResults) {
                    NSString *parent = [self pathForChild:child].stringByDeletingLastPathComponent;
                    if ([parent isEqualToString:level] &&
                        [names containsObject:child[WQChildNameKey] ?: @""]) continue;
                    [keptResults addObject:child];
                }
                self->_searchResults = keptResults;
            }
            if (self->_searchQuery.length) {
                [self->_tableView reloadData];
                [self updateSummary];
            } else if ([[self currentPath] isEqualToString:level]) {
                [self applyChildren:kept result:WQMeasureResultKnown];
            }
            if (removed) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                if (removed < items.count) {
                    [self presentMessage:WQML(@"LENS_TRASH_RESULT_PARTIAL_TITLE", @"部分文件已移入回收站")
                                    body:summary ?: [NSString stringWithFormat:
                                          WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                                          (unsigned long)(items.count - removed)]];
                } else if (lastGroup) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESULT_TITLE", @"已移入回收站")];
                }
                if (completion) completion();
                return;
            }
            if (removed < items.count) {
                [self presentMessage:WQML(@"LENS_DELETE", @"删除")
                                body:summary ?: [NSString stringWithFormat:WQML(@"LENS_DELETE_FAILED", @"%lu 项未能删除"),
                                                 (unsigned long)(items.count - removed)]];
            }
            if (completion) completion();
        });
    });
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

#pragma mark - Long press

/// Opens a folder row: a plain child is one level down, a search result
/// can be several, and every level between joins the breadcrumb stack.
- (void)openFolderChild:(NSDictionary<NSString *, id> *)child
{
    NSString *relative = child[@"WQMRelativePath"] ?: child[WQChildNameKey];
    if (!relative.length) return;
    [self clearSearch];
    NSString *current = [self currentPath];
    for (NSString *component in relative.pathComponents) {
        if (!component.length || [component isEqualToString:@"/"]) continue;
        current = [current stringByAppendingPathComponent:component];
        [_titles addObject:component];
        [_paths addObject:current];
    }
    [self reloadCurrentLevel];
}

- (UIMenu *)menuForChild:(NSDictionary<NSString *, id> *)child
{
    NSString *name = child[WQChildNameKey];
    if (!name.length) return nil;
    BOOL directory = [child[WQChildIsDirectoryKey] boolValue];
    NSString *path = [self pathForChild:child];
    // The stored mark from when the level was listed (or the search walk
    // judged the row); never re-probed here.
    BOOL noAccess = child[@"WQMNoAccess"]
        ? [child[@"WQMNoAccess"] boolValue]
        : [_noAccessCache[[self currentPath]] containsObject:name];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    if (directory) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"LENS_OPEN", @"打开")
                                               image:[UIImage systemImageNamed:@"chevron.right.circle"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self openFolderChild:child];
        }]];
    }
    if (!directory) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"LENS_PREVIEW", @"预览")
                                               image:[UIImage systemImageNamed:@"eye"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self openPreviewForPath:path name:name];
        }]];
        [actions addObject:[UIAction actionWithTitle:WQML(@"LENS_EXPORT", @"导出")
                                               image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [WQMFileExport exportPaths:@[path] from:self completion:nil];
        }]];
    }
    [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_COPY", @"复制")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self stagePaths:@[path] move:NO];
    }]];
    if (!_readOnly && ![self writeRefusedForPath:path.stringByDeletingLastPathComponent]) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_CUT", @"剪切")
                                               image:[UIImage systemImageNamed:@"scissors"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self stagePaths:@[path] move:YES];
        }]];
        [actions addObject:[UIAction actionWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                                               image:[UIImage systemImageNamed:@"pencil"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self promptRenamePath:path name:name];
        }]];
    }
    BOOL favorite = [WQMExtraTools isFavoritePath:path];
    [actions addObject:[UIAction
        actionWithTitle:favorite ? WQML(@"FAVORITE_REMOVE", @"取消收藏")
                                 : WQML(@"FAVORITE_ADD", @"收藏到常用路径")
                  image:[UIImage systemImageNamed:favorite ? @"star.fill" : @"star"]
             identifier:nil
                handler:^(__unused UIAction *action) {
        BOOL now = [WQMExtraTools toggleFavoritePath:path];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:now ? WQML(@"FAVORITE_ADDED", @"已收藏")
                                         : WQML(@"FAVORITE_REMOVED", @"已取消收藏")];
    }]];
    if (!_readOnly && !directory && [WQMExtraTools isZipPath:path]) {
        [actions addObject:[UIAction
            actionWithTitle:WQML(@"ZIP_EXTRACT", @"解压到当前文件夹")
                      image:[UIImage systemImageNamed:@"archivebox"]
                 identifier:nil
                    handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [WQMExtraTools extractZipAtPath:path presenter:self
                                    refresh:^{ [self refreshAfterFileOperation]; }];
        }]];
    }
    if (!_readOnly) [actions addObject:[UIAction
        actionWithTitle:WQML(@"ZIP_COMPRESS", @"压缩为 ZIP")
                  image:[UIImage systemImageNamed:@"archivebox.fill"]
             identifier:nil
                handler:^(__unused UIAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [WQMExtraTools compressPaths:@[path] presenter:self
                             refresh:^{ [self refreshAfterFileOperation]; }];
    }]];
    // Copy last, right before the destructive item: the menu reads as a task list.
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
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self confirmDeletionOfChildren:@[child]];
    }];
    deleteAction.attributes = UIMenuElementAttributesDestructive;
    if (!_readOnly) [actions addObject:deleteAction];

    // No access: everything that would read or write the item is shown
    // disabled; copying the path still works. |= keeps Delete red.
    if (noAccess) {
        for (UIAction *action in actions) {
            if (action != copyPathAction &&
                ![action.title isEqualToString:WQML(@"FAVORITE_ADD", @"收藏到常用路径")] &&
                ![action.title isEqualToString:WQML(@"FAVORITE_REMOVE", @"取消收藏")]) {
                action.attributes |= UIMenuElementAttributesDisabled;
            }
        }
    }
    return [UIMenu menuWithTitle:name children:actions];
}


#pragma mark - File operations (copy / cut / paste / rename / new folder)

/// Same refusals as the shared-container browser: backup storage and
/// protected system paths are never written through generic file operations.
- (BOOL)writeRefusedForPath:(NSString *)path
{
    return !path.length || wq_is_backup_storage_path(path) ||
        [WQMSafetyPolicy isProtectedSystemPath:path];
}

- (void)stagePaths:(NSArray<NSString *> *)paths move:(BOOL)move
{
    if (!paths.count) return;
    // Shared with the container browser: copy here, paste there, and back.
    [WQMFilePasteboard.shared stagePaths:paths move:move];
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [WQMAlertPresenter showToast:move ? WQML(@"BROWSER_CUT_DONE", @"已剪切")
                                      : WQML(@"BROWSER_COPIED", @"已复制")];
    [self updateTopBar];
}

- (void)copyPicked { [self stagePickedMove:NO]; }
- (void)cutPicked { [self stagePickedMove:YES]; }

- (void)stagePickedMove:(BOOL)move
{
    NSArray<NSDictionary<NSString *, id> *> *picked = [self pickedChildren];
    if (!picked.count) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSDictionary<NSString *, id> *child in picked) {
        NSString *name = child[WQChildNameKey];
        if (name.length) [paths addObject:[self pathForChild:child]];
    }
    [self setPicking:NO];
    [self stagePaths:paths move:move];
}

/// Long-press menu of the paste button: paste, and clearing the staged
/// items. New folder has its own capsule button now.
- (UIMenu *)pasteMenu
{
    if (!WQMFilePasteboard.shared.hasItems) return nil;
    __weak typeof(self) weakSelf = self;
    NSString *title = [NSString stringWithFormat:
        WQML(@"BROWSER_PASTE_COUNT", @"粘贴 %lu 项"),
        (unsigned long)WQMFilePasteboard.shared.paths.count];
    UIAction *paste = [UIAction actionWithTitle:title
                                          image:[UIImage systemImageNamed:@"doc.on.clipboard"]
                                     identifier:nil handler:^(__unused UIAction *action) {
        [weakSelf pasteStaged];
    }];
    UIAction *clear = [UIAction actionWithTitle:WQML(@"BROWSER_PASTE_CLEAR", @"清除待粘贴")
                                          image:[UIImage systemImageNamed:@"xmark.circle"]
                                     identifier:nil handler:^(__unused UIAction *action) {
        [WQMFilePasteboard.shared clear];
        [weakSelf updateTopBar];
    }];
    return [UIMenu menuWithChildren:@[paste, clear]];
}

- (void)refreshAfterFileOperation
{
    // Sizes above this level changed too; drop every cached level.
    [_cache removeAllObjects];
    [_noAccessCache removeAllObjects];
    [self reloadCurrentLevel];
    [self updateTopBar];
    // A rename, paste or new folder changes what the search should find.
    if (_searchQuery.length) [self runSearch];
}

- (void)pasteStaged
{
    if (!WQMFilePasteboard.shared.hasItems) return;
    NSArray<NSString *> *paths = WQMFilePasteboard.shared.paths;
    BOOL move = WQMFilePasteboard.shared.isMove;
    NSString *directory = [self currentPath];
    if ([self writeRefusedForPath:directory]) {
        [self presentMessage:WQML(@"BROWSER_PASTE_FAILED", @"粘贴失败")
                        body:WQML(@"BROWSER_WRITE_REFUSED", @"这个位置不允许写入。")];
        return;
    }
    if (![WQMFileOperations hasConflictForPaths:paths inDirectory:directory]) {
        [self performPastePaths:paths move:move policy:WQMFileConflictReplace];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_CONFLICT_TITLE", @"已有同名项目")
                         message:WQML(@"BROWSER_CONFLICT_MESSAGE",
                                      @"目标文件夹里已有同名项目。覆盖会先把新内容完整复制好再替换，失败时原项目保留。")
                  preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CONFLICT_REPLACE", @"覆盖")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf performPastePaths:paths move:move policy:WQMFileConflictReplace];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CONFLICT_KEEP_BOTH", @"保留两份")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf performPastePaths:paths move:move policy:WQMFileConflictKeepBoth];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CONFLICT_SKIP", @"跳过同名")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf performPastePaths:paths move:move policy:WQMFileConflictSkip];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    alert.popoverPresentationController.sourceView = self.view;
    alert.popoverPresentationController.sourceRect = self.view.bounds;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performPastePaths:(NSArray<NSString *> *)paths
                     move:(BOOL)move
                   policy:(WQMFileConflictPolicy)policy
{
    NSString *title = move ? WQML(@"BROWSER_MOVING", @"正在移动…")
                           : WQML(@"BROWSER_COPYING", @"正在复制…");
    if (![WQMLongOperationBanner startOperationWithTitle:title status:nil cancelHandler:nil]) return;
    NSString *directory = [self currentPath];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *borrowed = [NSMutableArray array];
        if (wq_grant_acquire(directory)) [borrowed addObject:directory];
        for (NSString *source in paths) {
            if (wq_grant_acquire(source)) [borrowed addObject:source];
        }
        NSUInteger skipped = 0;
        NSString *failure = nil;
        NSUInteger landed = [WQMFileOperations transferPaths:paths
                                                 toDirectory:directory
                                                        move:move
                                                      policy:policy
                                                     skipped:&skipped
                                                       error:&failure];
        for (NSString *path in borrowed) wq_grant_release(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (landed == paths.count) [WQMFilePasteboard.shared clear];
            [self refreshAfterFileOperation];
            if (failure || landed + skipped < paths.count) {
                NSString *body = [NSString stringWithFormat:
                    WQML(@"BROWSER_PASTE_PARTIAL", @"完成 %lu 项，跳过 %lu 项。%@"),
                    (unsigned long)landed, (unsigned long)skipped, failure ?: @""];
                [self presentMessage:WQML(@"BROWSER_PASTE_FAILED", @"粘贴失败") body:body];
            } else if (landed == paths.count) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_PASTED", @"已粘贴")];
            }
        });
    });
}

- (void)promptRenamePath:(NSString *)path name:(NSString *)name
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_RENAME", @"重命名")
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = name;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_RENAME_CONFIRM", @"确定")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf renamePath:path toName:alert.textFields.firstObject.text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)renamePath:(NSString *)path toName:(NSString *)name
{
    if (![WQMFileOperations validName:name] || [self writeRefusedForPath:path]) {
        [self presentMessage:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                        body:WQML(@"BROWSER_NAME_INVALID", @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
        return;
    }
    // The item's own folder: a search result can live below this level.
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
            [self refreshAfterFileOperation];
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_RENAMED", @"已重命名")];
            } else {
                [self presentMessage:WQML(@"BROWSER_RENAME_FAILED", @"重命名失败")
                                body:failure ?: WQML(@"BROWSER_NAME_INVALID",
                                    @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
            }
        });
    });
}

- (void)promptNewFolder
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_NEW_FOLDER", @"新建文件夹")
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = WQML(@"BROWSER_NEW_FOLDER_PLACEHOLDER", @"文件夹名称");
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_NEW_FOLDER_CONFIRM", @"创建")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf createFolderNamed:alert.textFields.firstObject.text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)createFolderNamed:(NSString *)name
{
    NSString *directory = [self currentPath];
    if (![WQMFileOperations validName:name] || [self writeRefusedForPath:directory]) {
        [self presentMessage:WQML(@"BROWSER_NEW_FOLDER_FAILED", @"新建文件夹失败")
                        body:WQML(@"BROWSER_NAME_INVALID", @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(directory);
        NSString *failure = nil;
        BOOL ok = [WQMFileOperations createFolderNamed:name inDirectory:directory error:&failure];
        if (borrowed) wq_grant_release(directory);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self refreshAfterFileOperation];
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"BROWSER_NEW_FOLDER_DONE", @"已新建文件夹")];
            } else {
                [self presentMessage:WQML(@"BROWSER_NEW_FOLDER_FAILED", @"新建文件夹失败")
                                body:failure ?: WQML(@"BROWSER_NAME_INVALID",
                                    @"名字不能是空的，也不能包含「/」，同名项目已存在时也不会覆盖。")];
            }
        });
    });
}

#pragma mark - Swipe actions

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
        trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    // Selected rows already have the action bar; a swipe there would be ambiguous.
    if (_picking) return nil;
    NSArray<NSDictionary<NSString *, id> *> *rows = [self rows];
    if ((NSUInteger)indexPath.row >= rows.count) return nil;
    NSDictionary *child = rows[(NSUInteger)indexPath.row];
    BOOL directory = [child[WQChildIsDirectoryKey] boolValue];
    NSString *path = [self pathForChild:child];

    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:nil
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        completion(YES);
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self confirmDeletionOfChildren:@[child]];
    }];
    delete.image = [UIImage systemImageNamed:@"trash"];

    NSMutableArray<UIContextualAction *> *actions = _readOnly
        ? [NSMutableArray new] : [NSMutableArray arrayWithObject:delete];
    if (!directory) {
        UIContextualAction *exportAction = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:WQML(@"LENS_EXPORT", @"导出")
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [WQMFileExport exportPaths:@[path] from:self completion:nil];
        }];
        exportAction.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
        [actions insertObject:exportAction atIndex:0];
    }

    if (!actions.count) return nil;
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:actions];
    // Deleting a whole folder by accident must never be one careless swipe away.
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

- (void)tapHaptic
{
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
}

#pragma mark - Table

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
    if (_picking) return nil;
    NSArray<NSDictionary<NSString *, id> *> *rows = [self rows];
    if ((NSUInteger)indexPath.row >= rows.count) return nil;
    NSDictionary<NSString *, id> *child = rows[(NSUInteger)indexPath.row];
    if (![child[WQChildNameKey] length]) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [weakSelf menuForChild:child];
    }];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)[self rows].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMLensCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell" forIndexPath:indexPath];
    NSDictionary *child = [self rows][(NSUInteger)indexPath.row];
    BOOL directory = [child[WQChildIsDirectoryKey] boolValue];
    NSString *relative = child[@"WQMRelativePath"];
    // A search row says where it lives; its folder size was not measured
    // by the walk, so a folder shows no byte count there.
    NSString *subtitle = relative.length
        ? [NSString stringWithFormat:@"%@\n%@",
           directory ? WQML(@"BROWSER_FOLDER", @"文件夹")
                     : WQMFormatBytes([child[WQChildBytesKey] unsignedLongLongValue]),
           relative]
        : [NSString stringWithFormat:@"%@%@",
           WQMFormatBytes([child[WQChildBytesKey] unsignedLongLongValue]),
           directory ? WQML(@"LENS_FOLDER", @" · 文件夹") : @""];
    BOOL noAccess = child[@"WQMNoAccess"]
        ? [child[@"WQMNoAccess"] boolValue]
        : [_noAccessCache[[self currentPath]] containsObject:child[WQChildNameKey]];
    [cell configureTitle:child[WQChildNameKey] subtitle:subtitle
               directory:directory noAccess:noAccess];
    [cell setPicking:_picking picked:[_picked containsIndex:(NSUInteger)indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_picking) {
        if ([_picked containsIndex:(NSUInteger)indexPath.row]) {
            [_picked removeIndex:(NSUInteger)indexPath.row];
        } else {
            [_picked addIndex:(NSUInteger)indexPath.row];
        }
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self tapHaptic];
        [self updateActionBar];
        return;
    }
    NSDictionary *child = [self rows][(NSUInteger)indexPath.row];
    NSString *name = child[WQChildNameKey];
    // An entry without a name cannot be opened or appended to the path stack.
    if (!name.length) return;
    if ([child[WQChildIsDirectoryKey] boolValue]) {
        [self openFolderChild:child];
    } else if (!_readOnly && [WQMExtraTools isZipPath:name]) {
        __weak typeof(self) weakSelf = self;
        [WQMExtraTools extractZipAtPath:[self pathForChild:child] presenter:self
                                refresh:^{ [weakSelf refreshAfterFileOperation]; }];
    } else {
        [self presentFileInfo:[self pathForChild:child] name:name];
    }
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    return [UIView new];
}

@end
