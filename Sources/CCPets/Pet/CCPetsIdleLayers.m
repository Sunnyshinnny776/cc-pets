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
    NSArray<CALayer *> *_eyes, *_gaze;
    NSArray<NSNumber *> *_twitchParts;
    NSInteger _blinkTicks, _twitchTicks, _lookTicks;
    BOOL _reduce, _lowPower;
}
- (instancetype)initWithFrames:(NSArray *)frames parts:(NSArray<NSDictionary *> *)parts {
    if (!frames.count || frames.count != parts.count) return nil;
    if ((self = [super init])) {
        _parts = parts;
        _root = [CALayer layer];
        _root.hidden = YES;
        NSMutableArray *eyes = [NSMutableArray array], *gaze = [NSMutableArray array];
        NSMutableArray *twitch = [NSMutableArray array];
        for (NSUInteger i = 0; i < frames.count; i++) {
            CALayer *part = [CALayer layer];
            part.contents = frames[i];
            NSDictionary *spec = parts[i];
            // 素材坐标从左上角起算，CALayer 使用左下角。
            NSArray *anchor = spec[@"anchor"];
            part.anchorPoint = CGPointMake([anchor[0] doubleValue], 1 - [anchor[1] doubleValue]);
            if ([spec[@"motion"] isEqual:@"blink"]) {
                if ([spec[@"pose"] isEqual:@"closed"]) part.opacity = 0;
                [eyes addObject:part];
                if ([spec[@"gaze"] boolValue]) [gaze addObject:part];
            } else if ([spec[@"motion"] isEqual:@"twitch"]) {
                [twitch addObject:@(i)];
            }
            part.minificationFilter = kCAFilterTrilinear;
            [_root addSublayer:part];
        }
        _eyes = eyes;
        _gaze = gaze;
        _twitchParts = twitch;
        _blinkTicks = 7;
        _twitchTicks = 12;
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
    // Eye patches are pinned to the face even when the author omitted a follower.
    for (CALayer *eye in _eyes) {
        CAKeyframeAnimation *follow = [curve copy];
        follow.keyPath = @"position.y";
        [eye addAnimation:follow forKey:@"breath"];
    }
    for (NSDictionary *entry in _breathing[@"followers"]) {
        CALayer *part = _root.sublayers[[entry[@"layer"] unsignedIntegerValue]];
        if ([_eyes containsObject:part]) continue;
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
        if ([@[@"static", @"blink", @"twitch"] containsObject:motion]) continue;
        if ([motion isEqual:@"swish"]) {
            double scale = [spec[@"degrees"] doubleValue] * M_PI / 180;
            double period = [spec[@"periodMs"] doubleValue] / 1000;
            CAKeyframeAnimation *wave = Motion(@"transform.rotation.z",
                @[@0, @(0.53*scale), @(0.35*scale), @(-0.82*scale), @(-0.47*scale),
                  @(0.18*scale), @(0.15*scale), @(-scale), @(0.35*scale), @0],
                period * (_lowPower ? 1.5 : 1.0) * (1 + arc4random_uniform(30)/100.0));
            wave.keyTimes = @[@0,@0.08,@0.12,@0.26,@0.32,@0.45,@0.59,@0.74,@0.9,@1];
            wave.repeatCount = HUGE_VALF;
            [_root.sublayers[i] addAnimation:wave forKey:@"sway"];
            continue;
        }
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
    if (visible && !reduce) [self animateParts];
    [CATransaction commit];
}
- (NSInteger)ticksUntilMotion {
    if (_root.hidden || _reduce) return NSIntegerMax;
    NSInteger ticks = _eyes.count ? _blinkTicks : NSIntegerMax;
    if (_twitchParts.count) ticks = MIN(ticks, _twitchTicks);
    if (_gaze.count) ticks = MIN(ticks, _lookTicks);
    return ticks;
}
// 最后一拍仍由 tickLookingToward: 处理，确保眼神、眨眼和耳朵同时到期时都能播放。
- (void)skipQuietTicks:(NSInteger)ticks {
    if (_root.hidden || _reduce) return;
    if (_eyes.count) _blinkTicks = MAX(1, _blinkTicks - ticks);
    if (_twitchParts.count) _twitchTicks = MAX(1, _twitchTicks - ticks);
    if (_gaze.count) _lookTicks = MAX(1, _lookTicks - ticks);
}
- (BOOL)needsGazeDirection {
    return _gaze.count && _lookTicks <= 1 && !_root.hidden && !_reduce;
}
- (void)tickLookingToward:(CGPoint)direction {
    if (_root.hidden || _reduce) return;
    if (_eyes.count && --_blinkTicks <= 0) {
        // Both eyes and any complementary eyelid patches share a single decision.
        BOOL twice = arc4random_uniform(7) == 0;
        for (CALayer *eye in _eyes) {
            NSArray *values = eye.opacity ? @[@1,@0,@0,@0,@1] : @[@0,@1,@1,@1,@0];
            CAKeyframeAnimation *blink = Motion(@"opacity", values, 0.19);
            blink.calculationMode = kCAAnimationLinear;
            if (twice) blink.repeatCount = 2;
            [eye addAnimation:blink forKey:@"blink"];
        }
        _blinkTicks = 14 + arc4random_uniform(18);
    }
    if (_twitchParts.count && --_twitchTicks <= 0) {
        NSUInteger pick = arc4random_uniform((uint32_t)_twitchParts.count);
        NSUInteger index = _twitchParts[pick].unsignedIntegerValue;
        CGFloat turn = [_parts[index][@"degrees"] doubleValue] * M_PI / 180 *
            (0.5 + arc4random_uniform(51)/100.0);
        double duration = 0.44 + arc4random_uniform(320)/1000.0;
        CALayer *part = _root.sublayers[index];
        CAKeyframeAnimation *tilt = Motion(@"transform.rotation.z", @[@0,@(turn),@(turn*0.6),@0], duration);
        tilt.keyTimes = @[@0,@0.22,@0.49,@1];
        CAKeyframeAnimation *fold = Motion(@"transform.scale.y", @[@1,@(1-turn*turn*5),@1], duration);
        fold.keyTimes = @[@0,@0.29,@1];
        CAAnimationGroup *group = [CAAnimationGroup animation];
        group.animations = @[tilt,fold];
        group.duration = duration;
        [part addAnimation:group forKey:@"twitch"];
        if (_twitchParts.count == 2 && arc4random_uniform(4) == 0) {
            NSUInteger second = _twitchParts[1-pick].unsignedIntegerValue;
            CALayer *other = _root.sublayers[second];
            CGFloat response = [_parts[second][@"degrees"] doubleValue] * M_PI / 180 * 0.32;
            CAKeyframeAnimation *echo = Motion(@"transform.rotation.z", @[@0,@(response),@0], duration*0.85);
            echo.beginTime = [other convertTime:CACurrentMediaTime() fromLayer:nil] + 0.14;
            [other addAnimation:echo forKey:@"echo"];
        }
        _twitchTicks = 22 + arc4random_uniform(38);
    }
    if (_gaze.count && --_lookTicks <= 0) {
        double magnitude = MAX(1, hypot(direction.x, direction.y));
        double x = _root.bounds.size.width * 0.012 * direction.x / magnitude;
        double y = _root.bounds.size.height * 0.007 * direction.y / magnitude;
        for (CALayer *eye in _gaze) {
            [eye addAnimation:Motion(@"transform.translation.x", @[@0,@(x),@(x),@(x),@0], 1.3) forKey:@"gazeX"];
            [eye addAnimation:Motion(@"transform.translation.y", @[@0,@(y),@(y),@(y),@0], 1.3) forKey:@"gazeY"];
        }
        _lookTicks = 9 + arc4random_uniform(16);
    }
}
@end
