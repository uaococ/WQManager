#import "WQMBatchBackupSheet.h"
#import "WQMLanguageManager.h"

@implementation WQMBatchBackupSheet {
    NSString *_title;
    NSString *_subtitle;
    NSArray<NSString *> *_names;
    unsigned long long _bytes;
    NSString *_actionTitle;
}

- (instancetype)initWithTitle:(NSString *)title subtitle:(NSString *)subtitle names:(NSArray<NSString *> *)names
                        bytes:(unsigned long long)bytes actionTitle:(NSString *)actionTitle
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _title = [title copy];
    _subtitle = [subtitle copy];
    _names = [names copy];
    _bytes = bytes;
    _actionTitle = [actionTitle copy];
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self showStart];
}

- (void)closeTapped
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

/// "示例 App、另一个 App、第三个 App 等 6 个"
- (NSString *)namesLine
{
    NSUInteger shown = MIN(_names.count, (NSUInteger)3);
    NSString *list = [[_names subarrayWithRange:NSMakeRange(0, shown)] componentsJoinedByString:WQML(@"LIST_SEPARATOR", @"、")];
    return _names.count > shown
        ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_NAMES_MORE", @"%@ 等 %lu 个"), list, (unsigned long)_names.count]
        : list;
}

- (void)showStart
{
    UIView *header = [self headerWithTitle:_title subtitle:_subtitle closable:YES];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    UILabel *names = [self note:self.namesLine];
    names.numberOfLines = 2;
    [views addObject:names];
    if (_bytes) {
        [views addObject:[self note:[NSString stringWithFormat:
            WQML(@"BATCH_SHEET_SIZE", @"数据约 %@"), WQMFormatBytes(_bytes)]]];
    }
    [views addObject:[self note:WQML(@"BATCH_SHEET_STAY", @"请先关闭所选 App，并让 WQManager 留在前台；切到后台会暂停，回来后继续。")]];
    __weak typeof(self) weakSelf = self;
    UIButton *start = WQMFlowButton(_actionTitle, YES, ^{ [weakSelf go]; });
    start.accessibilityIdentifier = @"batchSheet.start";
    [views addObjectsFromArray:@[self.spacer, start]];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"batchSheet.choice";
    [self showPage:page];
}

- (void)go
{
    void (^start)(void) = self.startHandler;
    self.startHandler = nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (start) start(); }];
}

@end
