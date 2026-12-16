#import "CCPetsIdleLayers.h"

static CAKeyframeAnimation *Motion(NSString *path, NSArray *values, double duration) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:path];
    animation.values = values;
    animation.duration = duration;
    animation.calculationMode = kCAAnimationCubic;
    return animation;
}

@implementation CCPetsIdleLayers {
    NSArray<NSDictionary *> *_parts;
    NSDictionary *_breathing;
    CALayer *_body;
    CALayer *_tail, *_earLeft, *_earRight, *_eyeLeft, *_eyeRight;
    NSInteger _blinkTicks, _earTicks, _lookTicks;
    BOOL _reduce, _lowPower;
}
- (instancetype)initWithFrames:(NSArray *)frames parts:(NSArray<NSDictionary *> *)parts {
    if (!frames.count || frames.count != (parts ? parts.count : 6)) return nil;
    if ((self = [super init])) {
        _parts = parts;
        _root = [CALayer layer];
        _root.hidden = YES;
        // 原画上用于旋转的尾根和耳根。图层坐标原点在左下。
        CGPoint anchors[] = {{.66,.17}, {.34,.70}, {.66,.70}, {.5,.5}, {.39,.57}, {.61,.57}};
        for (NSUInteger i = 0; i < frames.count; i++) {
            CALayer *part = [CALayer layer];
            part.contents = frames[i];
            if (parts) {
                // 素材坐标从左上角起算，CALayer 使用左下角。
                NSArray *anchor = parts[i][@"anchor"];
                part.anchorPoint = CGPointMake([anchor[0] doubleValue], 1 - [anchor[1] doubleValue]);
            } else {
                part.anchorPoint = anchors[i];
            }
            part.minificationFilter = kCAFilterTrilinear;
            [_root addSublayer:part];
        }
        if (parts) return self;
        _tail = _root.sublayers[0];
        _earLeft = _root.sublayers[1];
        _earRight = _root.sublayers[2];
        _eyeLeft = _root.sublayers[4];
        _eyeRight = _root.sublayers[5];
        _blinkTicks = 7;
        _earTicks = 12;
        _lookTicks = 3;
    }
    return self;
}
- (void)configureBreathing:(NSDictionary *)spec {
    if (!spec) return;
    _breathing = spec;
    _body = _root.sublayers[[spec[@"body"] unsignedIntegerValue]];
    double top = [spec[@"chest"][0] doubleValue], bottom = [spec[@"chest"][1] doubleValue];
    _body.anchorPoint = CGPointMake(0.5, 0);
    // AppKit 的非翻转图层从底部起算。九切片仅让胸腹带延展，头部原尺寸平移，脚不动。
    _body.contentsCenter = CGRectMake(0, 1-bottom, 1, bottom-top);
}
- (void)applyBreath:(CAKeyframeAnimation *)curve {
    if (!_body || _root.hidden || _reduce) return;
    [_body addAnimation:curve forKey:@"breath"];
    for (NSDictionary *entry in _breathing[@"followers"]) {
        CALayer *part = _root.sublayers[[entry[@"layer"] unsignedIntegerValue]];
        CAKeyframeAnimation *follow = [curve copy];
        follow.keyPath = @"position.y";
        follow.beginTime += [entry[@"delayMs"] doubleValue] / 1000;
        NSMutableArray *values = [NSMutableArray array];
        for (NSNumber *v in curve.values)
            [values addObject:@(v.doubleValue * [entry[@"gain"] doubleValue])];
        follow.values = values;
        [part addAnimation:follow forKey:@"breath"];
    }
}
- (void)stopBreathing {
    for (CALayer *part in _root.sublayers) [part removeAnimationForKey:@"breath"];
}
- (void)resize:(CGSize)size {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _root.frame = (CGRect){CGPointZero, size};
    if (_body && size.height > 0) {
        _body.contentsScale = CGImageGetHeight((__bridge CGImageRef)_body.contents) / size.height;
    }
    for (CALayer *part in _root.sublayers) {
        part.bounds = _root.bounds;
        part.position = CGPointMake(part.anchorPoint.x * size.width, part.anchorPoint.y * size.height);
    }
    [CATransaction commit];
}
- (void)animateParts {
    for (NSUInteger i = 0; i < _parts.count; i++) {
        NSDictionary *spec = _parts[i];
        NSString *motion = spec[@"motion"];
        if ([motion isEqual:@"static"]) continue;
        BOOL pulse = [motion isEqual:@"pulse"];
        BOOL spin = [motion isEqual:@"spin"];
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:
            pulse ? @"opacity" : @"transform.rotation.z"];
        animation.fromValue = pulse ? @1 : @0;
        animation.toValue = pulse ? spec[@"minOpacity"] :
            @(spin ? -2 * M_PI : [spec[@"degrees"] doubleValue] * M_PI / 180);
        animation.autoreverses = !spin;
        animation.duration = [spec[@"periodMs"] doubleValue] / (spin ? 1000.0 : 2000.0);
        if (_lowPower) animation.duration *= 1.5;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:
            spin ? kCAMediaTimingFunctionLinear : kCAMediaTimingFunctionEaseInEaseOut];
        animation.repeatCount = HUGE_VALF;
        [_root.sublayers[i] addAnimation:animation forKey:@"partMotion"];
    }
}
- (void)setVisible:(BOOL)visible reduceMotion:(BOOL)reduce lowPower:(BOOL)lowPower {
    if (_root.hidden == !visible && _reduce == reduce && _lowPower == lowPower) return;
    _reduce = reduce;
    _lowPower = lowPower;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _root.hidden = !visible;
    for (CALayer *part in _root.sublayers) [part removeAllAnimations];
    if (visible && !reduce && _parts) {
        [self animateParts];
    } else if (visible && !reduce) {
        CAKeyframeAnimation *tail = Motion(@"transform.rotation.z",
            @[@0, @0.09, @0.06, @(-0.14), @(-0.08), @0.03, @0.025, @(-0.17), @0.06, @0],
            (lowPower ? 10.0 : 6.8) + arc4random_uniform(21)/10.0);
        tail.keyTimes = @[@0,@0.08,@0.12,@0.26,@0.32,@0.45,@0.59,@0.74,@0.9,@1];
        tail.repeatCount = HUGE_VALF;
        [_tail addAnimation:tail forKey:@"sway"];
    }
    [CATransaction commit];
}
- (void)tickLookingToward:(CGPoint)direction {
    if (_parts || _root.hidden || _reduce) return;
    if (--_blinkTicks <= 0) {
        // 眼睛短暂隐去，露出底图上画好的闭眼线。
        CAKeyframeAnimation *blink = Motion(@"opacity", @[@1,@0,@0,@0,@1], 0.19);
        blink.calculationMode = kCAAnimationLinear;
        if (arc4random_uniform(7) == 0) blink.repeatCount = 2;
        [_eyeLeft addAnimation:blink forKey:@"blink"];
        [_eyeRight addAnimation:blink forKey:@"blink"];
        _blinkTicks = 12 + arc4random_uniform(19);
    }
    if (--_earTicks <= 0) {
        BOOL left = arc4random_uniform(2) == 0;
        // 耳根藏在头后，先向外轻收，再慢慢舒展，左右耳偶尔错开响应。
        CGFloat turn = (left ? 1 : -1) * (0.045 + arc4random_uniform(51)/1000.0);
        double duration = 0.44 + arc4random_uniform(320)/1000.0;
        CALayer *ear = left ? _earLeft : _earRight;
        CAKeyframeAnimation *tilt = Motion(@"transform.rotation.z", @[@0,@(turn),@(turn*0.6),@0], duration);
        tilt.keyTimes = @[@0,@0.22,@0.49,@1];
        CAKeyframeAnimation *fold = Motion(@"transform.scale.y", @[@1,@(1-turn*turn*5),@1], duration);
        fold.keyTimes = @[@0,@0.29,@1];
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[tilt,fold];
        group.duration = duration;
        [ear addAnimation:group forKey:@"twitch"];
        if (arc4random_uniform(4) == 0) {
            CALayer *other = left ? _earRight : _earLeft;
            CAKeyframeAnimation *echo = Motion(@"transform.rotation.z", @[@0,@(-turn*0.4),@0], duration*0.85);
            echo.beginTime = [other convertTime:CACurrentMediaTime() fromLayer:nil] + 0.14;
            [other addAnimation:echo forKey:@"echo"];
        }
        _earTicks = 22 + arc4random_uniform(38);
    }
    if (--_lookTicks <= 0) {
        double magnitude = MAX(1, hypot(direction.x, direction.y));
        double x = _root.bounds.size.width * 0.012 * direction.x / magnitude;
        double y = _root.bounds.size.height * 0.007 * direction.y / magnitude;
        for (CALayer *eye in @[_eyeLeft, _eyeRight]) {
            [eye addAnimation:Motion(@"transform.translation.x", @[@0,@(x),@(x),@(x),@0], 1.3) forKey:@"gazeX"];
            [eye addAnimation:Motion(@"transform.translation.y", @[@0,@(y),@(y),@(y),@0], 1.3) forKey:@"gazeY"];
        }
        _lookTicks = 9 + arc4random_uniform(16);
    }
}
@end
