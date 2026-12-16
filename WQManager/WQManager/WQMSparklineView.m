#import "WQMSparklineView.h"

@implementation WQMSparklineView {
    CAShapeLayer *_line;
    CAShapeLayer *_dot;
    CAGradientLayer *_fill;
    CAShapeLayer *_fillMask;
    NSArray<NSNumber *> *_values;
    UIColor *_color;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        _fill = [CAGradientLayer layer];
        _fillMask = [CAShapeLayer layer];
        _fill.mask = _fillMask;
        _line = [CAShapeLayer layer];
        _line.fillColor = UIColor.clearColor.CGColor;
        _line.lineWidth = 2;
        _line.lineJoin = kCALineJoinRound;
        _line.lineCap = kCALineCapRound;
        _dot = [CAShapeLayer layer];
        for (CALayer *layer in @[_fill, _line, _dot]) [self.layer addSublayer:layer];
        _color = UIColor.secondaryLabelColor;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMSparklineView *view, __unused UITraitCollection *previous) { [view setNeedsLayout]; }];
    }
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 30);
}

- (void)setValues:(NSArray<NSNumber *> *)values color:(UIColor *)color
{
    _values = [values copy];
    _color = color;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fill.frame = bounds;
    _fillMask.frame = bounds;
    if (_values.count < 2 || bounds.size.width <= 0 || bounds.size.height <= 0) {
        _line.path = nil;
        _dot.path = nil;
        _fillMask.path = nil;
        [CATransaction commit];
        return;
    }
    double low = DBL_MAX, high = -DBL_MAX;
    for (NSNumber *value in _values) {
        low = MIN(low, value.doubleValue);
        high = MAX(high, value.doubleValue);
    }
    double span = high - low;
    CGFloat inset = 4, width = bounds.size.width - inset, height = bounds.size.height;
    UIBezierPath *line = [UIBezierPath bezierPath];
    CGPoint last = CGPointZero;
    for (NSUInteger index = 0; index < _values.count; index++) {
        CGFloat x = width * index / (CGFloat)(_values.count - 1);
        // Flat history sits in the middle; otherwise the lowest touches the bottom third.
        double share = span > 0 ? (_values[index].doubleValue - low) / span : 0.5;
        CGFloat y = inset + (height - inset * 2) * (1 - share * 0.85);
        last = CGPointMake(x, y);
        if (index == 0) [line moveToPoint:last]; else [line addLineToPoint:last];
    }
    UIBezierPath *area = [line copy];
    [area addLineToPoint:CGPointMake(last.x, height)];
    [area addLineToPoint:CGPointMake(0, height)];
    [area closePath];
    UIColor *color = [_color resolvedColorWithTraitCollection:self.traitCollection];
    _line.strokeColor = color.CGColor;
    _line.path = line.CGPath;
    _fillMask.path = area.CGPath;
    _fill.colors = @[(id)[color colorWithAlphaComponent:0.22].CGColor, (id)[color colorWithAlphaComponent:0].CGColor];
    _dot.fillColor = color.CGColor;
    _dot.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(last.x - 3, last.y - 3, 6, 6)].CGPath;
    [CATransaction commit];
}

@end
