#import "CCPetsCourier.h"
#import "PetView.h"
#import "CCPetsFrameStore.h"
#import "CCPetsPetEnhancement.h"
#import "CCPetsPetSize.h"
#import <QuartzCore/QuartzCore.h>

// 只抛一封时的一趟，单位秒：跑到位、抬手、信出手、起步离场、跑出画面。
static const NSTimeInterval CourierArrive = 0.95, CourierRaise = 1.0, CourierToss = 1.2, CourierTurn = 1.6,
    CourierEnd = 2.5;
static const NSTimeInterval CourierFlight = 0.65, CourierLetterGap = 0.14;
// 信越多抛得越快，整串不超过这么久。
static const NSTimeInterval CourierVolley = 0.35;
// 大家朝同一个方向跑过去。后一只在前一只起步这么久之后才跑到位，不会叠在一起。
static const NSTimeInterval CourierSpacing = 0.4;
// 再多就看不清了，准确数量由角标表示。手里最多看得出叠了三封。
enum { CourierLetterLimit = 20, CourierStackLimit = 3 };
static const CGFloat CourierScale = 0.42;
// 起跑点和停步点离桌宠中线的距离（桌宠宽度的倍数）。
static const CGFloat CourierStart = 1.7, CourierStop = 0.1;
// 离场那侧太窄时至少跑这么远，边跑边淡出。
static const CGFloat CourierExitMin = 0.35;

static NSPanel *OpenPanel(NSWindow *parent, NSRect frame) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    panel.releasedWhenClosed = NO;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = NO;
    panel.ignoresMouseEvents = YES;
    panel.hidesOnDeactivate = NO;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    // 信最后要落在状态卡的图标上面，所以比状态卡高一层。
    panel.level = parent.level + 1;
    panel.collectionBehavior = parent.collectionBehavior;
    NSView *root = [NSView new];
    root.layer = [CALayer layer];
    root.wantsLayer = YES;
    panel.contentView = root;
    [parent addChildWindow:panel ordered:NSWindowAbove];
    return panel;
}
// 一段接一段的帧拼成一条离散动画。segments 每项是 @[帧数组, 每帧秒数, 本段秒数]。
static CAKeyframeAnimation *Contents(NSArray<NSArray *> *segments, NSTimeInterval total) {
    NSMutableArray *values = [NSMutableArray array], *times = [NSMutableArray array];
    NSTimeInterval start = 0;
    for (NSArray *segment in segments) {
        NSArray *frames = segment[0];
        NSTimeInterval step = [segment[1] doubleValue], length = [segment[2] doubleValue];
        NSUInteger count = MAX(1, (NSUInteger)ceil(length / step - 0.001));
        for (NSUInteger index = 0; index < count; index++) {
            [values addObject:frames[index % frames.count]];
            [times addObject:@((start + index * step) / total)];
        }
        start += length;
    }
    [times addObject:@1];
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
    animation.values = values;
    animation.keyTimes = times;
    animation.calculationMode = kCAAnimationDiscrete;
    return animation;
}
static CAKeyframeAnimation *Keyframes(NSString *path, NSArray *values, NSArray<NSNumber *> *seconds, NSArray *curves,
    NSTimeInterval total) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:path];
    animation.values = values;
    NSMutableArray *times = [NSMutableArray array];
    for (NSNumber *second in seconds) [times addObject:@(second.doubleValue / total)];
    animation.keyTimes = times;
    if (curves) {
        NSMutableArray *functions = [NSMutableArray array];
        for (NSString *name in curves) [functions addObject:[CAMediaTimingFunction functionWithName:name]];
        animation.timingFunctions = functions;
    }
    return animation;
}
static void Play(CALayer *layer, NSArray<CAAnimation *> *animations, NSTimeInterval started, NSTimeInterval total) {
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = animations;
    // 固定在出发时刻，途中加信重排动画时才能接着原来的进度走。
    group.beginTime = [layer convertTime:started fromLayer:nil];
    group.duration = total;
    group.fillMode = kCAFillModeForwards;
    group.removedOnCompletion = NO;
    [layer addAnimation:group forKey:@"courier"];
}
static CALayer *LetterLayer(CGFloat width, CGFloat scale) {
    CALayer *letter = [CALayer layer];
    NSImage *symbol = [[NSImage imageWithSystemSymbolName:@"envelope.fill" accessibilityDescription:nil]
        imageWithSymbolConfiguration:[[NSImageSymbolConfiguration
            configurationWithPointSize:width * 0.72 weight:NSFontWeightSemibold]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:
                @[[NSColor colorWithRed:0.20 green:0.47 blue:0.90 alpha:1]]]]];
    letter.contentsScale = scale;
    letter.contents = [symbol layerContentsForContentsScale:scale];
    letter.contentsGravity = kCAGravityResizeAspect;
    letter.backgroundColor = [NSColor colorWithWhite:1 alpha:0.96].CGColor;
    letter.cornerRadius = 3;
    letter.bounds = CGRectMake(0, 0, width, width * 0.76);
    return letter;
}

// 一只信使的一趟。坐标都是窗口内的，跑动中桌宠被拖走也不受影响。
@interface CCPetsCourierRun : NSObject {
@public
    NSPanel *panel;
    CALayer *courier;
    NSMutableArray<CALayer *> *letters;
    // 所有图层都挂在 stage 上，窗口向外扩时只需要平移它。
    CALayer *stage;
    NSArray *running, *wave;
    CGFloat side, scale, arc;
    NSSize size;
    CGPoint start, stop, leave, hand, raised, control, land;
    // 可能略晚于创建时刻，给前一只让出位置。
    NSTimeInterval started, exit;
    CCPetsCourierTarget target;
    NSMutableArray<dispatch_block_t> *onLanded;
}
@end
@implementation CCPetsCourierRun
- (NSTimeInterval)volley { return MIN((letters.count - 1) * CourierLetterGap, CourierVolley); }
- (NSTimeInterval)turn { return CourierTurn + self.volley; }
- (NSTimeInterval)duration { return self.turn + exit; }
// 落点定下后算弧线，返回信会经过的范围。
- (NSRect)aimAt:(CGPoint)point {
    land = point;
    CGPoint peak = CGPointMake((raised.x + land.x) / 2, MAX(raised.y, land.y) + arc);
    // 控制点取峰值的两倍外推，曲线才会真正经过 peak。
    control = CGPointMake(2 * peak.x - (raised.x + land.x) / 2, 2 * peak.y - (raised.y + land.y) / 2);
    return NSMakeRect(MIN(land.x, peak.x) - 30, MIN(land.y, peak.y) - 30,
        fabs(land.x - peak.x) + 60, fabs(land.y - peak.y) + 60);
}
// 抬手时状态卡可能已经收起或展开，按现在的位置重新瞄准。信出手前的动画不受影响。
- (void)retargetToScreenPoint:(CGPoint)point {
    NSRect frame = panel.frame;
    CGPoint origin = CGPointMake(NSMinX(frame) + stage.position.x, NSMinY(frame) + stage.position.y);
    CGPoint local = CGPointMake(point.x - origin.x, point.y - origin.y);
    if (hypot(local.x - land.x, local.y - land.y) < 1) return;
    NSRect path = NSOffsetRect([self aimAt:local], origin.x, origin.y);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!NSContainsRect(frame, path)) {
        frame = NSIntegralRect(NSUnionRect(frame, path));
        [panel setFrame:frame display:NO];
        stage.position = CGPointMake(origin.x - NSMinX(frame), origin.y - NSMinY(frame));
    }
    for (CALayer *letter in letters) letter.position = land;
    [self schedule];
    [CATransaction commit];
}
- (void)addLetters:(NSUInteger)count {
    count = MIN(count, CourierLetterLimit - letters.count);
    if (!count) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    while (count--) {
        CALayer *letter = LetterLayer(MAX(15, round(size.width * 0.33)), scale);
        letter.position = land;
        letter.opacity = 0;
        // 先抛的在最上面。
        letter.zPosition = CourierLetterLimit - letters.count;
        [letters addObject:letter];
        [stage addSublayer:letter];
    }
    [self schedule];
    [CATransaction commit];
}
// 按当前信数排整趟动画。抬手之前的部分和信数无关，所以抬手前重排不会跳。
- (void)schedule {
    NSTimeInterval volley = self.volley, turn = self.turn, end = self.duration;
    NSString *ease = kCAMediaTimingFunctionEaseOut, *linear = kCAMediaTimingFunctionLinear;
    CGFloat hop = size.height * 0.16;
    Play(courier, @[
        Contents(@[@[running, @0.08, @(CourierArrive)],
            @[wave, @0.13, @(turn - CourierArrive)], @[running, @0.08, @(end - turn)]], end),
        Keyframes(@"position.x", @[@(start.x), @(stop.x), @(stop.x), @(leave.x)],
            @[@0, @(CourierArrive), @(turn), @(end)], @[ease, linear, linear], end),
        Keyframes(@"transform.translation.y", @[@0, @0, @(hop), @0, @0],
            @[@0, @(CourierRaise), @(CourierToss), @(CourierToss + 0.18), @(end)],
            @[linear, ease, kCAMediaTimingFunctionEaseIn, linear], end),
        Keyframes(@"opacity", @[@0, @1, @1, @0], @[@0, @0.15, @(end - MIN(0.3, exit * 0.6)), @(end)], nil, end),
    ], started, end);
    for (NSUInteger order = 0; order < letters.count; order++) {
        NSTimeInterval toss = CourierToss + (order ? volley * order / (letters.count - 1) : 0);
        NSTimeInterval landed = toss + CourierFlight;
        CGFloat stack = MIN(order, (NSUInteger)CourierStackLimit - 1) * 3;
        CGPoint held = CGPointMake(hand.x + side * stack, hand.y + stack);
        CGPoint carried = CGPointMake(held.x + start.x - stop.x, held.y);
        NSMutableArray *points = [NSMutableArray arrayWithObjects:[NSValue valueWithPoint:carried],
            [NSValue valueWithPoint:held], [NSValue valueWithPoint:held], [NSValue valueWithPoint:raised], nil];
        NSMutableArray *seconds = [@[@0, @(CourierArrive), @(toss - (CourierToss - CourierRaise)), @(toss)] mutableCopy];
        NSMutableArray *curves = [@[ease, linear, ease] mutableCopy];
        // 抛物线拆成若干点，和拿在手里的几段放进同一条关键帧。
        const int steps = 10;
        for (int index = 1; index <= steps; index++) {
            CGFloat t = (CGFloat)index / steps, u = 1 - t;
            CGPoint point = CGPointMake(u * u * raised.x + 2 * u * t * control.x + t * t * land.x,
                u * u * raised.y + 2 * u * t * control.y + t * t * land.y);
            [points addObject:[NSValue valueWithPoint:point]];
            [seconds addObject:@(toss + CourierFlight * t)];
            [curves addObject:linear];
        }
        [points addObject:[NSValue valueWithPoint:land]];
        [seconds addObject:@(end)];
        [curves addObject:linear];
        NSArray *flight = @[@0, @(toss), @(toss + CourierFlight / 2), @(landed), @(end)];
        Play(letters[order], @[
            Keyframes(@"position", points, seconds, curves, end),
            Keyframes(@"transform.scale", @[@1, @1, @1.25, @0.6, @0.6], flight, nil, end),
            Keyframes(@"transform.rotation.z", @[@0, @0, @(side * 0.5), @0, @0], flight, nil, end),
            Keyframes(@"opacity", @[@0, @1, @1, @0, @0],
                @[@0, @0.15, @(landed), @(landed + 0.12), @(end)], nil, end),
        ], started, end);
    }
}
- (void)reportLanding {
    NSArray<dispatch_block_t> *blocks = onLanded;
    onLanded = nil;
    for (dispatch_block_t block in blocks) block();
}
- (void)close {
    [panel.parentWindow removeChildWindow:panel];
    [panel orderOut:nil];
    [self reportLanding];
}
@end

@implementation CCPetsCourier {
    __weak PetView *_petView;
    NSMutableArray<CCPetsCourierRun *> *_runs;
    NSString *_spritePath;
    // 内置宠物的小尺寸帧，键是图集行号：1 朝右跑、2 朝左跑、3 挥手。和当前宠物无关，
    // 只有桌宠大小或屏幕倍率变了才重新生成。
    NSDictionary<NSNumber *, NSArray *> *_frames;
    NSSize _framesSize;
    CGFloat _framesScale;
    // 每次释放加一，让还在后台生成的旧帧作废。
    NSUInteger _framesGeneration;
    BOOL _loading;
    // 帧还没生成好时先记着，好了马上出发。
    NSUInteger _waitingLetters;
    CCPetsCourierTarget _waitingTarget;
    NSMutableArray<dispatch_block_t> *_waitingLanded;
}
- (instancetype)initWithPetView:(PetView *)petView spritePath:(NSString *)path {
    if ((self = [super init])) {
        _petView = petView;
        _spritePath = [path copy];
        _runs = [NSMutableArray array];
        _waitingLanded = [NSMutableArray array];
    }
    return self;
}
- (void)dealloc { [self cancel]; }
- (void)cancel {
    // 先清空再收：close 会回调外面，期间可能又派新的。
    NSArray<CCPetsCourierRun *> *runs = [_runs copy];
    NSArray<dispatch_block_t> *waiting = [_waitingLanded copy];
    [_runs removeAllObjects];
    [_waitingLanded removeAllObjects];
    _waitingLetters = 0;
    _waitingTarget = nil;
    for (CCPetsCourierRun *run in runs) [run close];
    for (dispatch_block_t block in waiting) block();
}
- (void)releaseFrames {
    _frames = nil;
    _framesGeneration++;
}
- (NSArray *)cachedFrames {
    NSMutableArray *all = [NSMutableArray array];
    for (NSNumber *row in @[@1, @2, @3]) [all addObjectsFromArray:_frames[row] ?: @[]];
    return all;
}
- (NSSize)courierSize {
    NSSize pet = [self petFrame].size;
    return NSMakeSize(ceil(pet.width * CourierScale), ceil(pet.height * CourierScale));
}
- (BOOL)framesReady {
    return _frames && NSEqualSizes(_framesSize, [self courierSize]) &&
        _framesScale == _petView.window.backingScaleFactor;
}
static NSDictionary<NSNumber *, NSArray *> *LoadCourierFrames(NSString *path, NSSize size, CGFloat scale) {
    const NSInteger rows = 9;
    // 先备好逐帧文件，免得为了二十张小图解码整张图集。原图用完即释放。
    PreparePetFrames(path, rows);
    NSImage *sheet = LoadPetPlaybackImage(path, CCPetsPetDecodeCellSize(), rows);
    if (!sheet) return nil;
    CCPetsPetEnhancement *enhancement = [CCPetsPetEnhancement loadForSprite:path rowCount:rows];
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSNumber *row in @[@1, @2, @3]) {
        NSMutableArray *frames = [NSMutableArray array];
        for (NSInteger frame = 0; frame < (row.integerValue == 3 ? 4 : 8); frame++) {
            @autoreleasepool {
                id image = RenderPetCell(sheet, rows, enhancement, row.integerValue, frame, size, scale);
                if (!image) return nil;
                [frames addObject:image];
            }
        }
        result[row] = frames;
    }
    return result;
}
- (void)loadFrames {
    if (_loading) return;
    _loading = YES;
    NSString *path = _spritePath;
    NSSize size = [self courierSize];
    CGFloat scale = _petView.window.backingScaleFactor;
    NSUInteger generation = _framesGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *frames;
        @autoreleasepool { frames = LoadCourierFrames(path, size, scale); }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishLoading:frames size:size scale:scale generation:generation];
        });
    });
}
- (void)finishLoading:(NSDictionary *)frames size:(NSSize)size scale:(CGFloat)scale generation:(NSUInteger)generation {
    _loading = NO;
    if (generation == _framesGeneration) {
        _frames = frames;
        _framesSize = size;
        _framesScale = scale;
    }
    NSUInteger letters = _waitingLetters;
    CCPetsCourierTarget target = _waitingTarget;
    NSArray<dispatch_block_t> *waiting = [_waitingLanded copy];
    _waitingLetters = 0;
    _waitingTarget = nil;
    [_waitingLanded removeAllObjects];
    dispatch_block_t landed = ^{ for (dispatch_block_t block in waiting) block(); };
    // 素材读不出来就放弃这一趟，不反复重试；期间改过大小会按新尺寸再生成一次。
    if (frames && letters) [self deliverLetters:letters target:target landed:landed];
    else landed();
}
- (NSArray<NSPanel *> *)panels {
    NSMutableArray *panels = [NSMutableArray array];
    for (CCPetsCourierRun *run in _runs) [panels addObject:run->panel];
    return panels;
}
- (NSArray<NSNumber *> *)letterCounts {
    NSMutableArray *counts = [NSMutableArray array];
    for (CCPetsCourierRun *run in _runs) [counts addObject:@(run->letters.count)];
    return counts;
}
- (CGPoint)landingForTarget:(CCPetsCourierTarget)target {
    NSValue *point = target ? target() : nil;
    if (point) return point.pointValue;
    NSRect pet = [self petFrame];
    return CGPointMake(NSMidX(pet), NSMinY(pet) + NSHeight(pet) * 0.42);
}
- (NSRect)petFrame {
    return [_petView.window convertRectToScreen:[_petView convertRect:_petView.bounds toView:nil]];
}
- (BOOL)deliverLetters:(NSUInteger)count target:(CCPetsCourierTarget)target landed:(dispatch_block_t)landed {
    landed = landed ?: ^{};
    if (!count || _petView.animationSuspended || _petView.reduceMotion || !_petView.window.visible) {
        landed();
        return NO;
    }
    CCPetsCourierRun *run = _runs.lastObject;
    if (run && CACurrentMediaTime() - run->started < CourierRaise) {
        run->target = target;
        [run addLetters:count];
    } else if (![self framesReady]) {
        _waitingLetters += count;
        _waitingTarget = target;
        [_waitingLanded addObject:landed];
        [self loadFrames];
        return YES;
    } else {
        run = [self runWithTarget:target];
        [_runs addObject:run];
        [run addLetters:count];
        [self retargetRunWhenRaised:run];
        [self reportRunWhenLanded:run];
    }
    [run->onLanded addObject:landed];
    [self closeRunWhenDone:run];
    return YES;
}
- (void)retargetRunWhenRaised:(CCPetsCourierRun *)run {
    __weak typeof(self) weakSelf = self;
    __weak CCPetsCourierRun *weakRun = run;
    NSTimeInterval left = run->started + CourierRaise - CACurrentMediaTime();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CCPetsCourier *owner = weakSelf;
        CCPetsCourierRun *raised = weakRun;
        if (!owner || !raised || ![owner->_runs containsObject:raised]) return;
        // 主线程卡住、信已经出手时不再改，免得信在半空跳一下。
        if (CACurrentMediaTime() >= raised->started + CourierToss) return;
        [raised retargetToScreenPoint:[owner landingForTarget:raised->target]];
    });
}
- (void)reportRunWhenLanded:(CCPetsCourierRun *)run {
    __weak CCPetsCourierRun *weakRun = run;
    NSTimeInterval left = run->started + CourierToss + CourierFlight - CACurrentMediaTime();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakRun reportLanding];
    });
}
- (void)closeRunWhenDone:(CCPetsCourierRun *)run {
    __weak typeof(self) weakSelf = self;
    __weak CCPetsCourierRun *weakRun = run;
    NSTimeInterval left = run->started + run.duration - CACurrentMediaTime();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CCPetsCourier *owner = weakSelf;
        CCPetsCourierRun *done = weakRun;
        if (!owner || !done) return;
        // 途中加过信的一趟会延后结束，早先排的这次回调不算数。
        if (CACurrentMediaTime() < done->started + done.duration - 0.01) return;
        if (![owner->_runs containsObject:done]) return;
        [done close];
        [owner->_runs removeObject:done];
    });
}
- (CCPetsCourierRun *)runWithTarget:(CCPetsCourierTarget)target {
    NSWindow *parent = _petView.window;
    NSRect pet = [self petFrame];
    CGFloat width = NSWidth(pet), middle = NSMidX(pet);
    NSRect visible = (parent.screen ?: NSScreen.mainScreen).visibleFrame;
    // 从更宽敞的一侧进场，从另一侧离场。side 是起跑方向：-1 在左，1 在右。
    CGFloat leftRoom = middle - NSMinX(visible), rightRoom = NSMaxX(visible) - middle;
    CGFloat side = leftRoom >= rightRoom ? -1 : 1;
    NSSize size = _framesSize;

    CCPetsCourierRun *run = [CCPetsCourierRun new], *last = _runs.lastObject;
    run->running = _frames[side < 0 ? @1 : @2];
    run->wave = _frames[@3];
    run->side = side;
    run->size = size;
    run->scale = parent.backingScaleFactor ?: 1;
    run->arc = NSHeight(pet) * 0.22;
    run->target = target;
    run->letters = [NSMutableArray array];
    run->onLanded = [NSMutableArray array];

    // 先全部用屏幕坐标算，最后减去窗口原点。跑道比桌宠脚底略低，读起来就是跑在它前面。
    CGFloat reach = MAX(width * 0.8, MIN(width * CourierStart, MAX(leftRoom, rightRoom) - size.width / 2));
    CGFloat away = MAX(width * CourierExitMin, MIN(width * CourierStart, MIN(leftRoom, rightRoom) - size.width / 2));
    CGFloat ground = NSMinY(pet) - round(NSHeight(pet) * 0.03);
    run->start = CGPointMake(middle + side * reach, ground);
    run->stop = CGPointMake(middle + side * width * CourierStop, ground);
    run->leave = CGPointMake(middle - side * away, ground);
    // 离场路短就早点跑完，步子不变慢。
    run->exit = (CourierEnd - CourierTurn) * (away + width * CourierStop) / (width * (CourierStart + CourierStop));
    // 信拿在身前靠下的位置，不挡脸。
    run->hand = CGPointMake(run->stop.x - side * size.width * 0.27, ground + size.height * 0.27);
    run->raised = CGPointMake(run->hand.x, run->hand.y + size.height * 0.3);

    CGFloat left = MIN(run->start.x, run->leave.x) - size.width, right = MAX(run->start.x, run->leave.x) + size.width;
    NSRect frame = NSIntegralRect(NSUnionRect(NSMakeRect(left, ground, right - left, size.height * 1.4),
        [run aimAt:[self landingForTarget:target]]));
    CGPoint *points[] = {&run->start, &run->stop, &run->leave, &run->hand, &run->raised, &run->control, &run->land};
    for (size_t index = 0; index < sizeof(points) / sizeof(points[0]); index++) {
        points[index]->x -= NSMinX(frame);
        points[index]->y -= NSMinY(frame);
    }
    run->panel = OpenPanel(parent, frame);
    run->stage = [CALayer layer];
    [run->panel.contentView.layer addSublayer:run->stage];

    CALayer *courier = [CALayer layer];
    courier.anchorPoint = CGPointMake(0.5, 0);
    courier.bounds = CGRectMake(0, 0, size.width, size.height);
    courier.contentsGravity = kCAGravityResizeAspect;
    courier.contentsScale = run->scale;
    courier.position = run->start;
    courier.opacity = 0;
    [run->stage addSublayer:courier];
    run->courier = courier;
    run->started = CACurrentMediaTime();
    if (last) run->started = MAX(run->started, last->started + last.turn + CourierSpacing - CourierArrive);
    return run;
}
@end
