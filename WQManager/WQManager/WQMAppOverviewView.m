#import "WQMAppOverviewView.h"

#import <CoreText/CoreText.h>

#import "WQMAppPanelSummary.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Compact overview

/// 头部右侧的小瓦片：一行一个指标，点一下去对应的页面。
@interface WQMAppOverviewTile : UIControl
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic) WQMAppPanelRoute route;
@end

@implementation WQMAppOverviewTile

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;

    // The same soft fill as the panel's cards and pills.
    self.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [UIColor colorWithRed:120 / 255.0 green:120 / 255.0 blue:128 / 255.0
                               alpha:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.24 : 0.10];
    }];
    self.layer.cornerRadius = 16;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _captionLabel = [UILabel new];
    _captionLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
        scaledFontForFont:[UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular] maximumPointSize:20];
    _captionLabel.textColor = UIColor.secondaryLabelColor;
    _captionLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _valueLabel = [UILabel new];
    UIFont *value = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UIFontDescriptor *tabular = [value.fontDescriptor fontDescriptorByAddingAttributes:@{
        UIFontDescriptorFeatureSettingsAttribute: @[@{
            UIFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
            UIFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)}]}];
    _valueLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
        scaledFontForFont:[UIFont fontWithDescriptor:tabular size:15] maximumPointSize:26];
    _valueLabel.textColor = UIColor.labelColor;
    _valueLabel.adjustsFontSizeToFitWidth = YES;
    _valueLabel.minimumScaleFactor = 0.7;
    _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:9 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = UIColor.tertiaryLabelColor;
    chevron.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:_captionLabel];
    [self addSubview:_valueLabel];
    [self addSubview:chevron];
    [NSLayoutConstraint activateConstraints:@[
        [_captionLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [_captionLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
        [_captionLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-2],
        [chevron.topAnchor constraintEqualToAnchor:self.topAnchor constant:11],
        [chevron.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-9],
        [_valueLabel.topAnchor constraintEqualToAnchor:_captionLabel.bottomAnchor constant:3],
        [_valueLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
        [_valueLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        [_valueLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-11],
    ]];

    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    return self;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.6 : 1.0;
}

@end

@implementation WQMAppCompactOverviewView {
    WQMAppOverviewTile *_growthTile;
    WQMAppOverviewTile *_backupTile;
    WQMAppOverviewTile *_cacheTile;
    WQMAppOverviewTile *_lastTile;   // 有回收站内容时是回收站，否则是数据
    UIStackView *_grid;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _growthTile = [self tileWithRoute:WQMAppPanelRouteGrowth identifier:@"app.overview.growth"];
    _backupTile = [self tileWithRoute:WQMAppPanelRouteBackups identifier:@"app.overview.backups"];
    _cacheTile = [self tileWithRoute:WQMAppPanelRouteCache identifier:@"app.overview.cache"];
    _lastTile = [self tileWithRoute:WQMAppPanelRouteTrash identifier:@"app.overview.trash"];
    _lastTile.accessibilityIdentifier = @"app.overview.trash";

    _columns = 4;
    [self layoutTiles];
    return self;
}

- (void)setColumns:(NSUInteger)columns
{
    columns = columns == 2 ? 2 : 4;
    if (_columns == columns) return;
    _columns = columns;
    [self layoutTiles];
}

- (void)layoutTiles
{
    [_grid removeFromSuperview];
    NSArray<WQMAppOverviewTile *> *tiles = @[_growthTile, _backupTile, _cacheTile, _lastTile];
    NSMutableArray<UIStackView *> *rows = [NSMutableArray new];
    for (NSUInteger i = 0; i < tiles.count; i += _columns) {
        [rows addObject:[self rowWithTiles:[tiles subarrayWithRange:NSMakeRange(i, _columns)]]];
    }
    UIStackView *grid = [[UIStackView alloc] initWithArrangedSubviews:rows];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 8;
    grid.distribution = UIStackViewDistributionFillEqually;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:self.topAnchor],
        [grid.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [grid.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [grid.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    _grid = grid;
}

- (UIStackView *)rowWithTiles:(NSArray<WQMAppOverviewTile *> *)tiles
{
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:tiles];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8;
    row.distribution = UIStackViewDistributionFillEqually;
    return row;
}

- (WQMAppOverviewTile *)tileWithRoute:(WQMAppPanelRoute)route identifier:(NSString *)identifier
{
    WQMAppOverviewTile *tile = [WQMAppOverviewTile new];
    tile.route = route;
    tile.accessibilityIdentifier = identifier;
    [tile addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
    [tile.heightAnchor constraintGreaterThanOrEqualToConstant:58].active = YES;
    return tile;
}

- (void)tileTapped:(WQMAppOverviewTile *)tile
{
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    void (^handler)(WQMAppPanelRoute) = self.routeHandler;
    if (handler) handler(tile.route);
}

- (void)updateWithSummary:(WQMAppPanelSummary *)summary
{
    _growthTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_GROWTH", @"7 天变化");
    NSString *growthValue = [summary compactGrowthValue];
    _growthTile.valueLabel.text = growthValue;
    _growthTile.valueLabel.textColor = [growthValue hasPrefix:@"+"]
        ? UIColor.systemRedColor : UIColor.labelColor;
    _growthTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _growthTile.captionLabel.text, _growthTile.valueLabel.text];

    _backupTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_BACKUPS", @"备份");
    _backupTile.valueLabel.text = [summary compactBackupValue];
    _backupTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _backupTile.captionLabel.text, _backupTile.valueLabel.text];

    _cacheTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_CACHE", @"缓存");
    _cacheTile.valueLabel.text = [summary compactCacheValue];
    _cacheTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _cacheTile.captionLabel.text, _cacheTile.valueLabel.text];

    // 第四格优先放回收站；没有回收站内容时改放数据，避免点进去是空的。
    BOOL hasTrash = summary.trashItemCount > 0;
    _lastTile.route = hasTrash ? WQMAppPanelRouteTrash : WQMAppPanelRouteSpace;
    _lastTile.accessibilityIdentifier = hasTrash ? @"app.overview.trash" : @"app.overview.space";
    _lastTile.captionLabel.text = hasTrash ? WQML(@"APP_OVERVIEW_ROW_TRASH", @"回收站")
                                          : WQML(@"APP_OVERVIEW_ROW_DATA", @"数据");
    _lastTile.valueLabel.text = hasTrash ? [summary compactTrashValue]
                                         : [summary compactDataValue];
    _lastTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _lastTile.captionLabel.text, _lastTile.valueLabel.text];
}

@end
