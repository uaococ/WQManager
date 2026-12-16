#import "WQMStorageMigrationViewController.h"
#import "WQMStorageMigration.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// One line of the move: number or check, name, status, bar.
@interface WQMStorageMigrationStep : UIView
@property (nonatomic, strong, readonly) UILabel *badge;
@property (nonatomic, strong, readonly) UILabel *status;
@property (nonatomic, strong, readonly) UIProgressView *bar;
@end

@implementation WQMStorageMigrationStep

- (instancetype)initWithNumber:(NSInteger)number title:(NSString *)title
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.backgroundColor = WQMTheme.canvasColor;
    self.layer.cornerRadius = 18;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _badge = [UILabel new];
    _badge.text = [NSString stringWithFormat:@"%ld", (long)number];
    _badge.textAlignment = NSTextAlignmentCenter;
    _badge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    _badge.textColor = WQMTheme.textSecondaryColor;
    _badge.backgroundColor = WQMTheme.surfaceColor;
    _badge.layer.cornerRadius = 15;
    _badge.clipsToBounds = YES;

    UILabel *name = [UILabel new];
    name.text = title;
    name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    name.adjustsFontForContentSizeCategory = YES;
    name.textColor = WQMTheme.textPrimaryColor;

    _status = [UILabel new];
    _status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _status.adjustsFontForContentSizeCategory = YES;
    _status.textColor = WQMTheme.textSecondaryColor;

    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.progressTintColor = WQMTheme.textPrimaryColor;
    _bar.trackTintColor = [WQMTheme.textSecondaryColor colorWithAlphaComponent:0.2];

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, _status, _bar]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 3;
    [text setCustomSpacing:8 afterView:_status];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_badge, text]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [_badge.widthAnchor constraintEqualToConstant:30],
        [_badge.heightAnchor constraintEqualToConstant:30],
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
    ]];
    return self;
}

- (void)setDone:(NSUInteger)done total:(NSUInteger)total unit:(NSString *)unit running:(BOOL)running
{
    BOOL finished = done >= total;
    self.bar.progress = total ? (float)done / (float)total : 1;
    if (finished) {
        self.badge.text = @"✓";
        self.badge.textColor = UIColor.whiteColor;
        self.badge.backgroundColor = UIColor.systemGreenColor;
        self.bar.progressTintColor = UIColor.systemGreenColor;
        self.status.text = [NSString stringWithFormat:WQML(@"STORAGE_MIGRATION_MOVED", @"已移动 %lu %@"),
                            (unsigned long)total, unit];
    } else if (running || done > 0) {
        self.status.text = [NSString stringWithFormat:WQML(@"STORAGE_MIGRATION_MOVING", @"正在移动 %lu / %lu"),
                            (unsigned long)done, (unsigned long)total];
    } else {
        self.status.text = [NSString stringWithFormat:WQML(@"STORAGE_MIGRATION_WAITING", @"等待中 · 共 %lu %@"),
                            (unsigned long)total, unit];
    }
}

@end

@interface WQMStorageMigrationViewController ()
@property (nonatomic, strong) UIStackView *runningStack;
@property (nonatomic, strong) UIStackView *doneStack;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) WQMStorageMigrationStep *backups, *journals, *trash;
@end

@implementation WQMStorageMigrationViewController

- (instancetype)init
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        self.modalPresentationStyle = UIModalPresentationPageSheet;
        self.modalInPresentation = YES;
    }
    return self;
}

- (UILabel *)labelWithStyle:(UIFontTextStyle)style weight:(UIFontWeight)weight color:(UIColor *)color
{
    UILabel *label = [UILabel new];
    UIFont *base = [UIFont preferredFontForTextStyle:style];
    label.font = weight == UIFontWeightRegular ? base : [UIFont systemFontOfSize:base.pointSize weight:weight];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

- (UIView *)iconWithSymbol:(NSString *)symbol tint:(UIColor *)tint fill:(UIColor *)fill
{
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold]]];
    image.tintColor = tint;
    image.contentMode = UIViewContentModeCenter;
    image.backgroundColor = fill;
    image.layer.cornerRadius = 32;
    image.clipsToBounds = YES;
    [image.widthAnchor constraintEqualToConstant:64].active = YES;
    [image.heightAnchor constraintEqualToConstant:64].active = YES;
    return image;
}

- (UIButton *)buttonWithTitle:(NSString *)title primary:(BOOL)primary action:(SEL)action
{
    UIButtonConfiguration *configuration = primary ? [UIButtonConfiguration filledButtonConfiguration]
                                                   : [UIButtonConfiguration plainButtonConfiguration];
    configuration.title = title;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.baseBackgroundColor = WQMTheme.inverseSurfaceColor;
    configuration.baseForegroundColor = primary ? WQMTheme.inverseTextColor : WQMTheme.textPrimaryColor;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(15, 20, 15, 20);
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    return button;
}

- (UIView *)factWithSymbol:(NSString *)symbol text:(NSString *)text
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    [icon.widthAnchor constraintEqualToConstant:24].active = YES;
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = WQMTheme.textPrimaryColor;
    label.numberOfLines = 0;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    row.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
    row.layoutMarginsRelativeArrangement = YES;
    row.backgroundColor = WQMTheme.canvasColor;
    row.layer.cornerRadius = 16;
    row.layer.cornerCurve = kCACornerCurveContinuous;
    return row;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.surfaceColor;

    // Moving.
    self.titleLabel = [self labelWithStyle:UIFontTextStyleTitle2 weight:UIFontWeightBold color:WQMTheme.textPrimaryColor];
    self.titleLabel.text = WQML(@"STORAGE_MIGRATION_TITLE", @"正在整理备份存储");
    self.subtitleLabel = [self labelWithStyle:UIFontTextStyleSubheadline weight:UIFontWeightRegular
                                        color:WQMTheme.textSecondaryColor];
    self.subtitleLabel.text = WQML(@"STORAGE_MIGRATION_SUBTITLE", @"备份将移到 App 内部。");
    self.backups = [[WQMStorageMigrationStep alloc] initWithNumber:1 title:WQML(@"STORAGE_MIGRATION_BACKUPS", @"备份")];
    self.journals = [[WQMStorageMigrationStep alloc] initWithNumber:2 title:WQML(@"STORAGE_MIGRATION_JOURNALS", @"恢复日志")];
    self.trash = [[WQMStorageMigrationStep alloc] initWithNumber:3 title:WQML(@"STORAGE_MIGRATION_TRASH", @"回收站")];
    UILabel *note = [self labelWithStyle:UIFontTextStyleFootnote weight:UIFontWeightRegular color:WQMTheme.textSecondaryColor];
    note.text = WQML(@"STORAGE_MIGRATION_NOTE", @"中途退出，下次打开会继续。");
    UIView *icon = [self iconWithSymbol:@"shippingbox" tint:WQMTheme.textPrimaryColor fill:WQMTheme.raisedSurfaceColor];
    UIStackView *heading = [[UIStackView alloc] initWithArrangedSubviews:@[icon, self.titleLabel, self.subtitleLabel]];
    heading.axis = UILayoutConstraintAxisVertical;
    heading.alignment = UIStackViewAlignmentCenter;
    heading.spacing = 8;
    [heading setCustomSpacing:14 afterView:icon];
    self.runningStack = [[UIStackView alloc] initWithArrangedSubviews:@[heading, self.backups, self.journals, self.trash, note]];
    self.runningStack.axis = UILayoutConstraintAxisVertical;
    self.runningStack.spacing = 12;
    [self.runningStack setCustomSpacing:22 afterView:heading];

    // Finished.
    UILabel *doneTitle = [self labelWithStyle:UIFontTextStyleTitle2 weight:UIFontWeightBold color:WQMTheme.textPrimaryColor];
    doneTitle.text = WQML(@"STORAGE_MIGRATION_DONE", @"整理完成");
    UIView *check = [self iconWithSymbol:@"checkmark" tint:UIColor.systemGreenColor
                                    fill:[UIColor.systemGreenColor colorWithAlphaComponent:0.18]];
    UIStackView *doneHeading = [[UIStackView alloc] initWithArrangedSubviews:@[check, doneTitle]];
    doneHeading.axis = UILayoutConstraintAxisVertical;
    doneHeading.alignment = UIStackViewAlignmentCenter;
    doneHeading.spacing = 14;
    UIView *factFiles = [self factWithSymbol:@"eye.slash" text:WQML(@"STORAGE_MIGRATION_FACT_FILES", @"“文件”App 中不再显示")];
    UIView *factBackup = [self factWithSymbol:@"icloud.slash" text:WQML(@"STORAGE_MIGRATION_FACT_SYSTEM", @"不随 iCloud 与电脑备份")];
    UIButton *ok = [self buttonWithTitle:WQML(@"STORAGE_MIGRATION_OK", @"知道了") primary:YES action:@selector(acknowledge)];
    UIView *spacer = [UIView new];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    self.doneStack = [[UIStackView alloc] initWithArrangedSubviews:@[doneHeading, factFiles, factBackup, spacer, ok]];
    self.doneStack.axis = UILayoutConstraintAxisVertical;
    self.doneStack.spacing = 10;
    [self.doneStack setCustomSpacing:22 afterView:doneHeading];
    self.doneStack.hidden = YES;

    for (UIStackView *stack in @[self.runningStack, self.doneStack]) {
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:stack];
        UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-20],
            [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:28],
        ]];
    }
    [self.doneStack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-16].active = YES;

    if (self.summaryOnly) {
        [self showDone];
    } else {
        [self start];
    }
}

- (void)show:(WQMStorageMigrationProgress *)progress
{
    if (progress.resumed) self.subtitleLabel.text = WQML(@"STORAGE_MIGRATION_RESUMED", @"继续上次的整理。");
    NSString *copies = WQML(@"STORAGE_MIGRATION_UNIT_COPIES", @"份");
    BOOL backupsRunning = progress.backupsDone < progress.backupsTotal;
    BOOL journalsRunning = !backupsRunning && progress.journalsDone < progress.journalsTotal;
    BOOL trashRunning = !backupsRunning && !journalsRunning;
    [self.backups setDone:progress.backupsDone total:progress.backupsTotal unit:copies running:backupsRunning];
    [self.journals setDone:progress.journalsDone total:progress.journalsTotal unit:copies running:journalsRunning];
    [self.trash setDone:progress.trashDone total:progress.trashTotal
                   unit:WQML(@"STORAGE_MIGRATION_UNIT_ITEMS", @"项") running:trashRunning];
}

- (void)start
{
    __weak typeof(self) weakSelf = self;
    [WQMStorageMigration runWithProgress:^(WQMStorageMigrationProgress *progress) {
        [weakSelf show:progress];
    } completion:^(WQMStorageMigrationProgress *result) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [self show:result];
        if (result.failures.count) {
            // What could not be moved stays where it was; the next launch tries again.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:WQML(@"STORAGE_MIGRATION_FAILED_TITLE", @"部分内容没有移动")
                                 message:[NSString stringWithFormat:WQML(@"STORAGE_MIGRATION_FAILED_MESSAGE",
                                                                         @"%@\n\n它们留在原处，下次打开时会再试。"),
                                          [result.failures componentsJoinedByString:@"\n"]]
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *action) { [self showDone]; }]];
            [self presentViewController:alert animated:YES completion:nil];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self showDone];
        });
    }];
}

- (void)showDone
{
    if (![WQMStorageMigration shouldShowSummary]) {
        // Nothing was moved after all (an earlier run had done it): no notice.
        [self finish];
        return;
    }
    [UIView transitionWithView:self.view duration:WQMTheme.shouldReduceMotion ? 0 : 0.25
                       options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        self.runningStack.hidden = YES;
        self.doneStack.hidden = NO;
    } completion:nil];
}

- (void)acknowledge { [self finish]; }

- (void)finish
{
    [WQMStorageMigration markSummaryShown];
    void (^handler)(void) = self.finishHandler;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (handler) handler();
    }];
}

@end
