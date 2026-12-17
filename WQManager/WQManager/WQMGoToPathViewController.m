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
#import <limits.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMGoToPathRecentKey = @"WQMGoToPathRecentPaths";
static const NSUInteger kWQMGoToPathRecentLimit = 20;

/// One folder listing, cached briefly, with no grant asked up front.
///
/// Every keystroke used to borrow a sandbox grant for the folder
/// being typed and then list it; wq_list asks for a grant again when
/// the plain listing is refused, and grant failures are not cached
/// in WQAccess ("failures are retried next time"), all serialized
/// behind one grant lock. Typing a multi-level path therefore queued
/// a chain of grant queries and failure retries, and the newest
/// input waited behind every stale one.
///
/// So: list plainly first (wq_list itself asks for a grant only when
/// the plain listing is refused), and reuse the result for a few
/// seconds. Typing prefix letters in the same folder re-lists
/// nothing and asks for no grant at all; a folder that cannot be
/// listed is remembered briefly too, so its failure is not retried
/// on every character. The cache is dropped when the page appears,
/// so entering the page always lists fresh.
static NSMutableDictionary<NSString *, NSArray *> *gWQMListCache;
static NSArray<NSString *> *WQMListFolder(NSString *folder)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gWQMListCache = [NSMutableDictionary new]; });
    @synchronized (gWQMListCache) {
        NSArray *hit = gWQMListCache[folder];
        if (hit) {
            NSTimeInterval age = -[hit[0] timeIntervalSinceNow];
            BOOL failed = hit[1] == NSNull.null;
            if (age < (failed ? 2.0 : 5.0)) return failed ? nil : hit[1];
        }
    }
    NSArray<NSString *> *names = wq_list(folder, NULL);
    @synchronized (gWQMListCache) {
        gWQMListCache[folder] = @[NSDate.date, names ?: NSNull.null];
    }
    return names;
}

static void WQMListCacheClear(void)
{
    if (!gWQMListCache) return;
    @synchronized (gWQMListCache) { [gWQMListCache removeAllObjects]; }
}

/// The actual on-disk spelling of `path`, component case corrected.
///
/// The typed text is not the real name: typing "dcim" means the folder
/// really called "DCIM". Grant keys and token roots are matched as
/// strings, case-sensitively (wq_norm / wqm_token_covers_path fold
/// nothing), so borrowing a grant for, listing, or access()-checking
/// the typed lowercase spelling can be refused even though the folder
/// is right there and its parent listed fine. That is why the
/// suggestions stopped at the parent level: "…/Media/d" matched DCIM,
/// but "…/Media/dcim/" listed nothing. Resolve to the real spelling
/// first, then borrow and list that.
///
/// Resolution reads the parent folder's real entries and picks the
/// case-insensitive match. When the parent cannot be listed as typed
/// (an ancestor's case is wrong too), the parent is resolved the same
/// way first, a few levels up. realpath is the last resort, and only
/// when no component is a link, so a typed link path keeps its own
/// identity instead of silently becoming its target. A path that
/// cannot be resolved is returned as typed: listing it then simply
/// yields no suggestions, as before.
static NSString *WQMActualCasePath(NSString *path, NSUInteger depth)
{
    if (path.length <= 1) return path;
    static NSMutableDictionary<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    @synchronized (cache) {
        NSString *hit = cache[path];
        if (hit) return hit;
    }
    NSString *parent = path.stringByDeletingLastPathComponent;
    NSString *name = path.lastPathComponent;
    if (!parent.length) parent = @"/";
    if (!name.length) return path;

    NSString *resolved = nil;
    // List a folder (cached, no grant up front) and match `name` in it.
    NSString * (^matchIn)(NSString *) = ^NSString *(NSString *folder) {
        NSArray<NSString *> *names = WQMListFolder(folder);
        if (!names) return nil;
        for (NSString *entry in names) {
            if ([entry isEqualToString:name]) return [folder stringByAppendingPathComponent:entry];
        }
        for (NSString *entry in names) {
            if ([entry caseInsensitiveCompare:name] == NSOrderedSame) {
                return [folder stringByAppendingPathComponent:entry];
            }
        }
        return nil;  // listed fine, but no such entry: does not exist
    };

    resolved = matchIn(parent);
    if (!resolved && depth < 4) {
        NSString *actualParent = WQMActualCasePath(parent, depth + 1);
        if (![actualParent isEqualToString:parent]) {
            resolved = matchIn(actualParent);
            // The parent's own case was the only problem and the entry
            // is spelled as typed below it.
            if (!resolved) {
                struct stat st;
                NSString *candidate = [actualParent stringByAppendingPathComponent:name];
                if (lstat(candidate.fileSystemRepresentation, &st) == 0) resolved = candidate;
            }
        }
    }
    if (!resolved) {
        // Last resort: realpath knows the real spelling, but it also
        // follows links. Only use it when no component is a link.
        BOOL hasLink = NO;
        NSString *walk = @"";
        for (NSString *component in path.pathComponents) {
            walk = [walk stringByAppendingPathComponent:component];
            struct stat st;
            if (lstat(walk.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode)) {
                hasLink = YES;
                break;
            }
        }
        char buffer[PATH_MAX];
        if (!hasLink && realpath(path.fileSystemRepresentation, buffer)) {
            NSString *real = @(buffer);
            // Keep the typed /var spelling instead of /private/var.
            if ([path hasPrefix:@"/var/"] && [real hasPrefix:@"/private/var/"]) {
                real = [real substringFromIndex:@"/private".length];
            }
            resolved = real;
        }
    }
    if (!resolved) return path;
    @synchronized (cache) { cache[path] = resolved; }
    return resolved;
}

@interface WQMGoToPathViewController () <UITextFieldDelegate>
@end

@implementation WQMGoToPathViewController {
    void (^_openPath)(NSString *);
    UISearchTextField *_field;
    /// Suggestion rows: @{name, path, directory}.
    NSArray<NSDictionary<NSString *, id> *> *_suggestions;
    NSArray<NSString *> *_recent;
    // Atomic: read on the suggestion queue to abandon stale work
    // before it asks for any grant, written on the main thread.
    _Atomic(NSUInteger) _suggestionGeneration;
    dispatch_queue_t _suggestionQueue;
}

- (instancetype)initWithOpenPath:(void (^)(NSString *))openPath
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _openPath = [openPath copy];
        _suggestions = @[];
        _recent = [self loadRecent];
        _suggestionQueue = dispatch_queue_create("wqmanager.go-to-path.suggestions",
                                                 DISPATCH_QUEUE_SERIAL);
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
    self.tableView.estimatedSectionHeaderHeight = 38;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 82, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"go-to-path.table";
    // Suggestion rows (one small line) and recent rows (name + path)
    // have different heights. Sharing one reuse identifier let a
    // short suggestion cell be reused as a tall recent cell (and the
    // other way round) on reload, so the two sections overlapped and
    // flickered while typing. Keep their reuse pools apart.
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"go-to-path-suggestion"];
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"go-to-path-recent"];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"GO_TO_PATH_OPEN", @"打开") style:UIBarButtonItemStylePlain
               target:self action:@selector(openTapped)];
    [self buildHeader];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    WQMListCacheClear();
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
    NSUInteger generation = atomic_fetch_add(&_suggestionGeneration, 1) + 1;
    if (!typed.length) {
        _suggestions = @[];
        [self.tableView reloadData];
        return;
    }
    // The rows on screen belong to the previous text. Clear them now
    // so a slow listing never leaves the previous level's suggestion
    // (e.g. DCIM itself) showing under "…/dcim/".
    _suggestions = @[];
    [UIView performWithoutAnimation:^{ [self.tableView reloadData]; }];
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
    // Latest input first: wait a beat for typing to settle, then run
    // one listing at a time on a serial queue. A superseded input is
    // abandoned before it resolves or lists anything, so it never
    // queues grant work ahead of the newest text.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != atomic_load(&self->_suggestionGeneration)) return;
        dispatch_async(self->_suggestionQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != atomic_load(&self->_suggestionGeneration)) return;
        // Suggestions come from the real folder being typed. No
        // listing, no suggestions — never an error for a folder that
        // simply cannot be listed.
        NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray new];
        // List under the folder's real spelling, not the typed one:
        // "dcim" must list DCIM (see WQMActualCasePath).
        NSString *folder = WQMActualCasePath(parent, 0);
        if (generation != atomic_load(&self->_suggestionGeneration)) return;
        NSArray<NSString *> *names = WQMListFolder(folder);
        for (NSString *name in names) {
            if (prefix.length &&
                [name rangeOfString:prefix
                            options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) {
                continue;
            }
            NSString *path = [folder stringByAppendingPathComponent:name];
            // Plain lstat, never wq_stat: that
            // retries a grant query per denied entry, so listing a whole
            // folder (empty prefix after "/") could stall on entries that
            // cannot be read. Unreadable entries are simply not shown.
            struct stat st;
            if (lstat(path.fileSystemRepresentation, &st) != 0) continue;
            BOOL directory = S_ISDIR(st.st_mode);
            if (!directory && !S_ISREG(st.st_mode)) continue;
            // Everything the listing read out is shown, folders first
            // (sorted below). No extra access() filter: it refuses
            // entries the listing and lstat just read (sandbox/TCC
            // answer access() differently from listing), which emptied
            // the whole level. An entry that cannot be read out at
            // all never reaches here: the listing or the lstat above
            // already dropped it.
            [rows addObject:@{@"name": name, @"path": path, @"directory": @(directory),
                              @"matchLength": @(prefix.length)}];
        }
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL aDir = [a[@"directory"] boolValue];
            BOOL bDir = [b[@"directory"] boolValue];
            if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedStandardCompare:b[@"name"]];
        }];
        // Every readable entry is listed, folders first; no cap.
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != atomic_load(&self->_suggestionGeneration)) return;
            self->_suggestions = rows;
            [UIView performWithoutAnimation:^{ [self.tableView reloadData]; }];
        });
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
    NSString *typed = rawPath.stringByStandardizingPath;
    if (!typed.length) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Opening the typed spelling has the same case problem as
        // listing it: "…/dcim" + 打开 must open DCIM, and 最近路径
        // records the real spelling.
        NSString *path = WQMActualCasePath(typed, 0);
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

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    // An empty section has no header at all. Without this the table
    // kept a default header height for the empty 建议 section, and
    // 最近路径 slid under it while suggestions came and went.
    BOOL empty = section == 0 ? !_suggestions.count : !_recent.count;
    return empty ? 0 : UITableViewAutomaticDimension;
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
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:indexPath.section == 0
                                              ? @"go-to-path-suggestion"
                                              : @"go-to-path-recent"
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
