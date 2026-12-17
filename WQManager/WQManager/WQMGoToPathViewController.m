//
//  WQMGoToPathViewController.m
//  WQManager
//

#import "WQMGoToPathViewController.h"
#import "WQAccess.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMTheme.h"
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMGoToPathRecentKey = @"WQMGoToPathRecentPaths";
static const NSUInteger kWQMGoToPathRecentLimit = 20;

@interface WQMGoToPathViewController () <UITextFieldDelegate>
@end

@implementation WQMGoToPathViewController {
    void (^_openPath)(NSString *);
    UISearchTextField *_field;
    /// Suggestion rows: @{name, path, directory}.
    NSArray<NSDictionary<NSString *, id> *> *_suggestions;
    NSArray<NSString *> *_recent;
    NSUInteger _suggestionGeneration;
}

- (instancetype)initWithOpenPath:(void (^)(NSString *))openPath
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _openPath = [openPath copy];
        _suggestions = @[];
        _recent = [self loadRecent];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"GO_TO_PATH", @"前往路径");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 82, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"go-to-path.table";
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"go-to-path"];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"GO_TO_PATH_OPEN", @"打开") style:UIBarButtonItemStylePlain
               target:self action:@selector(openTapped)];
    [self buildHeader];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _recent = [self loadRecent];
    [self.tableView reloadData];
}

#pragma mark Header

/// The big field, same shape as the Find Files search field.
- (void)buildHeader
{
    _field = [UISearchTextField new];
    _field.placeholder = @"/var/mobile/…";
    _field.accessibilityIdentifier = @"go-to-path.field";
    _field.font = WQMScaledFont(17, UIFontWeightRegular, UIFontTextStyleBody, 26);
    _field.adjustsFontForContentSizeCategory = YES;
    _field.borderStyle = UITextBorderStyleNone;
    _field.backgroundColor = WQMSoftFillColor();
    _field.layer.cornerRadius = 26;
    _field.layer.cornerCurve = kCACornerCurveContinuous;
    _field.clipsToBounds = YES;
    _field.returnKeyType = UIReturnKeyGo;
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.keyboardType = UIKeyboardTypeURL;
    _field.delegate = self;
    [_field addTarget:self action:@selector(fieldChanged)
     forControlEvents:UIControlEventEditingChanged];
    [_field.heightAnchor constraintEqualToConstant:52].active = YES;
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[_field]];
    wrap.layoutMarginsRelativeArrangement = YES;
    wrap.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(2, 16, 8, 16);
    wrap.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 62);
    self.tableView.tableHeaderView = wrap;
}

#pragma mark Recent paths

- (NSArray<NSString *> *)loadRecent
{
    NSArray *stored = [NSUserDefaults.standardUserDefaults arrayForKey:kWQMGoToPathRecentKey];
    NSMutableArray<NSString *> *recent = [NSMutableArray new];
    for (id item in stored) {
        if ([item isKindOfClass:NSString.class] && [item length]) [recent addObject:item];
    }
    return recent;
}

- (void)saveRecent
{
    [NSUserDefaults.standardUserDefaults setObject:_recent forKey:kWQMGoToPathRecentKey];
}

- (void)recordRecent:(NSString *)path
{
    NSMutableArray<NSString *> *recent = [_recent mutableCopy];
    [recent removeObject:path];
    [recent insertObject:path atIndex:0];
    while (recent.count > kWQMGoToPathRecentLimit) [recent removeLastObject];
    _recent = recent;
    [self saveRecent];
}

- (void)clearRecent
{
    _recent = @[];
    [self saveRecent];
    [self.tableView reloadData];
}

#pragma mark Suggestions

/// The typed text normalized the same way opening normalizes it, but
/// without standardizing away a trailing slash being typed.
- (NSString *)typedPath
{
    NSString *path = [_field.text stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([path hasPrefix:@"file://"]) path = [NSURL URLWithString:path].path ?: path;
    path = path.stringByExpandingTildeInPath;
    if (path.length && ![path hasPrefix:@"/"]) path = [@"/" stringByAppendingString:path];
    return path;
}

- (void)fieldChanged
{
    NSString *typed = [self typedPath];
    NSUInteger generation = ++_suggestionGeneration;
    if (!typed.length) {
        _suggestions = @[];
        [self.tableView reloadData];
        return;
    }
    NSString *parent;
    NSString *prefix;
    if ([typed hasSuffix:@"/"]) {
        parent = typed.length > 1 ? [typed substringToIndex:typed.length - 1] : @"/";
        prefix = @"";
    } else {
        parent = typed.stringByDeletingLastPathComponent;
        if (!parent.length) parent = @"/";
        prefix = typed.lastPathComponent;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Suggestions come from the real folder being typed, under the
        // same grant browsing it would take. No grant, no suggestions —
        // never an error for a folder that simply cannot be listed.
        NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray new];
        BOOL borrowed = wq_grant_acquire(parent);
        NSArray<NSString *> *names = wq_list(parent, NULL);
        for (NSString *name in names) {
            if (prefix.length &&
                [name rangeOfString:prefix
                            options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) {
                continue;
            }
            NSString *path = [parent stringByAppendingPathComponent:name];
            // Plain lstat under the parent's borrow, never wq_stat: that
            // retries a grant query per denied entry, so listing a whole
            // folder (empty prefix after "/") could stall on entries that
            // cannot be read. Unreadable entries are simply not shown.
            struct stat st;
            if (lstat(path.fileSystemRepresentation, &st) != 0) continue;
            BOOL directory = S_ISDIR(st.st_mode);
            if (!directory && !S_ISREG(st.st_mode)) continue;
            // Readable entries only: what cannot be read is not shown.
            if (access(path.fileSystemRepresentation,
                       directory ? (R_OK | X_OK) : R_OK) != 0) continue;
            [rows addObject:@{@"name": name, @"path": path, @"directory": @(directory),
                              @"matchLength": @(prefix.length)}];
        }
        if (borrowed) wq_grant_release(parent);
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL aDir = [a[@"directory"] boolValue];
            BOOL bDir = [b[@"directory"] boolValue];
            if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedStandardCompare:b[@"name"]];
        }];
        // Every readable entry is listed, folders first; no cap.
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_suggestionGeneration) return;
            self->_suggestions = rows;
            [self.tableView reloadData];
        });
    });
}

#pragma mark Opening

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [self openTapped];
    return YES;
}

- (void)openTapped
{
    [self openPath:[self typedPath]];
}

/// Validates before recording/opening, so a mistyped path never lands
/// in 最近路径. The caller's routing re-checks and reports.
- (void)openPath:(NSString *)rawPath
{
    NSString *path = rawPath.stringByStandardizingPath;
    if (!path.length) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL borrowed = wq_grant_acquire(path);
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        BOOL isDirectory = exists && S_ISDIR(st.st_mode);
        BOOL readable = !isDirectory || wq_list(path, NULL) != nil;
        if (borrowed) wq_grant_release(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (!exists) {
                [self presentMessage:WQML(@"GO_TO_PATH_NOT_FOUND", @"路径不存在") body:path];
                return;
            }
            if (!readable) {
                [self presentMessage:WQML(@"GO_TO_PATH_UNREADABLE", @"无法读取这个路径") body:path];
                return;
            }
            [self recordRecent:path];
            if (self->_openPath) self->_openPath(path);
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

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)(section == 0 ? _suggestions.count : _recent.count);
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    BOOL suggestions = section == 0;
    if (suggestions && !_suggestions.count) return nil;
    if (!suggestions && !_recent.count) return nil;
    UIView *header = [UIView new];
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 22);
    label.textColor = UIColor.secondaryLabelColor;
    label.text = suggestions ? WQML(@"GO_TO_PATH_SUGGESTIONS", @"建议")
                             : WQML(@"GO_TO_PATH_RECENT", @"最近路径");
    [header addSubview:label];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [label.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:20],
        [label.topAnchor constraintEqualToAnchor:header.topAnchor constant:14],
        [label.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-6],
    ]];
    if (!suggestions) {
        UIButton *clear = [UIButton buttonWithType:UIButtonTypeSystem];
        clear.translatesAutoresizingMaskIntoConstraints = NO;
        [clear setTitle:WQML(@"GO_TO_PATH_CLEAR_RECENT", @"清除") forState:UIControlStateNormal];
        clear.titleLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        clear.accessibilityIdentifier = @"go-to-path.clear-recent";
        [clear addTarget:self action:@selector(clearRecent)
            forControlEvents:UIControlEventTouchUpInside];
        [header addSubview:clear];
        [constraints addObjectsFromArray:@[
            [clear.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-20],
            [clear.centerYAnchor constraintEqualToAnchor:label.centerYAnchor],
        ]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"go-to-path"
                                                            forIndexPath:indexPath];
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    cell.backgroundColor = UIColor.clearColor;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if (indexPath.section == 0) {
        NSDictionary *row = _suggestions[(NSUInteger)indexPath.row];
        BOOL directory = [row[@"directory"] boolValue];
        content.image = [UIImage systemImageNamed:directory ? @"folder.fill" : @"doc.fill"];
        content.imageProperties.tintColor = directory ? UIColor.systemBlueColor
                                                      : UIColor.secondaryLabelColor;
        // One line only: the full path, no short name above it. A long
        // path may wrap to a second line. The typed prefix, matched at
        // the start of the last component, is bold black.
        NSString *path = row[@"path"];
        NSString *name = row[@"name"];
        NSUInteger matchLength = [row[@"matchLength"] unsignedIntegerValue];
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
            initWithString:path attributes:@{
                NSFontAttributeName: [UIFont monospacedSystemFontOfSize:11
                                                                 weight:UIFontWeightRegular],
                NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
            }];
        if (matchLength && matchLength <= name.length && name.length <= path.length) {
            [text addAttributes:@{
                NSFontAttributeName: [UIFont monospacedSystemFontOfSize:11
                                                                 weight:UIFontWeightBold],
                NSForegroundColorAttributeName: UIColor.labelColor,
            } range:NSMakeRange(path.length - name.length, matchLength)];
        }
        content.attributedText = text;
        content.textProperties.numberOfLines = 2;
        content.textProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = directory ? UITableViewCellAccessoryDisclosureIndicator
                                       : UITableViewCellAccessoryNone;
    } else {
        NSString *path = _recent[(NSUInteger)indexPath.row];
        BOOL isDirectory = NO;
        [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDirectory];
        content.image = [UIImage systemImageNamed:isDirectory ? @"folder.fill" : @"doc.fill"];
        content.imageProperties.tintColor = isDirectory ? UIColor.systemBlueColor
                                                        : UIColor.secondaryLabelColor;
        content.text = path.lastPathComponent.length ? path.lastPathComponent : path;
        content.secondaryText = path;
        UIButton *remove = [UIButton buttonWithType:UIButtonTypeSystem];
        [remove setImage:[UIImage systemImageNamed:@"xmark.circle.fill"]
                forState:UIControlStateNormal];
        remove.tintColor = UIColor.tertiaryLabelColor;
        remove.tag = indexPath.row;
        remove.accessibilityLabel = WQML(@"GO_TO_PATH_REMOVE_RECENT", @"删除这条最近路径");
        [remove addTarget:self action:@selector(removeRecentTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        [remove sizeToFit];
        cell.accessoryView = remove;
    }
    if (indexPath.section != 0) {
        content.textProperties.font = WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
    }
    content.secondaryTextProperties.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    content.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    content.secondaryTextProperties.numberOfLines = 0;
    cell.contentConfiguration = content;
    return cell;
}

- (void)removeRecentTapped:(UIButton *)button
{
    if (button.tag < 0 || (NSUInteger)button.tag >= _recent.count) return;
    NSMutableArray<NSString *> *recent = [_recent mutableCopy];
    [recent removeObjectAtIndex:(NSUInteger)button.tag];
    _recent = recent;
    [self saveRecent];
    [self.tableView reloadData];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        [self openPath:_recent[(NSUInteger)indexPath.row]];
        return;
    }
    NSDictionary *row = _suggestions[(NSUInteger)indexPath.row];
    // Tapping a suggestion goes straight there, folder or file alike;
    // it does not merely complete the typed path.
    [self openPath:row[@"path"]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section != 1) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:WQML(@"LENS_DELETE", @"删除")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completion)(BOOL)) {
        completion(YES);
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || (NSUInteger)indexPath.row >= self->_recent.count) return;
        NSMutableArray<NSString *> *recent = [self->_recent mutableCopy];
        [recent removeObjectAtIndex:(NSUInteger)indexPath.row];
        self->_recent = recent;
        [self saveRecent];
        [self.tableView reloadData];
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}

@end
