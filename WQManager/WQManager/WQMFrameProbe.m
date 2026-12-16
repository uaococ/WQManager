#import "WQMFrameProbe.h"

#if DEBUG
@implementation WQMFrameProbe {
    __weak UIScrollView *_scrollView;
    NSString *_name;
    CADisplayLink *_link;
    UILabel *_label;
    BOOL _wasMoving;
    CFTimeInterval _last;
    CFTimeInterval _scrolled;
    CFTimeInterval _hitch;
    CFTimeInterval _worst;
    NSUInteger _frames;
    NSUInteger _hitches;
}

+ (instancetype)probeForScrollView:(UIScrollView *)scrollView name:(NSString *)name
{
    WQMFrameProbe *probe = [WQMFrameProbe new];
    probe->_scrollView = scrollView;
    probe->_name = [name copy];
    probe->_link = [CADisplayLink displayLinkWithTarget:probe selector:@selector(tick:)];
    [probe->_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    return probe;
}

- (void)stop
{
    [_link invalidate];
    _link = nil;
    [_label removeFromSuperview];
}

- (NSString *)summary
{
    return [NSString stringWithFormat:@"hitch=%.1f frames=%lu hitches=%lu worst=%.0f scrolled=%.2f",
            _scrolled > 0 ? _hitch * 1000 / _scrolled : 0, (unsigned long)_frames,
            (unsigned long)_hitches, _worst * 1000, _scrolled];
}

- (void)tick:(CADisplayLink *)link
{
    UIScrollView *scrollView = _scrollView;
    if (!scrollView) { [self stop]; return; }
    BOOL moving = scrollView.isDragging || scrollView.isDecelerating;
    CFTimeInterval expected = link.targetTimestamp - link.timestamp;
    if (moving && _last > 0 && expected > 0) {
        CFTimeInterval interval = link.timestamp - _last;
        _frames += 1;
        _scrolled += interval;
        if (interval > expected * 1.5) {
            _hitches += 1;
            _hitch += interval - expected;
            _worst = MAX(_worst, interval);
        }
    }
    _last = moving ? link.timestamp : 0;
    UIWindow *window = scrollView.window;
    if (!_label && window) {
        _label = [UILabel new];
        _label.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
        _label.textColor = UIColor.whiteColor;
        _label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
        _label.layer.cornerRadius = 6;
        _label.clipsToBounds = YES;
        _label.userInteractionEnabled = NO;
        _label.isAccessibilityElement = YES;
        _label.accessibilityIdentifier = @"debug.frame.probe";
        [window addSubview:_label];
        [self show];
    }
    if (moving) [self show];
    if (_wasMoving && !moving) {
        // One scroll finished: keep the totals where a device can be read with devicectl.
        NSString *line = [NSString stringWithFormat:@"%@ %@ %@\n", NSDate.date, _name, [self summary]];
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"frame-probe.txt"];
        NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!file) {
            [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
            file = [NSFileHandle fileHandleForWritingAtPath:path];
        }
        [file seekToEndOfFile];
        [file writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [file closeFile];
    }
    _wasMoving = moving;
}

- (void)show
{
    NSString *text = [self summary];
    _label.accessibilityLabel = text;
    _label.text = [NSString stringWithFormat:@" 掉帧 %.1f ms/s · %lu 次 · 最长 %.0f ms ",
                   _scrolled > 0 ? _hitch * 1000 / _scrolled : 0, (unsigned long)_hitches, _worst * 1000];
    [_label sizeToFit];
    UIEdgeInsets safe = _label.superview.safeAreaInsets;
    _label.frame = CGRectMake(safe.left + 8, safe.top + 2, _label.bounds.size.width, 18);
    [_label.superview bringSubviewToFront:_label];
}

@end
#endif
