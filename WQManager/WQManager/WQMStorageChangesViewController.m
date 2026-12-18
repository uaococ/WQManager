#import "WQMStorageChangesViewController.h"
#import "WQMScanHistory.h"
#import "WQMAppModel.h"
#import "WQMSpaceLensViewController.h"
#import "WQMDirectoryChangesViewController.h"
#import "WQMBackupListCells.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMSlidingSegmentView.h"
#import "WQMTheme.h"

typedef NS_ENUM(NSInteger, WQMStorageWindow) {
    WQMStorageWindowPrevious = 0,
    WQMStorageWindowSevenDays,
    WQMStorageWindowThirtyDays,
};

typedef struct {
    CGPoint point;
    double bytes;
    double fraction;
    BOOL connectsPrevious;
} WQMTrendNode;

#pragma mark - Look

/// Growth red, shrinkage green, no change in the given neutral.
static UIColor *WQMChangesTone(long long change, UIColor *neutral)
{
    if (change > 0) return UIColor.systemRedColor;
    if (change < 0) return UIColor.systemGreenColor;
    return neutral;
}

/// "+1.20 GB" as a big number and a slightly smaller, lighter unit, in one colour.
static NSAttributedString *WQMChangesFigureText(NSString *formatted, UIColor *color)
{
    UIFont *numberFont = WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *unitFont = WQMScaledFont(22, UIFontWeightSemibold, UIFontTextStyleTitle2, 38);
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: color, NSKernAttributeName: @(-0.6)}];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
                attributes:@{NSFontAttributeName: unitFont,
                             NSForegroundColorAttributeName: [color colorWithAlphaComponent:0.75]}]];
    }
    return text;
}

static NSString *WQMChangesSignedBytes(long long bytes)
{
    if (!bytes) return @"0 B";
    return [NSString stringWithFormat:@"%@%@", bytes < 0 ? @"−" : @"+", WQMFormatBytes((unsigned long long)llabs(bytes))];
}

#pragma mark - Trend

/// The measured sizes over time as one line with a soft fill under it. The line
/// breaks where two samples do not describe the same thing, time drives the
/// horizontal axis, and a long history is thinned. The newest point breathes.
@interface WQMStorageTrendView : UIView
@property (nonatomic, copy) NSArray<NSDictionary *> *samples;
/// The colour of the whole line: the direction of the newest change.
@property (nonatomic, strong) UIColor *lineColor;
/// Draws the line in from the left, fades the fill in and starts the breathing. Once.
- (void)playEntrance;
@end

@implementation WQMStorageTrendView {
    CAShapeLayer *_baseline;
    CAGradientLayer *_fill;
    CAShapeLayer *_fillMask;
    CAShapeLayer *_line;
    CAShapeLayer *_dots;
    CAShapeLayer *_ring;
    CAShapeLayer *_endDot;
    BOOL _played;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _lineColor = UIColor.secondaryLabelColor;
        _baseline = [CAShapeLayer layer];
        _baseline.lineWidth = 1;
        _fill = [CAGradientLayer layer];
        _fillMask = [CAShapeLayer layer];
        _fill.mask = _fillMask;
        _line = [CAShapeLayer layer];
        _line.fillColor = UIColor.clearColor.CGColor;
        _line.lineWidth = 2.4;
        _line.lineCap = kCALineCapRound;
        _line.lineJoin = kCALineJoinRound;
        _dots = [CAShapeLayer layer];
        _ring = [CAShapeLayer layer];
        _ring.opacity = 0;
        _endDot = [CAShapeLayer layer];
        for (CALayer *layer in @[_baseline, _fill, _line, _dots, _ring, _endDot]) [self.layer addSublayer:layer];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMStorageTrendView *view, __unused UITraitCollection *previous) { [view setNeedsLayout]; }];
    }
    return self;
}

- (void)setSamples:(NSArray<NSDictionary *> *)samples
{
    _samples = [samples copy];
    [self setNeedsLayout];
}

- (void)setLineColor:(UIColor *)lineColor
{
    _lineColor = lineColor ?: UIColor.secondaryLabelColor;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self drawSeries];
    [CATransaction commit];
}

- (void)drawSeries
{
    CGRect bounds = self.bounds;
    for (CALayer *layer in @[_fill, _fillMask, _baseline, _line, _dots, _ring, _endDot]) layer.frame = bounds;
    NSUInteger count = self.samples.count;
    CGFloat width = CGRectGetWidth(bounds), height = CGRectGetHeight(bounds);
    if (!count || width < 48 || height < 32) {
        _line.path = nil; _fillMask.path = nil; _dots.path = nil; _endDot.path = nil; _ring.path = nil; _baseline.path = nil;
        return;
    }
    UITraitCollection *traits = self.traitCollection;
    UIColor *tone = [self.lineColor resolvedColorWithTraitCollection:traits];

    CGFloat top = 8, bottom = 6, left = 4, right = 8;
    CGFloat plotHeight = height - top - bottom;
    CGFloat plotWidth = width - left - right;
    if (plotHeight <= 1 || plotWidth <= 1) return;

    // Long histories are thinned so single samples stay distinguishable. The
    // newest sample always survives, and so does every break: if a skipped
    // sample was not comparable to its predecessor, the kept point keeps that
    // break instead of drawing a line across two unrelated containers.
    NSUInteger limit = 72;
    NSUInteger step = count > limit ? (NSUInteger)ceil((double)count / (double)limit) : 1;
    NSMutableArray<NSNumber *> *kept = [NSMutableArray arrayWithCapacity:MIN(count, limit) + 1];
    for (NSUInteger i = 0; i < count; i += step) [kept addObject:@(i)];
    if (kept.lastObject.unsignedIntegerValue != count - 1) [kept addObject:@(count - 1)];

    NSUInteger nodes = kept.count;
    WQMTrendNode *node = calloc(nodes, sizeof(WQMTrendNode));
    if (!node) return;

    double minimum = DBL_MAX, maximum = -DBL_MAX;
    NSUInteger previousIndex = 0;
    for (NSUInteger k = 0; k < nodes; k++) {
        NSUInteger index = kept[k].unsignedIntegerValue;
        double bytes = [self.samples[index][@"Bytes"] doubleValue];
        node[k].bytes = bytes;
        minimum = MIN(minimum, bytes);
        maximum = MAX(maximum, bytes);
        if (k == 0) {
            node[k].connectsPrevious = NO;
        } else {
            BOOL connects = YES;
            for (NSUInteger j = previousIndex + 1; j <= index; j++) {
                NSNumber *comparable = self.samples[j][@"ComparableToPrevious"];
                if (comparable && !comparable.boolValue) { connects = NO; break; }
            }
            node[k].connectsPrevious = connects;
        }
        node[k].fraction = nodes > 1 ? (double)k / (double)(nodes - 1) : 0.5;
        previousIndex = index;
    }

    // Time drives the horizontal axis. A minimum gap keeps scans that happened
    // seconds apart from collapsing into one vertical spike; if that pushes the
    // line past the right edge, the whole series is squeezed back.
    NSTimeInterval start = [self.samples[kept.firstObject.unsignedIntegerValue][@"Date"] timeIntervalSince1970];
    NSTimeInterval end = [self.samples[kept.lastObject.unsignedIntegerValue][@"Date"] timeIntervalSince1970];
    for (NSUInteger k = 0; k < nodes; k++) {
        NSUInteger index = kept[k].unsignedIntegerValue;
        if (end > start) {
            node[k].fraction = ([self.samples[index][@"Date"] timeIntervalSince1970] - start) / (end - start);
        }
        node[k].point.x = left + (CGFloat)node[k].fraction * plotWidth;
    }
    CGFloat gap = MIN(10.0, plotWidth / (CGFloat)MAX(nodes - 1, (NSUInteger)1) * 0.6);
    for (NSUInteger k = 1; k < nodes; k++) node[k].point.x = MAX(node[k].point.x, node[k - 1].point.x + gap);
    CGFloat overflow = node[nodes - 1].point.x - (left + plotWidth);
    if (overflow > 0.5) {
        CGFloat span = MAX(node[nodes - 1].point.x - left, 1);
        for (NSUInteger k = 0; k < nodes; k++) node[k].point.x -= overflow * ((node[k].point.x - left) / span);
    }

    // Breathing room above and below keeps a flat-looking series off the edges.
    CGFloat range = (CGFloat)(maximum - minimum);
    CGFloat breathing = range > 0 ? range * 0.14 : MAX(fabs(maximum) * 0.02, 1024.0);
    CGFloat lower = (CGFloat)minimum - breathing, upper = (CGFloat)maximum + breathing;
    for (NSUInteger k = 0; k < nodes; k++) {
        CGFloat position = upper > lower ? ((CGFloat)node[k].bytes - lower) / (upper - lower) : 0.5;
        node[k].point.y = top + (1.0 - MIN(MAX(position, 0), 1)) * plotHeight;
    }

    CGFloat baseY = top + plotHeight;
    UIBezierPath *baseline = [UIBezierPath bezierPath];
    [baseline moveToPoint:CGPointMake(left, baseY + 0.5)];
    [baseline addLineToPoint:CGPointMake(width - right, baseY + 0.5)];
    _baseline.path = baseline.CGPath;
    _baseline.strokeColor = [WQMHairlineColor() resolvedColorWithTraitCollection:traits].CGColor;

    // One path for the line, broken where samples are not comparable; the fill
    // closes each connected run down to the baseline.
    UIBezierPath *line = [UIBezierPath bezierPath];
    UIBezierPath *area = [UIBezierPath bezierPath];
    UIBezierPath *dots = [UIBezierPath bezierPath];
    NSUInteger runStart = 0;
    for (NSUInteger k = 0; k < nodes; k++) {
        if (k == 0 || !node[k].connectsPrevious) [line moveToPoint:node[k].point];
        else [line addLineToPoint:node[k].point];
        BOOL runEnds = k + 1 == nodes || !node[k + 1].connectsPrevious;
        if (!runEnds) continue;
        if (k > runStart) {
            [area moveToPoint:CGPointMake(node[runStart].point.x, baseY)];
            for (NSUInteger r = runStart; r <= k; r++) [area addLineToPoint:node[r].point];
            [area addLineToPoint:CGPointMake(node[k].point.x, baseY)];
            [area closePath];
        } else if (k + 1 < nodes) {
            // An isolated sample keeps a dot: a single measurement is still a data point.
            [dots appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(node[k].point.x - 2.5, node[k].point.y - 2.5, 5, 5)]];
        }
        runStart = k + 1;
    }
    _line.path = line.CGPath;
    _line.strokeColor = tone.CGColor;
    _fillMask.path = area.CGPath;
    _fill.colors = @[(id)[tone colorWithAlphaComponent:0.2].CGColor, (id)[tone colorWithAlphaComponent:0].CGColor];
    _dots.path = dots.CGPath;
    _dots.fillColor = [UIColor.secondaryLabelColor resolvedColorWithTraitCollection:traits].CGColor;

    CGPoint last = node[nodes - 1].point;
    free(node);
    CGRect dot = CGRectMake(last.x - 4, last.y - 4, 8, 8);
    _endDot.path = [UIBezierPath bezierPathWithOvalInRect:dot].CGPath;
    _endDot.fillColor = tone.CGColor;
    // The ring is drawn around its own centre so it can grow in place.
    _ring.frame = dot;
    _ring.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 8, 8)].CGPath;
    _ring.fillColor = tone.CGColor;
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    // The system drops endless animations when the view leaves the screen or the app goes away.
    if (self.window && _played) [self startBreathing];
}

- (void)startBreathing
{
    if (WQMTheme.shouldReduceMotion || [_ring animationForKey:@"wqm.breathe"]) return;
    CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    grow.fromValue = @1;
    grow.toValue = @3.2;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.5;
    fade.toValue = @0;
    CAAnimationGroup *breathe = [CAAnimationGroup animation];
    breathe.animations = @[grow, fade];
    breathe.duration = 1.8;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_ring addAnimation:breathe forKey:@"wqm.breathe"];
}

- (void)playEntrance
{
    if (_played) return;
    _played = YES;
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    [self layoutIfNeeded];
    CFTimeInterval now = CACurrentMediaTime();

    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.duration = 1.1;
    draw.timingFunction = WQMMotionEaseOutFunction();
    [_line addAnimation:draw forKey:@"wqm.draw"];

    CABasicAnimation *fill = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fill.fromValue = @0;
    fill.toValue = @1;
    fill.duration = 0.6;
    fill.beginTime = now + 0.6;
    fill.fillMode = kCAFillModeBackwards;
    [_fill addAnimation:fill forKey:@"wqm.fill"];

    for (CALayer *layer in @[_endDot, _dots]) {
        CABasicAnimation *appear = [CABasicAnimation animationWithKeyPath:@"opacity"];
        appear.fromValue = @0;
        appear.toValue = @1;
        appear.duration = 0.25;
        appear.beginTime = now + 0.95;
        appear.fillMode = kCAFillModeBackwards;
        [layer addAnimation:appear forKey:@"wqm.appear"];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf startBreathing];
    });
}

@end

#pragma mark - Divergence bar

/// A thin centre line; growth grows a red bar to the right of it, shrinkage a
/// green bar to the left, as long as the change against the largest one.
@interface WQMDivergenceBarView : UIView
/// -1…1; NaN hides the bar (nothing to compare).
- (void)setShare:(double)share animated:(BOOL)animated delay:(NSTimeInterval)delay;
/// Holds the bar at the centre line until the next setShare, so it can grow out.
- (void)collapse;
@end

@implementation WQMDivergenceBarView {
    UIView *_centre;
    UIView *_bar;
    double _share;
    BOOL _collapsed;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _centre = [UIView new];
        _centre.backgroundColor = WQMHairlineColor();
        _bar = [UIView new];
        _bar.layer.cornerRadius = 4;
        _bar.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_centre];
        [self addSubview:_bar];
        _share = 0;
    }
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 22);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat mid = round(CGRectGetMidX(bounds));
    _centre.frame = CGRectMake(mid - 0.5, 0, 1, bounds.size.height);
    [self placeBar];
}

- (void)placeBar
{
    CGRect bounds = self.bounds;
    CGFloat mid = round(CGRectGetMidX(bounds));
    CGFloat half = MAX(0, bounds.size.width / 2 - 2);
    CGFloat y = round((bounds.size.height - 8) / 2);
    if (isnan(_share)) {
        _bar.hidden = YES;
        _bar.frame = CGRectMake(mid, y, 0, 8);
        return;
    }
    _bar.hidden = NO;
    if (_collapsed) {
        _bar.frame = CGRectMake(mid, y, 0, 8);
        return;
    }
    CGFloat length = (CGFloat)fabs(_share) * half;
    // No change still shows a small mark on the line.
    if (_share == 0) {
        _bar.frame = CGRectMake(mid - 2, y, 4, 8);
        _bar.backgroundColor = UIColor.tertiaryLabelColor;
        return;
    }
    length = MAX(length, 4);
    _bar.backgroundColor = _share > 0 ? UIColor.systemRedColor : UIColor.systemGreenColor;
    _bar.frame = _share > 0 ? CGRectMake(mid, y, length, 8) : CGRectMake(mid - length, y, length, 8);
}

- (void)setShare:(double)share animated:(BOOL)animated delay:(NSTimeInterval)delay
{
    _share = share;
    _collapsed = NO;
    if (!animated || WQMTheme.shouldReduceMotion || !self.window) {
        [self placeBar];
        return;
    }
    [UIView animateWithDuration:0.6 delay:delay usingSpringWithDamping:0.72 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [self placeBar]; } completion:nil];
}

/// Starts the bar at the centre line, so a later animated share grows it out.
- (void)collapse
{
    _collapsed = YES;
    [self placeBar];
}

@end

#pragma mark - Cells

/// One app on a soft grey capsule: icon disc, name and size, the divergence
/// bar, the signed change and a chevron.
@interface WQMChangeRankCell : UITableViewCell
@property (nonatomic, strong, readonly) WQMDivergenceBarView *barView;
- (void)configureWithApp:(WQMAppModel *)app change:(nullable NSNumber *)change share:(double)share
                animated:(BOOL)animated delay:(NSTimeInterval)delay;
@end

@implementation WQMChangeRankCell {
    UIView *_capsule;
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_sizeLabel;
    UILabel *_valueLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _capsule = [UIView new];
        _capsule.backgroundColor = WQMSoftFillColor();
        _capsule.layer.cornerRadius = 30;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_capsule];

        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:44 iconSide:28];
        _disc.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_disc.widthAnchor constraintEqualToConstant:44],
                                                  [_disc.heightAnchor constraintEqualToConstant:44]]];
        [_disc setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_disc setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _nameLabel = WQMMakeLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor, 1);
        _sizeLabel = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption2, 20)),
                                     UIColor.secondaryLabelColor, 1);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _sizeLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        NSLayoutConstraint *textWidth = [texts.widthAnchor constraintEqualToConstant:88];
        textWidth.priority = UILayoutPriorityDefaultHigh;
        textWidth.active = YES;
        [texts.widthAnchor constraintGreaterThanOrEqualToConstant:64].active = YES;

        _barView = [WQMDivergenceBarView new];
        [_barView.widthAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
        [_barView.heightAnchor constraintEqualToConstant:22].active = YES;
        [_barView setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [_barView setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _valueLabel = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24)),
                                      UIColor.secondaryLabelColor, 1);
        _valueLabel.textAlignment = NSTextAlignmentRight;
        [_valueLabel.widthAnchor constraintGreaterThanOrEqualToConstant:72].active = YES;
        [_valueLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_valueLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleMedium]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts, _barView, _valueLabel, chevron]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        [row setCustomSpacing:12 afterView:_disc];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [_capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_capsule.heightAnchor constraintGreaterThanOrEqualToConstant:64],
            [row.topAnchor constraintEqualToAnchor:_capsule.topAnchor constant:10],
            [row.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:10],
            [row.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:_capsule.bottomAnchor constant:-10],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)configureWithApp:(WQMAppModel *)app change:(NSNumber *)change share:(double)share
                animated:(BOOL)animated delay:(NSTimeInterval)delay
{
    [_disc setBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    _nameLabel.text = app.displayName;
    _sizeLabel.text = app.formattedSize;
    long long delta = change.longLongValue;
    NSString *value = change != nil ? WQMChangesSignedBytes(delta) : @"—";
    UIColor *tone = change != nil ? WQMChangesTone(delta, UIColor.secondaryLabelColor) : UIColor.tertiaryLabelColor;
    if (animated && ![_valueLabel.text isEqualToString:value] && !WQMTheme.shouldReduceMotion && self.window) {
        UILabel *label = _valueLabel;
        WQMMotionSwapText(label, ^{ label.text = value; label.textColor = tone; });
    } else {
        _valueLabel.text = value;
        _valueLabel.textColor = tone;
    }
    [_barView setShare:change != nil ? share : NAN animated:animated delay:delay];
    self.accessibilityLabel = app.displayName;
    self.accessibilityValue = change != nil
        ? [NSString stringWithFormat:@"%@，%@", app.formattedSize, value]
        : [NSString stringWithFormat:@"%@，%@", app.formattedSize, WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描")];
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_capsule, highlighted);
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView, _capsule]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

/// One scan of one app on a time line: a node on a vertical rule, the date,
/// the size and the change from the scan before.
@interface WQMChangeTimelineCell : UITableViewCell
- (void)configureWithDate:(NSDate *)date bytes:(unsigned long long)bytes change:(nullable NSNumber *)change
                    first:(BOOL)first last:(BOOL)last;
@end

@implementation WQMChangeTimelineCell {
    UIView *_upper;
    UIView *_lower;
    UIView *_node;
    UILabel *_dateLabel;
    UILabel *_sizeLabel;
    UILabel *_changeLabel;
    UIColor *_nodeColor;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _nodeColor = UIColor.tertiaryLabelColor;
        // The node's border is a CGColor and has to be resolved again in the other appearance.
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMChangeTimelineCell *cell, __unused UITraitCollection *previous) { [cell updateNode]; }];
        _upper = [UIView new];
        _lower = [UIView new];
        for (UIView *rule in @[_upper, _lower]) {
            rule.backgroundColor = WQMHairlineColor();
            rule.translatesAutoresizingMaskIntoConstraints = NO;
            [self.contentView addSubview:rule];
        }
        _node = [UIView new];
        _node.layer.cornerRadius = 6;
        _node.layer.borderWidth = 3;
        _node.backgroundColor = UIColor.systemBackgroundColor;
        _node.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_node];

        _dateLabel = WQMMakeLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor, 0);
        _sizeLabel = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22)),
                                     UIColor.secondaryLabelColor, 1);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_dateLabel, _sizeLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        _changeLabel = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24)),
                                       UIColor.secondaryLabelColor, 1);
        [_changeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_changeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[texts, _changeLabel]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];

        UILayoutGuide *rail = [UILayoutGuide new];
        [self.contentView addLayoutGuide:rail];
        [NSLayoutConstraint activateConstraints:@[
            [rail.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:22],
            [rail.widthAnchor constraintEqualToConstant:12],
            [_node.centerXAnchor constraintEqualToAnchor:rail.centerXAnchor],
            [_node.centerYAnchor constraintEqualToAnchor:_dateLabel.centerYAnchor],
            [_node.widthAnchor constraintEqualToConstant:12],
            [_node.heightAnchor constraintEqualToConstant:12],
            [_upper.centerXAnchor constraintEqualToAnchor:rail.centerXAnchor],
            [_upper.widthAnchor constraintEqualToConstant:2],
            [_upper.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_upper.bottomAnchor constraintEqualToAnchor:_node.topAnchor],
            [_lower.centerXAnchor constraintEqualToAnchor:rail.centerXAnchor],
            [_lower.widthAnchor constraintEqualToConstant:2],
            [_lower.topAnchor constraintEqualToAnchor:_node.bottomAnchor],
            [_lower.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [row.leadingAnchor constraintEqualToAnchor:rail.trailingAnchor constant:16],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)configureWithDate:(NSDate *)date bytes:(unsigned long long)bytes change:(NSNumber *)change
                    first:(BOOL)first last:(BOOL)last
{
    _dateLabel.text = WQMFormatDate(date, NSDateFormatterMediumStyle, NSDateFormatterShortStyle);
    _sizeLabel.text = WQMFormatBytes(bytes);
    long long delta = change.longLongValue;
    _changeLabel.text = change != nil ? WQMChangesSignedBytes(delta) : @"—";
    UIColor *tone = change != nil ? WQMChangesTone(delta, UIColor.secondaryLabelColor) : UIColor.tertiaryLabelColor;
    _changeLabel.textColor = tone;
    // The newest scan's node takes the colour of its change; the rest stay quiet.
    _nodeColor = first && change != nil && delta != 0 ? tone : UIColor.tertiaryLabelColor;
    [self updateNode];
    _upper.hidden = first;
    _lower.hidden = last;
    self.accessibilityLabel = _dateLabel.text;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@", _sizeLabel.text, _changeLabel.text];
}

- (void)updateNode
{
    _node.layer.borderColor = [_nodeColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

/// The empty state of either list.
@interface WQMChangeEmptyCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *messageLabel;
@end

@implementation WQMChangeEmptyCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIView *capsule = [UIView new];
        capsule.backgroundColor = WQMSoftFillColor();
        capsule.layer.cornerRadius = 24;
        capsule.layer.cornerCurve = kCACornerCurveContinuous;
        capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:capsule];
        _messageLabel = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], UIColor.secondaryLabelColor, 0);
        _messageLabel.textAlignment = NSTextAlignmentCenter;
        _messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [capsule addSubview:_messageLabel];
        [NSLayoutConstraint activateConstraints:@[
            [capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_messageLabel.topAnchor constraintEqualToAnchor:capsule.topAnchor constant:20],
            [_messageLabel.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:16],
            [_messageLabel.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-16],
            [_messageLabel.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor constant:-20],
        ]];
    }
    return self;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    // Entrance and press animations write alpha/transform on the cell
    // and its card; a reused cell must not inherit a half-faded or
    // scaled state from the row it used to be.
    for (UIView *view in @[self, self.contentView]) {
        [view.layer removeAllAnimations];
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }
}

@end

#pragma mark - Controller

@interface WQMStorageChangesViewController ()
@property (nonatomic, copy) NSArray<WQMAppModel *> *apps;
@property (nonatomic, strong) WQMAppModel *selectedApp;
@property (nonatomic, copy) NSArray<NSDictionary *> *samples;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *deltas;
@property (nonatomic) WQMStorageWindow window;
@property (nonatomic) unsigned long long knownBytes;
@property (nonatomic) long long totalDelta;
@property (nonatomic) BOOL hasTotalDelta;
@end

@implementation WQMStorageChangesViewController {
    NSArray<NSDictionary *> *_totals;
    UILabel *_windowLabel;
    UILabel *_countLabel;
    UILabel *_figureLabel;
    UILabel *_detailSummaryLabel;
    WQMStorageTrendView *_trend;
    WQMSlidingSegmentView *_windowControl;
    UIView *_footerContainer;
    UILabel *_footerLabel;
    WQMMotionCounter *_counter;
    double _figureShown;
    /// The figure is a change (signed) in the overview, a size in the detail.
    BOOL _figureSigned;
    /// Until the entrance runs, the divergence bars wait at the centre line.
    BOOL _barsRevealed;
    BOOL _entered;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) self.apps = apps;
    return self;
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [self initWithApps:@[]];
    if (self) self.selectedApp = app;
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = self.selectedApp ? self.selectedApp.displayName : WQML(@"SPACE_CHANGES", @"空间变化");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"storage.changes.table";
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(4, 0, 82, 0);
    self.tableView.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, 82, 0);
    [self.tableView registerClass:WQMChangeRankCell.class forCellReuseIdentifier:@"rank"];
    [self.tableView registerClass:WQMChangeTimelineCell.class forCellReuseIdentifier:@"timeline"];
    [self.tableView registerClass:WQMChangeEmptyCell.class forCellReuseIdentifier:@"empty"];
    _counter = [WQMMotionCounter new];
    _barsRevealed = WQMTheme.shouldReduceMotion;

    if (self.selectedApp) {
        self.samples = [[[WQMScanHistory samplesForApp:self.selectedApp] reverseObjectEnumerator] allObjects];
        UIBarButtonItem *lens = [[UIBarButtonItem alloc] initWithTitle:WQML(@"LENS_TITLE", @"文件浏览")
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(openLens)];
        UIBarButtonItem *directories = [[UIBarButtonItem alloc] initWithTitle:WQML(@"DIR_SHORT", @"目录")
                                                                       style:UIBarButtonItemStylePlain
                                                                      target:self
                                                                      action:@selector(openDirectories)];
        directories.accessibilityIdentifier = @"storage.detail.directories";
        self.navigationItem.rightBarButtonItems = @[lens, directories];
        [self configureDetailHeader];
    } else {
        _totals = [WQMScanHistory totalSamples];
        [self configureWindowHeader];
        [self reloadRankingAnimated:NO];
    }
    [self configureFooter];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_entered) return;
    _entered = YES;
    [self.tableView layoutIfNeeded];
    [self playEntrance];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self fitTableView:self.tableView.tableHeaderView header:YES];
    [self fitTableView:self.tableView.tableFooterView header:NO];
}

- (void)fitTableView:(UIView *)view header:(BOOL)header
{
    CGFloat width = self.tableView.bounds.size.width;
    if (!view || width <= 0) return;
    CGSize size = [view systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                     withHorizontalFittingPriority:UILayoutPriorityRequired
                           verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (view.frame.size.width == width && view.frame.size.height == ceil(size.height)) return;
    view.frame = CGRectMake(0, 0, width, ceil(size.height));
    if (header) self.tableView.tableHeaderView = view;
    else self.tableView.tableFooterView = view;
}

#pragma mark Header

/// The white card and the title of the list under it, in one header.
- (UIView *)headerWithCard:(UIView *)card title:(NSString *)title note:(nullable NSString *)note
{
    UILabel *heading = WQMMakeLabel(WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34), UIColor.labelColor, 0);
    heading.text = title;
    heading.accessibilityTraits = UIAccessibilityTraitHeader;
    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObject:heading];
    if (note.length) {
        UILabel *legend = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 1);
        legend.text = note;
        [legend setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [legend setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [parts addObject:legend];
    }
    UIStackView *headingRow = [[UIStackView alloc] initWithArrangedSubviews:parts];
    headingRow.alignment = UIStackViewAlignmentFirstBaseline;
    headingRow.spacing = 8;
    headingRow.layoutMarginsRelativeArrangement = YES;
    headingRow.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 4, 0, 4);

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[card, headingRow]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 24;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 300)];
    [container addSubview:stack];
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:container.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:container.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-12],
        [stack.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
        fill,
    ]];
    return container;
}

/// The card: a line of context, the big figure, the chart with its dates, and whatever follows.
- (WQMHeroCardView *)cardWithTrendSamples:(NSArray<NSDictionary *> *)samples
                                 coverage:(nullable NSString *)coverage
                              figureTrail:(nullable NSString *)figureTrail
                                  summary:(nullable UIView *)summary
                                   extras:(NSArray<UIView *> *)extras
{
    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    UIFont *small = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _windowLabel = WQMMakeLabel(small, UIColor.secondaryLabelColor, 1);
    _countLabel = WQMMakeLabel(small, UIColor.secondaryLabelColor, 1);
    _countLabel.textAlignment = NSTextAlignmentRight;
    [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *context = [[UIStackView alloc] initWithArrangedSubviews:@[_windowLabel, _countLabel]];
    context.spacing = 8;

    _figureLabel = [UILabel new];
    _figureLabel.numberOfLines = 1;
    _figureLabel.adjustsFontSizeToFitWidth = YES;
    _figureLabel.minimumScaleFactor = 0.6;
    [_figureLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *figureParts = [NSMutableArray arrayWithObject:_figureLabel];
    if (figureTrail.length) {
        UILabel *trail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], UIColor.secondaryLabelColor, 1);
        trail.text = figureTrail;
        [figureParts addObject:trail];
    } else {
        // Something has to take the rest of the row, or the figure's tight hugging narrows the whole card.
        UIView *rest = [UIView new];
        [rest setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [figureParts addObject:rest];
    }
    UIStackView *figure = [[UIStackView alloc] initWithArrangedSubviews:figureParts];
    figure.alignment = UIStackViewAlignmentLastBaseline;
    figure.spacing = 8;

    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:context, figure, nil];
    if (summary) [views addObject:summary];
    if (samples.count >= 2) {
        _trend = [WQMStorageTrendView new];
        _trend.samples = samples;
        _trend.isAccessibilityElement = YES;
        [_trend.heightAnchor constraintEqualToConstant:118].active = YES;
        [views addObject:_trend];

        UIFont *axisFont = WQMScaledFont(11, UIFontWeightRegular, UIFontTextStyleCaption2, 18);
        UILabel *from = WQMMakeLabel(axisFont, UIColor.tertiaryLabelColor, 1);
        UILabel *to = WQMMakeLabel(axisFont, UIColor.tertiaryLabelColor, 1);
        to.textAlignment = NSTextAlignmentRight;
        from.text = [self axisTextForDate:samples.firstObject[@"Date"]];
        to.text = [self axisTextForDate:samples.lastObject[@"Date"]];
        UIStackView *axis = [[UIStackView alloc] initWithArrangedSubviews:@[from, to]];
        axis.distribution = UIStackViewDistributionFillEqually;
        axis.isAccessibilityElement = NO;
        axis.accessibilityElementsHidden = YES;
        [views addObject:axis];
        if (coverage.length) {
            UILabel *coverageLabel = WQMMakeLabel(WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption2, 20),
                                                     UIColor.tertiaryLabelColor, 0);
            coverageLabel.accessibilityIdentifier = @"storage.total.coverage";
            coverageLabel.text = coverage;
            [views addObject:coverageLabel];
        }
    }
    [views addObjectsFromArray:extras];

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:views];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 4;
    [content setCustomSpacing:8 afterView:figure];
    if (summary) [content setCustomSpacing:10 afterView:summary];
    if (_trend) [content setCustomSpacing:2 afterView:_trend];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    if (extras.count) [content setCustomSpacing:14 afterView:views[views.count - extras.count - 1]];
    return card;
}

- (NSString *)axisTextForDate:(NSDate *)date
{
    if (!date) return @"";
    if ([NSCalendar.currentCalendar isDateInToday:date]) return WQML(@"SPACE_AXIS_TODAY", @"今天");
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    [formatter setLocalizedDateFormatFromTemplate:@"MMMd"];
    return [formatter stringFromDate:date];
}

- (NSString *)relativeTextForDate:(NSDate *)date
{
    if (!date) return nil;
    // A scan stamped a moment ahead of the clock still reads as just now, never "in 0 seconds".
    if (date.timeIntervalSinceNow > -60) return WQML(@"TIME_JUST_NOW", @"刚刚");
    NSRelativeDateTimeFormatter *formatter = [NSRelativeDateTimeFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    formatter.unitsStyle = NSRelativeDateTimeFormatterUnitsStyleFull;
    return [formatter localizedStringForDate:date relativeToDate:[NSDate date]];
}

- (void)configureWindowHeader
{
    NSArray<NSDictionary *> *totals = _totals;
    _windowControl = [[WQMSlidingSegmentView alloc] initWithTitles:@[
        WQML(@"SPACE_WINDOW_PREVIOUS", @"较上次"),
        WQML(@"SPACE_WINDOW_7D", @"近 7 天"),
        WQML(@"SPACE_WINDOW_30D", @"近 30 天"),
    ]];
    _windowControl.onCard = YES;
    _windowControl.accessibilityIdentifier = @"storage.window";
    [_windowControl addTarget:self action:@selector(windowChanged:) forControlEvents:UIControlEventValueChanged];

    NSString *coverage = totals.count >= 2
        ? [NSString stringWithFormat:WQML(@"SPACE_TOTAL_TREND_COVERAGE", @"最新数据点包含 %lu 个 App。测量范围或容器变化时，曲线断开。"),
           (unsigned long)[totals.lastObject[@"AppCount"] unsignedIntegerValue]]
        : nil;
    WQMHeroCardView *card = [self cardWithTrendSamples:totals
                                              coverage:coverage
                                           figureTrail:WQML(@"SPACE_ALL_APP_DATA", @"全部 App 数据")
                                               summary:nil
                                                extras:@[_windowControl]];
    _figureSigned = YES;
    if (_trend) {
        _trend.accessibilityLabel = WQML(@"SPACE_TOTAL_TREND_ACCESSIBILITY", @"已测 App 合计占用趋势图。");
        _trend.accessibilityIdentifier = @"storage.total.trend";
        [self decorateChart:_trend withSamples:totals];
    }
    NSUInteger apps = totals.count ? [totals.lastObject[@"AppCount"] unsignedIntegerValue] : 0;
    _countLabel.text = apps ? [NSString stringWithFormat:WQML(@"APP_DATA_CAPTION_COUNT", @"%lu 个 App"), (unsigned long)apps] : nil;
    _countLabel.hidden = apps == 0;
    self.tableView.tableHeaderView = [self headerWithCard:card
                                                    title:WQML(@"SPACE_WHO_CHANGED", @"谁变了")
                                                     note:WQML(@"SPACE_DIVERGE_LEGEND", @"← 变小 · 变大 →")];
}

- (void)configureDetailHeader
{
    NSArray<NSDictionary *> *chronological = [[self.samples reverseObjectEnumerator] allObjects];
    _detailSummaryLabel = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
    _detailSummaryLabel.accessibilityIdentifier = @"storage.detail.summary";
    _detailSummaryLabel.attributedText = [self detailSummaryText];
    // VoiceOver hears the whole sentence, current size first: the card shows the size apart.
    _detailSummaryLabel.accessibilityLabel = [NSString stringWithFormat:
        WQML(@"SPACE_DETAIL_SUMMARY", @"当前 %@ · 较上次 %@ · 近 7 天 %@"),
        self.samples.count ? WQMFormatBytes([self.samples.firstObject[@"Bytes"] unsignedLongLongValue])
                           : WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描"),
        [self changeTextForDays:0], [self changeTextForDays:7]];
    WQMHeroCardView *card = [self cardWithTrendSamples:chronological coverage:nil figureTrail:nil
                                               summary:_detailSummaryLabel extras:@[]];
    _figureSigned = NO;
    _windowLabel.text = WQML(@"SPACE_DETAIL_CURRENT", @"当前占用");
    NSString *latest = [self relativeTextForDate:self.samples.firstObject[@"Date"]];
    _countLabel.text = latest;
    _countLabel.hidden = latest.length == 0;
    if (_trend) {
        _trend.accessibilityLabel = WQML(@"SPACE_TREND_ACCESSIBILITY", @"占用趋势图，具体时间和大小见下方记录。");
        _trend.accessibilityIdentifier = @"storage.trend.chart";
        [self decorateChart:_trend withSamples:chronological];
    }
    [self showFigureAnimated:NO];
    self.tableView.tableHeaderView = [self headerWithCard:card title:WQML(@"SPACE_SAMPLES", @"扫描记录") note:nil];
}

- (void)configureFooter
{
    _footerLabel = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
    _footerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 80)];
    [container addSubview:_footerLabel];
    NSLayoutConstraint *fill = [_footerLabel.widthAnchor constraintEqualToAnchor:container.widthAnchor constant:-48];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [_footerLabel.topAnchor constraintEqualToAnchor:container.topAnchor constant:8],
        [_footerLabel.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-16],
        [_footerLabel.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [_footerLabel.widthAnchor constraintLessThanOrEqualToConstant:744],
        fill,
    ]];
    _footerContainer = container;
    [self updateFooter];
    self.tableView.tableFooterView = container;
}

- (void)updateFooter
{
    NSString *history = WQML(@"SPACE_HISTORY_FOOTER", @"仅记录扫描时测得的大小，保留最近 60 次扫描。首次记录、缺失测量或容器更换后重新累计；变化不等同于可清理空间。");
    if (self.selectedApp) {
        _footerLabel.text = history;
    } else {
        NSString *change = self.hasTotalDelta ? [self signedBytes:self.totalDelta] : @"—";
        NSString *summary = [NSString stringWithFormat:WQML(@"SPACE_TOTAL_SUMMARY", @"已知占用 %@ · 可比 App 合计变化 %@"),
                             WQMFormatBytes(self.knownBytes), change];
        _footerLabel.text = [summary stringByAppendingFormat:@"\n%@", history];
    }
    [_footerContainer setNeedsLayout];
    [self.view setNeedsLayout];
}

#pragma mark Figure

/// The overview's context line: the window, and when the latest scan was or how many scans it spans.
- (void)updateWindowLabel
{
    NSString *name = @[WQML(@"SPACE_WINDOW_PREVIOUS", @"较上次"),
                       WQML(@"SPACE_WINDOW_7D", @"近 7 天"),
                       WQML(@"SPACE_WINDOW_30D", @"近 30 天")][(NSUInteger)self.window];
    NSString *detail = nil;
    NSDate *latest = _totals.lastObject[@"Date"];
    if (latest) {
        NSInteger days = [self windowDays];
        if (days == 0) {
            detail = [self relativeTextForDate:latest];
        } else {
            NSDate *cutoff = [latest dateByAddingTimeInterval:-(NSTimeInterval)days * 24 * 60 * 60];
            NSUInteger scans = 0;
            for (NSDictionary *sample in _totals) if ([sample[@"Date"] compare:cutoff] != NSOrderedAscending) scans++;
            detail = [NSString stringWithFormat:WQML(@"SPACE_SCAN_COUNT", @"%lu 次扫描"), (unsigned long)scans];
        }
    }
    NSString *text = detail.length ? [NSString stringWithFormat:@"%@ · %@", name, detail] : name;
    BOOL animated = _entered && !WQMTheme.shouldReduceMotion && self.view.window && _windowLabel.text.length;
    if (animated && ![_windowLabel.text isEqualToString:text]) {
        UILabel *label = _windowLabel;
        WQMMotionSwapText(label, ^{ label.text = text; });
    } else {
        _windowLabel.text = text;
    }
}

- (double)figureTarget
{
    if (_figureSigned) return self.hasTotalDelta ? (double)self.totalDelta : 0;
    return self.samples.count ? [self.samples.firstObject[@"Bytes"] doubleValue] : 0;
}

- (BOOL)figureKnown
{
    return _figureSigned ? self.hasTotalDelta : self.samples.count > 0;
}

/// Counts the figure from what is on screen to its target, or sets it straight.
- (void)showFigureAnimated:(BOOL)animated
{
    double target = [self figureTarget];
    if (![self figureKnown]) {
        [_counter stop];
        _figureShown = 0;
        [self renderFigure:0];
        return;
    }
    if (!animated || WQMTheme.shouldReduceMotion || target == _figureShown) {
        [_counter stop];
        _figureShown = target;
        [self renderFigure:target];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_counter countFrom:_figureShown to:target duration:_entered ? 0.5 : 0.9 update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_figureShown = value;
        [self renderFigure:value];
    }];
}

- (void)renderFigure:(double)value
{
    if (![self figureKnown]) {
        _figureLabel.attributedText = WQMChangesFigureText(@"—", UIColor.labelColor);
        _figureLabel.accessibilityLabel = WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描");
        return;
    }
    if (_figureSigned) {
        long long change = llround(value);
        // The colour follows the target, so a count from red to green does not flicker through grey.
        long long target = self.totalDelta;
        _figureLabel.attributedText = WQMChangesFigureText(WQMChangesSignedBytes(change), WQMChangesTone(target, UIColor.labelColor));
        _figureLabel.accessibilityLabel = WQMChangesSignedBytes(target);
    } else {
        unsigned long long bytes = value > 0 ? (unsigned long long)llround(value) : 0;
        _figureLabel.attributedText = WQMChangesFigureText(WQMFormatBytes(bytes), UIColor.labelColor);
        _figureLabel.accessibilityLabel = WQMFormatBytes((unsigned long long)[self figureTarget]);
    }
}

#pragma mark Entrance

- (void)playEntrance
{
    BOOL motion = !WQMTheme.shouldReduceMotion;
    [_trend playEntrance];
    if (motion && [self figureKnown]) {
        _figureShown = 0;
        [self renderFigure:0];
        [self showFigureAnimated:YES];
    } else {
        [self showFigureAnimated:NO];
    }
    if (self.selectedApp) {
        if (!motion) return;
        NSArray<UITableViewCell *> *cells = [self.tableView.visibleCells sortedArrayUsingComparator:^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
        }];
        [cells enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, __unused BOOL *stop) {
            WQMMotionRiseIn(cell, 0.5, 0.15 + MIN(index, 8) * 0.05);
        }];
        return;
    }
    _barsRevealed = YES;
    NSArray<NSIndexPath *> *visible = [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
    [visible enumerateObjectsUsingBlock:^(NSIndexPath *indexPath, NSUInteger index, __unused BOOL *stop) {
        WQMChangeRankCell *cell = (WQMChangeRankCell *)[self.tableView cellForRowAtIndexPath:indexPath];
        if (![cell isKindOfClass:WQMChangeRankCell.class]) return;
        [self configureRankCell:cell atIndexPath:indexPath animated:motion delay:0.2 + MIN(index, 10) * 0.07];
    }];
}

#pragma mark Ranking

- (void)windowChanged:(WQMSlidingSegmentView *)control
{
    self.window = (WQMStorageWindow)control.selectedIndex;
    [self reloadRankingAnimated:YES];
}

- (NSInteger)windowDays
{
    if (self.window == WQMStorageWindowSevenDays) return 7;
    if (self.window == WQMStorageWindowThirtyDays) return 30;
    return 0;
}

- (void)reloadRankingAnimated:(BOOL)animated
{
    NSArray<WQMAppModel *> *before = self.apps;
    NSInteger days = [self windowDays];
    NSMutableDictionary<NSString *, NSNumber *> *deltas = [NSMutableDictionary new];
    unsigned long long knownBytes = 0;
    long long totalDelta = 0;
    for (WQMAppModel *app in self.apps) {
        if (app.sizeKnown) knownBytes += app.dataSize;
        NSNumber *delta = days > 0 ? [WQMScanHistory changeForApp:app overDays:days] : [WQMScanHistory changeForApp:app];
        if (delta != nil) {
            deltas[app.bundleIdentifier] = delta;
            totalDelta += delta.longLongValue;
        }
    }
    self.deltas = deltas;
    self.knownBytes = knownBytes;
    self.totalDelta = totalDelta;
    self.hasTotalDelta = deltas.count > 0;
    self.apps = [self.apps sortedArrayUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
        NSNumber *x = deltas[a.bundleIdentifier], *y = deltas[b.bundleIdentifier];
        if (x == nil || y == nil) {
            if (x != nil) return NSOrderedAscending;
            if (y != nil) return NSOrderedDescending;
        } else {
            NSComparisonResult order = [y compare:x];
            if (order != NSOrderedSame) return order;
        }
        NSComparisonResult name = [a.displayName localizedStandardCompare:b.displayName];
        return name != NSOrderedSame ? name : [a.bundleIdentifier compare:b.bundleIdentifier];
    }];
    [self updateWindowLabel];
    [self updateFooter];

    BOOL motion = animated && self.isViewLoaded && self.view.window && !WQMTheme.shouldReduceMotion && self.apps.count;
    [self showFigureAnimated:motion];
    if (!motion) {
        [self.tableView reloadData];
        return;
    }
    // Rows move to their new places instead of the table blinking; then each
    // visible row grows or shrinks its bar to the new window.
    NSArray<WQMAppModel *> *after = self.apps;
    [self.tableView performBatchUpdates:^{
        [before enumerateObjectsUsingBlock:^(WQMAppModel *app, NSUInteger from, __unused BOOL *stop) {
            NSUInteger to = [after indexOfObjectIdenticalTo:app];
            if (to == NSNotFound || to == from) return;
            [self.tableView moveRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)from inSection:0]
                                   toIndexPath:[NSIndexPath indexPathForRow:(NSInteger)to inSection:0]];
        }];
    } completion:nil];
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        WQMChangeRankCell *cell = (WQMChangeRankCell *)[self.tableView cellForRowAtIndexPath:indexPath];
        if ([cell isKindOfClass:WQMChangeRankCell.class]) [self configureRankCell:cell atIndexPath:indexPath animated:YES delay:0];
    }
}

/// The largest change of this window, for the bar lengths.
- (double)largestChange
{
    double largest = 0;
    for (NSNumber *delta in self.deltas.allValues) largest = MAX(largest, fabs(delta.doubleValue));
    return largest;
}

- (void)configureRankCell:(WQMChangeRankCell *)cell atIndexPath:(NSIndexPath *)indexPath
                 animated:(BOOL)animated delay:(NSTimeInterval)delay
{
    WQMAppModel *app = self.apps[(NSUInteger)indexPath.row];
    NSNumber *delta = self.deltas[app.bundleIdentifier];
    double largest = [self largestChange];
    double share = delta != nil && largest > 0 ? delta.doubleValue / largest : 0;
    [cell configureWithApp:app change:delta share:share animated:animated delay:delay];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"storage.rank.%ld", (long)indexPath.row];
}

#pragma mark Actions

- (void)openLens { [self.navigationController pushViewController:[[WQMSpaceLensViewController alloc] initWithApp:self.selectedApp] animated:YES]; }

- (void)openDirectories
{
    if (!self.selectedApp) return;
    [self.navigationController pushViewController:[[WQMDirectoryChangesViewController alloc] initWithApp:self.selectedApp] animated:YES];
}

#pragma mark Text

- (NSString *)signedBytes:(long long)bytes
{
    return WQMChangesSignedBytes(bytes);
}

/// The chart takes the colour of the newest comparable change; VoiceOver reads
/// the newest size and that change.
- (void)decorateChart:(WQMStorageTrendView *)chart withSamples:(NSArray<NSDictionary *> *)samples
{
    NSDictionary *newest = samples.lastObject;
    NSString *caption = newest
        ? [NSString stringWithFormat:WQML(@"SPACE_TREND_LATEST", @"最新 %@"), WQMFormatBytes([newest[@"Bytes"] unsignedLongLongValue])]
        : @"";
    long long change = 0;
    NSString *deltaText = nil;
    if ([self latestChange:&change forSamples:samples]) {
        deltaText = [self signedBytes:change];
        chart.lineColor = WQMChangesTone(change, UIColor.secondaryLabelColor);
    } else {
        chart.lineColor = UIColor.secondaryLabelColor;
    }
    NSString *spoken = caption;
    if (deltaText.length) spoken = [spoken stringByAppendingFormat:@" · %@", deltaText];
    chart.accessibilityValue = spoken;
}

/// The newest change only counts when the two samples actually describe the
/// same container; otherwise the chart shows no delta rather than a made-up one.
- (BOOL)latestChange:(long long *)change forSamples:(NSArray<NSDictionary *> *)samples
{
    if (samples.count < 2) return NO;
    NSDictionary *newest = samples.lastObject;
    NSNumber *comparable = newest[@"ComparableToPrevious"];
    if (comparable && !comparable.boolValue) return NO;
    unsigned long long before = [samples[samples.count - 2][@"Bytes"] unsignedLongLongValue];
    unsigned long long after = [newest[@"Bytes"] unsignedLongLongValue];
    if (before > LLONG_MAX || after > LLONG_MAX) return NO;
    if (change) *change = (long long)after - (long long)before;
    return YES;
}

/// "较上次 +12 MB · 近 7 天 −3 MB", each change in the colour of its direction.
- (NSAttributedString *)detailSummaryText
{
    NSString *recent = [self changeTextForDays:0];
    NSString *weekly = [self changeTextForDays:7];
    NSString *text = [NSString stringWithFormat:WQML(@"SPACE_DETAIL_CHANGES", @"较上次 %@ · 近 7 天 %@"), recent, weekly];
    NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc] initWithString:text
        attributes:@{NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    NSRange search = NSMakeRange(0, text.length);
    for (NSString *value in @[recent, weekly]) {
        if (!value.length) continue;
        NSRange found = [text rangeOfString:value options:0 range:search];
        if (found.location == NSNotFound) continue;
        [attributed addAttributes:@{NSForegroundColorAttributeName: [self colorForChangeText:value],
                                    NSFontAttributeName: WQMMotionTabularFont([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote])}
                            range:found];
        search = NSMakeRange(NSMaxRange(found), text.length - NSMaxRange(found));
    }
    return attributed;
}

- (UIColor *)colorForChangeText:(NSString *)text
{
    if ([text hasPrefix:@"+"]) return UIColor.systemRedColor;
    if ([text hasPrefix:@"−"]) return UIColor.systemGreenColor;
    return UIColor.secondaryLabelColor;
}

- (NSString *)changeTextForDays:(NSInteger)days
{
    NSNumber *change = days > 0 ? [WQMScanHistory changeForApp:self.selectedApp overDays:days] : [WQMScanHistory changeForApp:self.selectedApp];
    return change != nil ? [self signedBytes:change.longLongValue] : @"—";
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(1, self.selectedApp ? self.samples.count : self.apps.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (self.selectedApp && self.samples.count) {
        WQMChangeTimelineCell *cell = [tableView dequeueReusableCellWithIdentifier:@"timeline" forIndexPath:indexPath];
        NSUInteger row = (NSUInteger)indexPath.row;
        NSDictionary *sample = self.samples[row];
        NSNumber *change = nil;
        // Samples are newest first; one app's series is continuous, so each
        // scan compares with the one after it in the list.
        if (row + 1 < self.samples.count) {
            unsigned long long now = [sample[@"Bytes"] unsignedLongLongValue];
            unsigned long long before = [self.samples[row + 1][@"Bytes"] unsignedLongLongValue];
            if (now <= LLONG_MAX && before <= LLONG_MAX) change = @((long long)now - (long long)before);
        }
        [cell configureWithDate:sample[@"Date"] bytes:[sample[@"Bytes"] unsignedLongLongValue] change:change
                          first:row == 0 last:row + 1 == self.samples.count];
        return cell;
    }
    if (!self.selectedApp && self.apps.count) {
        WQMChangeRankCell *cell = [tableView dequeueReusableCellWithIdentifier:@"rank" forIndexPath:indexPath];
        [self configureRankCell:cell atIndexPath:indexPath animated:NO delay:0];
        // Before the entrance, the bars wait on the centre line to grow out.
        if (!_barsRevealed) [cell.barView collapse];
        return cell;
    }
    WQMChangeEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
    cell.messageLabel.text = WQML(@"SPACE_HISTORY_EMPTY", @"还没有扫描记录");
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.selectedApp || !self.apps.count) return;
    WQMStorageChangesViewController *detail = [[WQMStorageChangesViewController alloc] initWithApp:self.apps[(NSUInteger)indexPath.row]];
    [self.navigationController pushViewController:detail animated:YES];
}

@end
