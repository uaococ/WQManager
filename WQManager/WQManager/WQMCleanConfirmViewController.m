#import "WQMCleanConfirmViewController.h"
#import "WQMAppIconView.h"
#import "WQMCacheService.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Confirm button

@interface WQMCleanConfirmButton : UIControl
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) dispatch_block_t completionHandler;
@end

@implementation WQMCleanConfirmButton {
    UILabel *_label;
    BOOL _fired;
    UIImpactFeedbackGenerator *_feedback;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.systemRedColor;
        self.layer.cornerRadius = 28;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _label = [UILabel new];
        _label.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textColor = UIColor.whiteColor;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 0;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:16],
            [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16],
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-20],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        _feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    }
    return self;
}

- (void)setTitle:(NSString *)title
{
    _title = [title copy];
    _label.text = title;
    self.accessibilityLabel = title;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    [super endTrackingWithTouch:touch withEvent:event];
    if (!_fired && CGRectContainsPoint(self.bounds, [touch locationInView:self])) [self fire];
}

- (void)fire
{
    if (_fired) return;
    _fired = YES;
    [_feedback impactOccurred];
    if (self.completionHandler) self.completionHandler();
}

- (BOOL)accessibilityActivate
{
    [self fire];
    return YES;
}

@end

#pragma mark - Sheet

@interface WQMCleanConfirmViewController () <UISheetPresentationControllerDelegate>
@end

@implementation WQMCleanConfirmViewController {
    NSArray<WQMCleanItem *> *_items;
    BOOL _finished;
    UIStackView *_stack;
}

- (instancetype)initWithItems:(NSArray<WQMCleanItem *> *)items
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _items = [items copy];
        self.modalPresentationStyle = UIModalPresentationPageSheet;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.accessibilityIdentifier = @"cleaner.confirm";
    unsigned long long total = 0;
    for (WQMCleanItem *item in _items) total += item.selectedBytes;

    UILabel *title = [UILabel new];
    title.text = [NSString stringWithFormat:WQML(@"CLEAN_CONFIRM_SHEET_TITLE", @"清理 %lu 个 App"), (unsigned long)_items.count];
    title.font = WQMScaledFont(22, UIFontWeightBold, UIFontTextStyleTitle2, 40);
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *amount = [UILabel new];
    amount.text = WQMFormatBytes(total);
    amount.font = WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56);
    amount.adjustsFontForContentSizeCategory = YES;
    amount.accessibilityIdentifier = @"cleaner.confirm.amount";

    // The apps' icons, overlapping a little; more than six end in "+N".
    UIStackView *icons = [UIStackView new];
    icons.spacing = -6;
    icons.isAccessibilityElement = YES;
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSUInteger index = 0; index < _items.count; index++) {
        WQMCleanItem *item = _items[index];
        [names addObject:item.name ?: item.bundleIdentifier ?: @""];
        if (index >= 6) continue;
        WQMAppIconView *icon = [[WQMAppIconView alloc] initWithSide:32];
        icon.cornerRatio = 8.0 / 32;
        // The ring between overlapping icons is the sheet's background, in light and dark.
        icon.borderWidth = 2;
        icon.borderColor = UIColor.systemBackgroundColor;
        [icon showBundleIdentifier:item.bundleIdentifier displayName:item.name];
        [icons addArrangedSubview:icon];
    }
    NSUInteger iconCount = _items.count;
    if (iconCount > 6) {
        UILabel *more = [UILabel new];
        more.text = [NSString stringWithFormat:@"  +%lu", (unsigned long)(iconCount - 6)];
        more.font = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 24);
        more.textColor = UIColor.secondaryLabelColor;
        [icons addArrangedSubview:more];
    }
    [icons addArrangedSubview:[UIView new]];
    icons.accessibilityLabel = [names componentsJoinedByString:@"、"];

    UIStackView *notes = [UIStackView new];
    notes.axis = UILayoutConstraintAxisVertical;
    notes.spacing = 8;
    NSMutableArray<NSString *> *noteTexts = [NSMutableArray array];
    if (_items.count) {
        [noteTexts addObjectsFromArray:@[
            WQML(@"CLEAN_CONFIRM_NOTE_DELETE", @"缓存和临时文件会被删除，无法恢复"),
            WQML(@"CLEAN_CONFIRM_NOTE_RELOAD", @"App 第一次打开时可能要重新加载内容"),
            WQML(@"CLEAN_CONFIRM_NOTE_CLOSE", @"建议先关闭这些 App")]];
    }
    for (NSString *text in noteTexts) {
        UIView *dot = [UIView new];
        dot.backgroundColor = UIColor.systemOrangeColor;
        dot.layer.cornerRadius = 3;
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *dotBox = [UIView new];
        [dotBox addSubview:dot];
        UILabel *label = [UILabel new];
        label.text = text;
        label.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 28);
        label.adjustsFontForContentSizeCategory = YES;
        label.numberOfLines = 0;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dotBox, label]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentFill;
        // The dot sits on the first line, whatever the text size; activated once both share the row.
        [NSLayoutConstraint activateConstraints:@[
            [dotBox.widthAnchor constraintEqualToConstant:6],
            [dot.widthAnchor constraintEqualToConstant:6],
            [dot.heightAnchor constraintEqualToConstant:6],
            [dot.leadingAnchor constraintEqualToAnchor:dotBox.leadingAnchor],
            [dot.centerYAnchor constraintEqualToAnchor:label.firstBaselineAnchor constant:-label.font.xHeight / 2],
        ]];
        [notes addArrangedSubview:row];
    }

    WQMCleanConfirmButton *hold = [WQMCleanConfirmButton new];
    hold.title = WQML(@"CLEAN_START_ACTION", @"开始清理");
    hold.accessibilityIdentifier = @"cleaner.confirm.hold";
    __weak typeof(self) weakSelf = self;
    hold.completionHandler = ^{ [weakSelf confirm]; };

    UIButtonConfiguration *cancelConfiguration = [UIButtonConfiguration plainButtonConfiguration];
    cancelConfiguration.title = WQML(@"CANCEL", @"取消");
    cancelConfiguration.baseForegroundColor = UIColor.labelColor;
    cancelConfiguration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleBody, 30);
        return attributes;
    };
    UIButton *cancel = [UIButton buttonWithConfiguration:cancelConfiguration primaryAction:nil];
    cancel.accessibilityIdentifier = @"cleaner.confirm.cancel";
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;

    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, amount, icons, notes, hold, cancel]];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 6;
    [_stack setCustomSpacing:14 afterView:amount];
    [_stack setCustomSpacing:16 afterView:icons];
    [_stack setCustomSpacing:22 afterView:notes];
    [_stack setCustomSpacing:8 afterView:hold];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = NO;
    [scroll addSubview:_stack];
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [_stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:22],
        [_stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-22],
        [_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
    ]];

    UISheetPresentationController *sheet = self.sheetPresentationController;
    sheet.delegate = self;
    sheet.prefersGrabberVisible = YES;
    sheet.preferredCornerRadius = 36;
    __weak UIStackView *weakStack = _stack;
    UISheetPresentationControllerDetent *fit = [UISheetPresentationControllerDetent
        customDetentWithIdentifier:@"fit"
                          resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        UIStackView *stack = weakStack;
        if (!stack) return context.maximumDetentValue * 0.55;
        CGFloat width = context.containerTraitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular ? 500 : 390;
        CGSize size = [stack systemLayoutSizeFittingSize:CGSizeMake(width - 44, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        return MIN(context.maximumDetentValue, size.height + 48);
    }];
    sheet.detents = @[fit, UISheetPresentationControllerDetent.largeDetent];
}

- (void)confirm
{
    if (_finished) return;
    _finished = YES;
    void (^handler)(void) = self.confirmHandler;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (handler) handler();
    }];
}

- (void)cancelTapped
{
    [self finishCancelled];
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)finishCancelled
{
    if (_finished) return;
    _finished = YES;
    if (self.cancelHandler) self.cancelHandler();
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    [self finishCancelled];
}

@end
