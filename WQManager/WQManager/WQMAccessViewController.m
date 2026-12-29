#import "WQMAccessViewController.h"
#import "WQMAlertPresenter.h"
#import "WQMExtraTools.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"


/// The paste/clear rows, styled like the Settings first level: a small
/// symbol centred in a disc, then the title. The card here is white
/// (surface), so the disc takes the soft grey the Settings rows use,
/// where the Settings disc is white on that grey.
@interface WQMAccessActionCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color;
@end

@implementation WQMAccessActionCell {
    UIImageView *_icon;
    UILabel *_titleLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMTheme.surfaceColor;
        UIView *pressed = [UIView new];
        pressed.backgroundColor = UIColor.tertiarySystemFillColor;
        self.selectedBackgroundView = pressed;
        self.separatorInset = UIEdgeInsetsMake(0, 58, 0, 14);

        UIView *disc = WQMMakeSymbolDisc(36, WQMSoftFillColor(), nil, 15,
                                         UIImageSymbolWeightMedium, &_icon);
        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.numberOfLines = 0;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, _titleLabel]];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        NSLayoutConstraint *height = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:50];
        height.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [stack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:7],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-7],
            height,
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color
{
    _titleLabel.text = title;
    _titleLabel.textColor = color;
    _icon.image = [UIImage systemImageNamed:symbol];
    _icon.tintColor = color;
}

@end

@implementation WQMAccessViewController {
    BOOL _checking;
    NSUInteger _checkGeneration;
    BOOL _hasAppeared;
    BOOL _leftPage;
}
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TOKEN_TITLE", @"令牌 Token");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    WQMSettingsApplyLargeTitleTopSpacing(self.tableView, 16);
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
}
- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // A cancelled interactive pop fires viewWillAppear again although
    // the page never left; re-checking then makes the path card's batch
    // update deform its corners as the page settles. Only a first entry
    // or a return after truly leaving re-checks.
    if (_hasAppeared && !_leftPage) return;
    _leftPage = NO;
    // Every entry re-consumes the saved tokens from scratch; never show
    // the previous entry's saved state while refreshing.
    _checking = YES;
    NSUInteger generation = ++_checkGeneration;
    [self applyCurrentState];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [WQMExtraTools consumeSavedTokens];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_checkGeneration) return;
            self->_checking = NO;
            [self applyCurrentState];
        });
    });
}
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    _hasAppeared = YES;
}
- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    _leftPage = YES;
}
// Update in place: section 0 keeps its row count, so visible cells are
// reconfigured directly; only section 1 changes row count (checking row ->
// one row per activated path), handled with a local batch update. A
// whole-table reloadData re-lays-out the table and the card jumps.
- (void)applyCurrentState
{
    if (!_hasAppeared) {
        // First entry: the table has not been laid out yet.
        [self.tableView reloadData];
        return;
    }
    NSInteger oldRows = [self.tableView numberOfRowsInSection:1];
    NSInteger newRows = [self tableView:self.tableView numberOfRowsInSection:1];
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.section == 1) continue;
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        if (cell) [self configureCell:cell indexPath:indexPath];
    }
    // No animation: the row-count change must not deform the grouped
    // card's corners while a transition is settling.
    [UIView performWithoutAnimation:^{
    [self.tableView performBatchUpdates:^{
        if (newRows > oldRows) {
            NSMutableArray<NSIndexPath *> *insert = [NSMutableArray array];
            for (NSInteger row = oldRows; row < newRows; row++)
                [insert addObject:[NSIndexPath indexPathForRow:row inSection:1]];
            [self.tableView insertRowsAtIndexPaths:insert
                                  withRowAnimation:UITableViewRowAnimationNone];
        } else if (newRows < oldRows) {
            NSMutableArray<NSIndexPath *> *remove = [NSMutableArray array];
            for (NSInteger row = newRows; row < oldRows; row++)
                [remove addObject:[NSIndexPath indexPathForRow:row inSection:1]];
            [self.tableView deleteRowsAtIndexPaths:remove
                                  withRowAnimation:UITableViewRowAnimationNone];
        }
        NSMutableArray<NSIndexPath *> *reload = [NSMutableArray array];
        for (NSInteger row = 0; row < MIN(oldRows, newRows); row++)
            [reload addObject:[NSIndexPath indexPathForRow:row inSection:1]];
        if (reload.count)
            [self.tableView reloadRowsAtIndexPaths:reload
                                  withRowAnimation:UITableViewRowAnimationNone];
    } completion:nil];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 2;
    if (_checking) return 1;
    NSUInteger roots = [WQMExtraTools tokenCoveredRoots].count;
    return roots ? (NSInteger)roots : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return section == 1 ? WQML(@"SANDBOX_TOKEN_COVERED", @"Token 激活路径") : nil;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 0 || _checking) return;
    if (indexPath.row == 0) {
        if ([WQMExtraTools savedTokenCount] > 0) return;
        NSUInteger ok = [WQMExtraTools importTokensFromPasteboard];
        [self applyCurrentState];
        if (ok) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:ok
            ? WQML(@"SANDBOX_TOKEN_IMPORTED", @"已导入 Token")
            : WQML(@"SANDBOX_TOKEN_IMPORT_FAILED", @"导入失败")];
    } else if ([WQMExtraTools savedTokenCount] > 0) {
        [WQMExtraTools clearSavedTokens];
        [self applyCurrentState];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        [WQMAlertPresenter showToast:WQML(@"SANDBOX_TOKEN_CLEARED", @"已清除 Token")];
    }
}
- (void)configureCell:(UITableViewCell *)cell indexPath:(NSIndexPath *)indexPath
{
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.section == 0) {
        BOOL paste = indexPath.row == 0;
        BOOL enabled = !_checking && (paste ? [WQMExtraTools savedTokenCount] == 0
                             : [WQMExtraTools savedTokenCount] > 0);
        UIColor *color = !enabled ? UIColor.systemGrayColor
            : paste ? UIColor.systemBlueColor : WQMTheme.dangerColor;
        [(WQMAccessActionCell *)cell
            configureWithTitle:paste ? WQML(@"SANDBOX_TOKEN_PASTE", @"从剪贴板粘贴 Token")
                                     : WQML(@"SANDBOX_TOKEN_CLEAR", @"清除已导入的 Token")
                        symbol:paste ? @"doc.on.clipboard" : @"trash"
                         color:color];
        cell.selectionStyle = enabled ? UITableViewCellSelectionStyleDefault
                                      : UITableViewCellSelectionStyleNone;
        return;
    }
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    WQMSettingsStyleListContent(content);
    WQMSettingsApplyMinimumRowHeight(cell);
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    cell.backgroundColor = WQMTheme.surfaceColor;
    if (indexPath.section == 1) {
        if (_checking) {
            content.image = [UIImage systemImageNamed:@"circle"];
            content.imageProperties.tintColor = UIColor.secondaryLabelColor;
            content.textProperties.color = WQMTheme.textSecondaryColor;
            content.text = WQML(@"DETECTING", @"检测中");
            cell.contentConfiguration = content;
            return;
        }
        NSArray<NSString *> *roots = [WQMExtraTools tokenCoveredRoots];
        NSUInteger saved = [WQMExtraTools savedTokenCount];
        content.textProperties.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
        if (roots.count) {
            // One line per activated path, shrinking a little if needed.
            content.textProperties.numberOfLines = 1;
            content.textProperties.adjustsFontSizeToFitWidth = YES;
            content.textProperties.minimumScaleFactor = 0.8;
        }
        content.textProperties.color = WQMTheme.textSecondaryColor;
        if (roots.count) {
            content.text = roots[indexPath.row];
        } else if (saved) {
            content.text = [NSString stringWithFormat:
                WQML(@"SANDBOX_TOKEN_STALE", @"已保存 %lu 个 Token，但未激活（可能已失效），可清除后重新粘贴"),
                (unsigned long)saved];
        } else if ([WQMExtraTools tokenPermissionResidual]) {
            content.text = WQML(@"SANDBOX_TOKEN_RESIDUAL",
                @"已清除保存的 Token；本进程已激活的权限需重启 App 后失效");
        } else {
            content.text = WQML(@"SANDBOX_TOKEN_NOT_IMPORTED", @"尚未导入 Token");
        }
        cell.contentConfiguration = content;
        return;
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSString *identifier = indexPath.section == 0 ? @"accessAction" : @"access";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = indexPath.section == 0
            ? [[WQMAccessActionCell alloc] initWithStyle:UITableViewCellStyleDefault
                                         reuseIdentifier:identifier]
            : [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                     reuseIdentifier:identifier];
    }
    [self configureCell:cell indexPath:indexPath];
    return cell;
}
@end
