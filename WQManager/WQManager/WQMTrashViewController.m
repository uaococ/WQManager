//
//  WQMTrashViewController.m
//  WQManager
//

#import "WQMTrashViewController.h"
#import "WQMTrashStore.h"
#import "WQMBackupArchiveService.h"
#import "WQMAlertPresenter.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMOperationStore.h"
#import "WQMDataRefresh.h"
#import "WQMTheme.h"
#import "WQMLanguageManager.h"
#import "WQAccess.h"
#import "WQMLongOperationBanner.h"
#import "WQMFileAccessMark.h"

// 历史页按「还原文件 · App 名」展示，回收站只存了 Bundle ID，
// 所以这里用索引缓存把显示名补回来；缓存里没有就退回 Bundle ID。
static NSString *WQMTrashAppName(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return @"";
    for (WQMAppModel *app in [WQMAppCache load].apps) {
        if ([app.bundleIdentifier isEqualToString:bundleIdentifier] && app.displayName.length) {
            return app.displayName;
        }
    }
    return bundleIdentifier;
}

#import <unistd.h>

static NSString *WQMTrashBytes(unsigned long long bytes)
{
    // The same sizes as everywhere else, in the app's language.
    return WQMFormatBytes(bytes);
}


/// The path inside its app's container, for the source line:
/// "/Documents/InputFile". The container prefix (…/Data/Application/<UUID>)
/// says nothing the app name does not, so it is left out.
static NSString *WQMTrashInnerPath(WQMTrashItem *item, WQMTrashSession *session)
{
    NSString *original = item.originalPath.stringByStandardizingPath;
    NSString *container = item.containerPath.stringByStandardizingPath;
    if (original.length && container.length &&
        [original hasPrefix:[container stringByAppendingString:@"/"]]) {
        NSString *inner = [original substringFromIndex:container.length];
        return inner.stringByDeletingLastPathComponent.length
            ? inner.stringByDeletingLastPathComponent : @"/";
    }
    if (original.length) {
        NSArray<NSString *> *parts = original.pathComponents;
        for (NSUInteger i = 0; i + 2 < parts.count; i++) {
            BOOL marker = ([parts[i] isEqualToString:@"Data"] || [parts[i] isEqualToString:@"Bundle"]) &&
                          [parts[i + 1] isEqualToString:@"Application"];
            BOOL shared = [parts[i] isEqualToString:@"Shared"] &&
                          [parts[i + 1] isEqualToString:@"AppGroup"];
            if (marker || shared) {
                NSArray<NSString *> *rest = [parts subarrayWithRange:
                    NSMakeRange(i + 3, parts.count - (i + 3))];
                if (rest.count <= 1) return @"/";
                return [@"/" stringByAppendingString:
                    [[rest subarrayWithRange:NSMakeRange(0, rest.count - 1)]
                        componentsJoinedByString:@"/"]];
            }
        }
    }
    NSString *source = session.sourcePath.lastPathComponent;
    return source.length ? [@"/" stringByAppendingString:source] : @"";
}

/// "来自 LCSign /Documents/InputFile": which app, and where inside it.
static NSString *WQMTrashSourceText(WQMTrashItem *item, WQMTrashSession *session)
{
    NSString *from = WQML(@"LENS_TRASH_SOURCE", @"来自");
    if (item.isBackup) {
        NSString *folder = session.sourcePath.lastPathComponent;
        return folder.length
            ? [NSString stringWithFormat:@"%@ WQManager /%@", from, folder]
            : [NSString stringWithFormat:@"%@ WQManager", from];
    }
    NSString *bundleIdentifier = item.bundleIdentifier.length
        ? item.bundleIdentifier : item.owners.firstObject;
    NSString *appName = bundleIdentifier.length ? WQMTrashAppName(bundleIdentifier) : @"";
    NSString *inner = WQMTrashInnerPath(item, session);
    if (!appName.length && !inner.length) {
        return [NSString stringWithFormat:@"%@ %@", from,
                WQML(@"LENS_TRASH_UNKNOWN_SOURCE", @"原位置未知")];
    }
    if (!appName.length) return [NSString stringWithFormat:@"%@ %@", from, inner];
    if (!inner.length) return [NSString stringWithFormat:@"%@ %@", from, appName];
    return [NSString stringWithFormat:@"%@ %@ %@", from, appName, inner];
}


/// One trash row: a white rounded card holding icon + three text lines.
/// Built like the home app rows (own subviews, full constraint chain from
/// contentView through card and stack to the labels) so automatic row
/// height has an unambiguous height to measure. The previous version put
/// a bare card view into a stock subtitle cell: the card pinned all four
/// edges but carried no intrinsic height, the stock labels' internal
/// constraints lost to it, and every row collapsed onto the next.
@interface WQMTrashCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@end

@implementation WQMTrashCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *card = [UIView new];
        card.backgroundColor = WQMTheme.surfaceColor;
        card.layer.cornerRadius = 30;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.userInteractionEnabled = NO;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:card];

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_iconView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];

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


        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, texts]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 12;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:row];

        // Card inset 5 top/bottom (10 between cards, like the home app
        // list) and 16 on each side; the row pinned inside the card with
        // real padding, so contentView height = 5 + 14 + text + 14 + 5.
        [NSLayoutConstraint activateConstraints:@[
            [card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
            [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
            [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
            [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
            [_iconView.widthAnchor constraintEqualToConstant:24],
            [_iconView.heightAnchor constraintEqualToConstant:24],
        ]];
    }
    return self;
}

@end

@interface WQMTrashViewController ()

@property (nonatomic, copy) NSArray<WQMTrashSession *> *sessions;
/// One row per item, sessions flattened in order; the session each row
/// belongs to, for its date and source.
@property (nonatomic, copy) NSArray<WQMTrashItem *> *rows;
@property (nonatomic, copy) NSArray<WQMTrashSession *> *rowSessions;
@property (nonatomic, strong) UIView *emptyView;

@end

@implementation WQMTrashViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"LENS_TRASH_TITLE", @"回收站");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorColor = WQMTheme.separatorColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 96;
    [self.tableView registerClass:WQMTrashCell.class forCellReuseIdentifier:@"trash"];
    // Plain style with one section, like the home app list: each card
    // leaves 5 above and 5 below itself, so cards sit 10 apart. Grouped
    // style enforces its own section spacing (measured 35 between cards
    // on device) no matter what the header height says. The first card
    // sits the shared Settings large-title distance below the title:
    // the card's own 5pt top inset is the offset.
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 16, 0);
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 5);
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"LENS_TRASH_CLEAR", @"清空")
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(clearTapped)];
    [self buildEmptyView];
    // 别的页面（文件浏览删除、记录页还原）也会改回收站，跟着通知刷新，
    // 不要等用户切走再切回来才看到新内容。
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];
    [self reloadTrash];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    if (!self.viewIfLoaded.window) return;
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record]
        : [WQMDataRefreshPlan planForRecord:nil];
    if (!(plan.scope & WQMDataRefreshScopeTrash)) return;
    // This page's own restore already took the row out with animation;
    // reloading here would snap the table mid-animation. A restore
    // finishing while this page is on top can only be its own.
    if ([record isKindOfClass:WQMOperationRecord.class] &&
        ((WQMOperationRecord *)record).kind == WQMOperationKindRestoreFiles &&
        self.navigationController.topViewController == self &&
        !self.presentedViewController) return;
    [self reloadTrash];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadTrash];
}

- (void)buildEmptyView
{
    UILabel *label = [UILabel new];
    label.text = WQML(@"LENS_TRASH_EMPTY_SUB", @"从文件浏览删除的文件会先放在这里，可以随时还原。");
    label.textColor = WQMTheme.textSecondaryColor;
    label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *icon = [UIImageView new];
    icon.image = [UIImage systemImageNamed:@"trash"
                         withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:34
                                                                                          weight:UIImageSymbolWeightRegular]];
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [UIStackView new];
    [stack addArrangedSubview:icon];
    [stack addArrangedSubview:label];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    // A UITableViewController's view *is* the table, so the empty state has to
    // live in backgroundView — hiding the table would hide it too.
    UIView *container = [[UIView alloc] initWithFrame:self.tableView.bounds];
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:container.centerYAnchor constant:-40],
        [label.widthAnchor constraintLessThanOrEqualToConstant:280],
    ]];
    self.emptyView = container;
    self.tableView.backgroundView = container;
}

- (void)reloadTrash
{
    self.sessions = [WQMTrashStore sessions];
    NSMutableArray<WQMTrashItem *> *rows = [NSMutableArray new];
    NSMutableArray<WQMTrashSession *> *rowSessions = [NSMutableArray new];
    for (WQMTrashSession *session in self.sessions) {
        for (WQMTrashItem *item in session.items) {
            [rows addObject:item];
            [rowSessions addObject:session];
        }
    }
    self.rows = rows;
    self.rowSessions = rowSessions;
    BOOL empty = self.rows.count == 0;
    self.emptyView.hidden = !empty;
    self.navigationItem.rightBarButtonItem.enabled = !empty;
    [self.tableView reloadData];
}

/// Reload after items left the trash from this page: the rows that are
/// gone leave with the system delete animation and the rows below
/// slide up, instead of a whole-table reload that drops the row and
/// snaps the rest into the gap. Falls back to a plain reload when
/// what is on screen no longer matches the old rows.
- (void)reloadTrashRemovingPaths:(NSSet<NSString *> *)removedPaths
{
    NSArray<WQMTrashItem *> *previous = self.rows;
    NSMutableArray<NSIndexPath *> *deleted = [NSMutableArray new];
    for (NSUInteger i = 0; i < previous.count; i++) {
        if ([removedPaths containsObject:previous[i].path ?: @""])
            [deleted addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
    }
    self.sessions = [WQMTrashStore sessions];
    NSMutableArray<WQMTrashItem *> *rows = [NSMutableArray new];
    NSMutableArray<WQMTrashSession *> *rowSessions = [NSMutableArray new];
    for (WQMTrashSession *session in self.sessions) {
        for (WQMTrashItem *item in session.items) {
            [rows addObject:item];
            [rowSessions addObject:session];
        }
    }
    BOOL matches = deleted.count &&
        [self.tableView numberOfRowsInSection:0] == (NSInteger)previous.count &&
        rows.count + deleted.count == previous.count;
    if (matches) {
        NSMutableArray<NSString *> *keptPaths = [NSMutableArray new];
        for (WQMTrashItem *item in previous)
            if (![removedPaths containsObject:item.path ?: @""])
                [keptPaths addObject:item.path ?: @""];
        NSMutableArray<NSString *> *newPaths = [NSMutableArray new];
        for (WQMTrashItem *item in rows) [newPaths addObject:item.path ?: @""];
        matches = [keptPaths isEqualToArray:newPaths];
    }
    self.rows = rows;
    self.rowSessions = rowSessions;
    BOOL empty = self.rows.count == 0;
    self.emptyView.hidden = !empty;
    self.navigationItem.rightBarButtonItem.enabled = !empty;
    if (!matches) {
        [self.tableView reloadData];
        return;
    }
    void (^update)(void) = ^{
        [self.tableView deleteRowsAtIndexPaths:deleted
                              withRowAnimation:UITableViewRowAnimationFade];
    };
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{
            [self.tableView performBatchUpdates:update completion:nil];
        }];
    } else {
        [self.tableView performBatchUpdates:update completion:nil];
    }
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMTrashCell *cell = [tableView dequeueReusableCellWithIdentifier:@"trash" forIndexPath:indexPath];
    WQMTrashItem *item = self.rows[(NSUInteger)indexPath.row];
    WQMTrashSession *session = self.rowSessions[(NSUInteger)indexPath.row];
    // Trash items live in our own storage, so access(2) needs no grant.
    BOOL noAccess = WQMPathHasNoAccess(item.path, item.directory);
    BOOL readOnly = !noAccess && !item.directory && WQMPathIsReadOnly(item.path);
    cell.nameLabel.text = item.name;
    cell.nameLabel.textColor = noAccess ? WQMTheme.textSecondaryColor : WQMTheme.textPrimaryColor;
    NSString *when = session.createdAt
        ? [[WQMLanguageManager sharedManager] formattedDate:session.createdAt template:nil
                                                    format:WQML(@"LENS_TRASH_DATE_FORMAT", @"M月d日 HH:mm")]
        : @"";
    NSString *sizeLine = when.length
        ? [NSString stringWithFormat:@"%@ · %@", WQMTrashBytes(item.bytes), when]
        : WQMTrashBytes(item.bytes);
    sizeLine = WQMSubtitleWithAccessMark(sizeLine, noAccess, readOnly);
    NSMutableAttributedString *detail = [[NSMutableAttributedString alloc]
        initWithString:sizeLine
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13],
                         NSForegroundColorAttributeName: WQMTheme.textSecondaryColor}];
    [detail appendAttributedString:[[NSAttributedString alloc]
        initWithString:[@"\n" stringByAppendingString:WQMTrashSourceText(item, session)]
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:12.5],
                         NSForegroundColorAttributeName: UIColor.tertiaryLabelColor}]];
    cell.detailLabel.attributedText = detail;
    cell.iconView.image = [UIImage systemImageNamed:item.isBackup ? @"archivebox.fill"
        : item.directory ? @"folder.fill" : @"doc.fill"];
    cell.iconView.tintColor = noAccess ? WQMTheme.textSecondaryColor
        : item.directory ? [UIColor colorWithRed:0.16 green:0.62 blue:1.0 alpha:1.0]
        : WQMTheme.textSecondaryColor;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"trash.item.%ld.0",
                                     (long)indexPath.row];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    // No tap pop-up: restoring and deleting live on the long-press menu
    // and the swipe actions, like the file browser rows.
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

- (nullable WQMTrashItem *)itemAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)self.rows.count) return nil;
    return self.rows[(NSUInteger)indexPath.row];
}

/// Permanent deletion, exactly as the old tap sheet did it: no second
/// confirmation, a message only when the item could not be removed.
- (void)deleteItem:(WQMTrashItem *)item
{
    BOOL removed = [WQMTrashStore removeItem:item];
    if (removed) [self reloadTrashRemovingPaths:[NSSet setWithObject:item.path ?: @""]];
    else [self reloadTrash];
    if (removed) {
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_DELETED", @"已删除")];
    } else {
        [self presentMessage:WQML(@"LENS_TRASH_DELETE", @"从回收站删除")
                        body:WQML(@"LENS_TRASH_DELETE_FAILED", @"无法删除，这个项目仍在回收站里。")];
    }
}

/// Long press: 还原 / 删除, the same two actions as the swipe.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    WQMTrashItem *item = [self itemAtIndexPath:indexPath];
    if (!item) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        UIAction *restore = [UIAction actionWithTitle:WQML(@"LENS_TRASH_RESTORE", @"还原")
                                                image:[UIImage systemImageNamed:@"arrow.uturn.backward"]
                                           identifier:nil
                                              handler:^(__unused UIAction *action) {
            [weakSelf restoreItem:item];
        }];
        if (!item.originalPath.length && !item.isBackup) restore.attributes = UIMenuElementAttributesDisabled;
        UIAction *remove = [UIAction actionWithTitle:WQML(@"LENS_DELETE", @"删除")
                                               image:[UIImage systemImageNamed:@"trash"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf deleteItem:item];
        }];
        remove.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithChildren:@[restore, remove]];
    }];
}

/// The card is inset inside a clear cell; clip the long-press preview to
/// the card itself so no second, larger backing shows behind it.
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
    if (!cell) return nil;
    [cell layoutIfNeeded];
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    parameters.visiblePath = [UIBezierPath
        bezierPathWithRoundedRect:CGRectInset(cell.bounds, 16, 5) cornerRadius:30];
    return [[UITargetedPreview alloc] initWithView:cell parameters:parameters];
}

/// Swipe left: 删除 at the edge, 还原 beside it.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMTrashItem *item = [self itemAtIndexPath:indexPath];
    if (!item) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:nil
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        completion(YES);
        [weakSelf deleteItem:item];
    }];
    remove.image = [UIImage systemImageNamed:@"trash"];
    NSMutableArray<UIContextualAction *> *actions = [NSMutableArray arrayWithObject:remove];
    if (item.originalPath.length || item.isBackup) {
        UIContextualAction *restore = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:nil
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [weakSelf restoreItem:item];
        }];
        restore.image = [UIImage systemImageNamed:@"arrow.uturn.backward"];
        restore.backgroundColor = WQMTheme.highlightColor;
        [actions addObject:restore];
    }
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:actions];
    // Deleting for good must never be one careless full swipe away.
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

- (void)restoreItem:(WQMTrashItem *)item
{
    if (item.isBackup) {
        [self restoreBackupItem:item];
        return;
    }
    if (item.containerPath.length) {
        [self performRestoreOfItem:item];
        return;
    }
    // Older records (and items whose container was never recorded) cannot prove
    // the destination is still the same app's folder. Say so and let the user decide.
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"LENS_TRASH_LEGACY_TITLE", @"无法核对原位置")
                         message:[NSString stringWithFormat:WQML(@"LENS_TRASH_LEGACY_MESSAGE",
                                  @"这条记录没有保存原容器的身份信息，WQManager 无法确认原位置仍属于同一个 App。仍要还原到「%@」吗？"),
                                  item.originalPath ?: @""]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_LEGACY_CONFIRM", @"仍要还原")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf performRestoreOfItem:item];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// A whole backup goes back into the library (its registry row with it);
/// no app needs closing for that.
- (void)restoreBackupItem:(WQMTrashItem *)item
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"LENS_TRASH_RESTORING", @"正在还原…")
                                                  status:nil cancelHandler:nil]) return;
    WQMOperationRecord *operation = [WQMOperationStore
        beginOperation:WQMOperationKindRestoreFiles
      bundleIdentifier:(item.bundleIdentifier ?: @"")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ok = [WQMBackupArchiveService restoreTrashedBackup:item error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            if (ok) [self reloadTrashRemovingPaths:[NSSet setWithObject:item.path ?: @""]];
            else [self reloadTrash];
            operation.status = ok ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            [WQMOperationStore updateRecord:operation];
            if (ok) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESTORED", @"已还原")];
            } else {
                [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                                body:error.localizedDescription
                                    ?: WQML(@"LENS_TRASH_RESTORE_FAILED", @"无法还原这个项目。")];
            }
        });
    });
}

/// Apps that must be closed before the item goes back.
- (NSArray<NSString *> *)runningCheckIdentifiersForItem:(WQMTrashItem *)item
{
    if (item.owners) return item.owners;
    // Records without an owner list come from one app's container (duplicate
    // cleanup), whose bundle id is the container identifier.
    return item.bundleIdentifier.length ? @[item.bundleIdentifier] : @[];
}

- (void)performRestoreOfItem:(WQMTrashItem *)item
{
    // An app seen running stops the restore. No app-closed prompt for one
    // that could not be checked: unknown counts as closed.
    for (NSString *bundleIdentifier in [self runningCheckIdentifiersForItem:item]) {
        if (!bundleIdentifier.length) continue;
        if (wq_app_run_state(bundleIdentifier) == WQAppRunStateRunning) {
            [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                            body:WQML(@"LENS_TRASH_RESTORE_RUNNING", @"相关 App 正在运行。请先在多任务界面完全关闭它，再还原。")];
            return;
        }
    }
    [self restoreItemNow:item];
}

- (void)restoreItemNow:(WQMTrashItem *)item
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"LENS_TRASH_RESTORING", @"正在还原…")
                                                  status:nil cancelHandler:nil]) return;
    BOOL containerBorrowed = NO;
    if (item.containerPath.length) {
        containerBorrowed = wq_grant_acquire(item.containerPath);
        if (!containerBorrowed) {
            [WQMLongOperationBanner.shared hide];
            [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                            body:WQML(@"LENS_TRASH_RESTORE_CHANGED", @"原来的容器已被替换或无法访问，没有还原。")];
            return;
        }
        if (item.bundleIdentifier.length &&
            ![wq_container_label(item.containerPath) isEqual:item.bundleIdentifier]) {
            wq_grant_release(item.containerPath);
            [WQMLongOperationBanner.shared hide];
            [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                            body:WQML(@"LENS_TRASH_RESTORE_CHANGED", @"原来的容器已被替换或无法访问，没有还原。")];
            return;
        }
    }
    NSError *error = nil;
    // 还原就是把文件写回容器，和「删除文件」一样要留一条历史记录：
    // 用户能在记录页看到自己还原了什么，应用页的体积也会因此重扫。
    WQMOperationRecord *operation = [WQMOperationStore
        beginOperation:WQMOperationKindRestoreFiles
      bundleIdentifier:(item.bundleIdentifier ?: @"")];
    BOOL ok = [WQMTrashStore restoreItem:item error:&error];
    if (containerBorrowed) wq_grant_release(item.containerPath);
    [WQMLongOperationBanner.shared hide];
    if (ok) [self reloadTrashRemovingPaths:[NSSet setWithObject:item.path ?: @""]];
    else [self reloadTrash];
    if (ok) {
        operation.status = WQMOperationStatusSuccess;
        [WQMOperationStore updateRecord:operation];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_RESTORED", @"已还原")];
        return;
    }
    NSString *reason;
    switch ((WQMTrashRestoreError)error.code) {
        case WQMTrashRestoreErrorDestinationExists:
            reason = WQML(@"LENS_TRASH_RESTORE_CONFLICT", @"原位置已有同名文件，未覆盖。");
            break;
        case WQMTrashRestoreErrorContainerChanged:
            reason = WQML(@"LENS_TRASH_RESTORE_CHANGED", @"原来的容器已被替换或无法访问，没有还原。");
            break;
        case WQMTrashRestoreErrorDestinationFolderUnavailable:
            reason = WQML(@"LENS_TRASH_RESTORE_NO_FOLDER",
                          @"原来的文件夹已不存在，或途经的文件夹是链接。WQManager 不会自动重建已删除的文件夹，没有还原。");
            break;
        default:
            reason = WQML(@"LENS_TRASH_RESTORE_FAILED", @"无法还原这个项目。");
            break;
    }
    operation.status = WQMOperationStatusFailure;
    [WQMOperationStore updateRecord:operation];
    [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败") body:reason];
}

- (void)clearTapped
{
    unsigned long long bytes = [WQMTrashStore totalBytes];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"LENS_TRASH_CLEAR_TITLE", @"清空回收站？")
                         message:[NSString stringWithFormat:
                                  WQML(@"LENS_TRASH_CLEAR_MESSAGE", @"将永久删除 %@，此操作无法撤销。"),
                                  WQMTrashBytes(bytes)]
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_CLEAR", @"清空")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        NSMutableSet<NSString *> *allPaths = [NSMutableSet new];
        for (WQMTrashItem *item in self.rows) [allPaths addObject:item.path ?: @""];
        BOOL emptied = [WQMTrashStore emptyAll];
        if (emptied) [self reloadTrashRemovingPaths:allPaths];
        else [self reloadTrash];
        if (emptied) {
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [WQMAlertPresenter showToast:WQML(@"LENS_TRASH_EMPTIED", @"回收站已清空")];
        } else {
            [self presentMessage:WQML(@"LENS_TRASH_CLEAR", @"清空")
                            body:WQML(@"LENS_TRASH_CLEAR_FAILED", @"部分项目无法删除，仍在回收站里。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    alert.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:alert animated:YES completion:nil];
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
