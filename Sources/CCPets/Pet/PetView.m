#import "CCPetsFrameStore.h"
#import "PetView+Private.h"
#import "CCPetsPaths.h"

static double BreathRange(double low, double high) {
    return low + (high-low) * arc4random_uniform(1001) / 1000.0;
}

@implementation PetView {
    // 每行至多 8 格。循环播放时复用最终显示位图，不复制像素。
    // 思考和敲键盘在一次工具调用前后会反复切换，允许它们共用同一份预算。
    id _loopFrames[2][8];
    NSUInteger _loopBytes[2];
}
- (instancetype)initWithFrame:(NSRect)frame sheet:(NSImage *)sheet rowCount:(NSInteger)rowCount
                   spritePath:(NSString *)path {
    if ((self = [super initWithFrame:frame])) {
        _sheet = sheet;
        _spriteRowCount = rowCount;
        _lookDirection = -1;
        _frames = @[@0, @1, @2, @3, @4, @5];
        _frameHolds = @[@1, @1, @1, @1, @1, @1];
        _petMenuPreviewCache = [NSCache new];
        _petMenuPreviewCache.countLimit = 24;
        _petMenuPreviewCache.totalCostLimit = 4 * 1024 * 1024;
        _cellCache = [NSCache new];
        _cellCache.totalCostLimit = 6 * 1024 * 1024;
        _gestureCache = [NSCache new];
        _gestureCache.countLimit = 5;
        _gestureCache.totalCostLimit = 10 * 1024 * 1024;
        _memoryPressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
        if (_memoryPressure) {
            __weak PetView *weakSelf = self;
            dispatch_source_set_event_handler(_memoryPressure, ^{
                PetView *view = weakSelf;
                if (!view) return;
                if (dispatch_source_get_data(view.memoryPressure) & DISPATCH_MEMORYPRESSURE_CRITICAL)
                    [view purgeFrameCaches];
                else
                    [view purgeTransientFrames];
            });
            dispatch_resume(_memoryPressure);
        }
        self.wantsLayer = YES;
        _spriteLayer = [CALayer layer];
        [self configureEnhancementForSprite:path];
        // contentsScale 由 rebuildSpriteCache 按 backingScaleFactor 定，这里不预设。
        // 锚点放在脚底：呼吸和之后的落地 squash 都该以脚为支点，锚在正中会变成
        // "整体缩放"，看着像忽远忽近而不是有重量。
        _spriteLayer.anchorPoint = CGPointMake(0.5, 0.0);
        [self.layer addSublayer:_spriteLayer];
        [self layoutSpriteLayer];
        [self rebuildSpriteCache];
        [NSNotificationCenter.defaultCenter addObserver:self
            selector:@selector(powerStateDidChange:)
            name:NSProcessInfoPowerStateDidChangeNotification object:nil];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
            selector:@selector(powerStateDidChange:)
            name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
        [self updatePowerPreferences];
        [self updateFrameTimer];
        NSTrackingArea *tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                    NSTrackingActiveAlways | NSTrackingInVisibleRect
            owner:self userInfo:nil];
        [self addTrackingArea:tracking];
        [self rebuildCapabilities];
    }
    return self;
}
// 只碰 ivar，不走属性 setter：setter 会调用 updateFrameTimer，在 dealloc 期间
// 重新排一个定时器出来。
- (void)dealloc {
    if (_memoryPressure) dispatch_source_cancel(_memoryPressure);
    [_frameTimer invalidate];
    if (_globalMouseMonitor) [NSEvent removeMonitor:_globalMouseMonitor];
    if (_localMouseMonitor) [NSEvent removeMonitor:_localMouseMonitor];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
}
- (void)powerStateDidChange:(NSNotification *)notification {
    [self updatePowerPreferences];
}
- (void)updatePowerPreferences {
    BOOL lowPower = NSProcessInfo.processInfo.lowPowerModeEnabled;
    BOOL reduceMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (self.lowPowerMode == lowPower && self.reduceMotion == reduceMotion) return;
    self.lowPowerMode = lowPower;
    self.reduceMotion = reduceMotion;
    [self stopBreathing];
    self.needsDisplay = YES;
    if (self.activeClip) {
        NSString *name = self.activeClip;
        [self stopClip];
        [self playClip:name];
    }
    [self.frameTimer invalidate];
    self.frameTimer = nil;
    [self updateFrameTimer];
    [self updateBreathingAnimation];
}
// 定时器只看可见性。十六向跟随期间它也要转——注意力现在是有时限的，到点必须有人
// 把它收回来，而 updateLookForMouseMove 只在鼠标移动时才被调用，鼠标一停就没人
// 收尾了。跟随期间 nextFrame: 除了这个到期检查之外仍然什么都不做。
- (void)updateFrameTimer {
    BOOL shouldRun = !self.animationSuspended;
    if (!shouldRun) {
        self.quietTicks = 0;
        [self.frameTimer invalidate];
        self.frameTimer = nil;
        return;
    }
    // block 版定时器 + weak self，避免 NSTimer 持有 target 造成 PetView 永不释放。
    __weak PetView *weakSelf = self;
    NSTimeInterval interval = PetFrameInterval;
    // 跑步和敲键盘使用更短的拍子。回到待机后使用原时钟，微动倒数不变。
    if (self.enhancement.byteMochiActions &&
        (self.rowIndex == 1 || self.rowIndex == 2 || self.rowIndex == 7)) interval *= 0.5;
    if (self.lowPowerMode) interval *= 1.5;
    if (self.reduceMotion) interval *= 2.0;
    if (self.frameTimer.isValid && self.frameTimer.timeInterval == interval) return;
    self.quietTicks = 0;
    [self.frameTimer invalidate];
    // 必须注册到 common modes：performWindowDragWithEvent: 期间主 runloop 处于
    // NSEventTrackingRunLoopMode，只挂在默认 mode 上的定时器不会触发，宠物会
    // 定格在拖动起手的那一帧上，直到松手才继续动。
    self.frameTimer = [NSTimer timerWithTimeInterval:interval repeats:YES
        block:^(NSTimer *timer) { [weakSelf nextFrame:timer]; }];
    self.frameTimer.tolerance = interval * 0.25;
    [NSRunLoop.mainRunLoop addTimer:self.frameTimer forMode:NSRunLoopCommonModes];
}
- (void)setLookDirection:(NSInteger)value {
    if (_lookDirection == value) return;
    _lookDirection = value;
    [self updateFrameTimer];
}
- (void)setAnimationSuspended:(BOOL)suspended {
    if (_animationSuspended == suspended) return;
    _animationSuspended = suspended;
    [self updateLookTracking];
    [self updateFrameTimer];
    // 停表只管得住 NSTimer 驱动的逐帧动画。呼吸、弹簧这些走 CA，时钟在 render server
    // 那边，屏幕睡了照跑——必须把这一层的本地时间也冻住，否则 P0 省下来的电又漏回去。
    [self setSpriteLayerPaused:suspended];
    if (suspended) {
        self.pendingAction = nil;
        // 屏幕睡了就把栅格化缓存整个放掉：这是常驻内存里最大的一块，而睡眠期间一格都用不上。
        // 醒来重新栅格化只是几毫秒的事，换十几兆常驻内存很划算。
        [self purgeFrameCaches];
    } else {
        [self updateSpriteContents];
    }
}
// 冻结/恢复 layer 自己的时间轴。恢复时要把暂停期间流逝的时间补回 beginTime，
// 否则动画会从"睡了多久就跳多远"的位置继续。
- (void)setSpriteLayerPaused:(BOOL)paused {
    CALayer *layer = self.spriteLayer;
    if (!layer) return;
    if (paused) {
        if (layer.speed == 0.0) return;
        CFTimeInterval now = [layer convertTime:CACurrentMediaTime() fromLayer:nil];
        layer.speed = 0.0;
        layer.timeOffset = now;
    } else {
        if (layer.speed != 0.0) return;
        CFTimeInterval pausedAt = layer.timeOffset;
        layer.speed = 1.0;
        layer.timeOffset = 0.0;
        layer.beginTime = 0.0;
        layer.beginTime = [layer convertTime:CACurrentMediaTime() fromLayer:nil] - pausedAt;
    }
}
- (void)setAgentActive:(BOOL)active {
    if (_agentActive == active) return;
    _agentActive = active;
    // 工作期间不会抽取待机动作。仅在进入工作态时释放，当前动画和工作循环各自持有帧。
    if (active) [self.gestureCache removeAllObjects];
    [self updateLookTracking];
}
- (void)startLookTracking {
    if (!self.hasLookRows || self.globalMouseMonitor || self.localMouseMonitor) return;
    __weak PetView *weakSelf = self;
    self.globalMouseMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
        handler:^(NSEvent *event) {
            [weakSelf updateLookForMouseMove];
        }];
    self.localMouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
        handler:^NSEvent *(NSEvent *event) {
            [weakSelf updateLookForMouseMove];
            return event;
        }];
}
- (void)stopLookTracking {
    if (self.globalMouseMonitor) {
        [NSEvent removeMonitor:self.globalMouseMonitor];
        self.globalMouseMonitor = nil;
    }
    if (self.localMouseMonitor) {
        [NSEvent removeMonitor:self.localMouseMonitor];
        self.localMouseMonitor = nil;
    }
}
- (void)updateLookTracking {
    // 工作、隐藏或离开窗口时不需要接收全局移动事件。宠物自身的热区仍由 NSTrackingArea 处理。
    if (self.hasLookRows && self.window && !self.animationSuspended && !self.agentActive)
        [self startLookTracking];
    else [self stopLookTracking];
}
// 注意力有惯性也有衰减，这是活物和传感器的分水岭。
//
// 改造前是鼠标一动就实时跟随——那是摄像头。现在是：多数移动它压根不理会，偶尔才
// "注意到"，看一阵子就失去兴趣回正，而且短期内不会再被同一波移动勾走。
// 副作用是开销大幅下降：原来屏幕上每个鼠标事件都要换一次朝向定格并重绘，现在只有
// 真正处于注意状态的那几秒才跟。
- (void)releaseAttention {
    if (self.lookDirection < 0) return;
    self.lookDirection = -1;
    self.attentionCooldownUntil = CFAbsoluteTimeGetCurrent() +
        4.0 + 8.0 * (arc4random_uniform(1000) / 1000.0);
    [self playRow:0 throughFrame:5 oneShot:NO];
}
- (void)updateLookForMouseMove {
    if (self.activeClip && ![self.activeClip isEqual:@"idle"]) return;
    if (!self.hasLookRows || self.draggingPet || self.oneShot || self.agentActive ||
        self.microActive || !self.window) return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (self.lookDirection < 0) {
        if (now < self.attentionCooldownUntil) return;
        // 绝大多数移动都不理会。这一条就是"惰性"本身。
        if (arc4random_uniform(100) >= 12) return;
        self.attentionUntil = now + 3.0 + 5.0 * (arc4random_uniform(1000) / 1000.0);
    }

    // 通过冷却和概率判断后再向窗口系统查询位置。
    NSPoint screenPoint = NSEvent.mouseLocation;
    NSPoint windowPoint = [self.window convertPointFromScreen:screenPoint];
    NSPoint localPoint = [self convertPoint:windowPoint fromView:nil];
    if (NSPointInRect(localPoint, self.bounds)) return;

    NSPoint center = [self convertPoint:NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds)) toView:nil];
    center = [self.window convertPointToScreen:center];
    CGFloat dx = screenPoint.x - center.x;
    CGFloat dy = screenPoint.y - center.y;
    if (hypot(dx, dy) <= 1.0) return;

    CGFloat degrees = fmod(atan2(dx, dy) * 180.0 / M_PI + 360.0, 360.0);
    NSInteger direction = ((NSInteger)llround(degrees / 22.5)) % 16;
    if (direction == self.lookDirection) return;

    self.lookDirection = direction;
    self.rowIndex = 9 + direction / 8;
    self.frameIndex = direction % 8;
    self.needsDisplay = YES;
}
- (NSArray<NSNumber *> *)framesFromZeroThrough:(NSInteger)last {
    NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:last + 1];
    for (NSInteger index = 0; index <= last; index++) [result addObject:@(index)];
    return result;
}
// 全 1 的停留表 = 原来的匀速播放。
- (NSArray<NSNumber *> *)uniformHoldsForCount:(NSUInteger)count {
    NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index++) [result addObject:@1];
    return result;
}
// 待机的停留表：整轮统一放慢或加快，**绝不定格某一帧**。
//
// 试过"随机挑一帧长停 8~18 拍"做发呆，实测很别扭，别改回去。原因是素材不受控：
// 每套素材的待机行内容都不一样，第 0 帧也不保证是自然站姿，随便定格一帧经常停在
// 动作做到一半的姿势上，读起来是"动画卡住了"而不是"它在休息"。
// 改成只调速度：慢下来同样能读出"它安静了"，而且因为始终在动，任何素材都不会翻车。
//
// 速度在 1~3 拍/帧之间随机游走（0.22~0.66s 一帧），并在一轮之内从上一档平滑过渡到
// 新一档，避免在循环接缝处突然变速。上限压在 3 拍，再慢就接近定格了。
// 现在返回匀速，等于关掉了这个行为。frameHolds 机制本身保留：微动层要用它做
// "慢放一个已有动作"和"定格朝向若干拍"，而且全 1 时行为和改造前完全一致，留着零成本。
//
// 两版都试过，都不行，别再往回走：
//   1. 随机挑一帧长停 8~18 拍做"发呆"——素材不受控，第 0 帧也不保证是自然站姿，
//      经常停在动作做到一半的姿势上，读起来是"动画卡住了"。
//   2. 整轮 1~3 拍随机游走做"慢下来"——同样是在改一条连续动画的播放节奏，
//      观感是掉帧，不是休息。
// 结论：待机行本身已经是完整循环，动它的节奏一律读成故障。待机的活物感要靠
// **往流里插入有始有终的动作**（微动层），而不是改流本身的速度。
- (NSArray<NSNumber *> *)idleHoldsForCount:(NSUInteger)count {
    return [self uniformHoldsForCount:count];
}
- (BOOL)isIdleRow:(NSInteger)row {
    return row == 0;
}
- (void)configureEnhancementForSprite:(NSString *)path {
    [self cancelIdleDelay];
    self.pendingAction = nil;
    [self stopClip];
    [self stopBreathing];
    self.enhancement = [CCPetsPetEnhancement loadForSprite:path rowCount:self.spriteRowCount];
    [self.idleLayers.root removeFromSuperlayer];
    self.idleLayers = [[CCPetsIdleLayers alloc] initWithFrames:self.enhancement.idleLayers
                                                       parts:self.enhancement.parts];
    if (self.idleLayers) {
        [self.idleLayers configureBreathing:self.enhancement.breathing];
        [self.spriteLayer addSublayer:self.idleLayers.root];
        [self.idleLayers resize:self.spriteLayer.bounds.size];
    }
    CALayerContentsFilter filter = self.enhancement.smooth ? kCAFilterLinear : kCAFilterNearest;
    self.spriteLayer.magnificationFilter = filter;
    self.spriteLayer.minificationFilter = filter;
    [self selectSequenceFrame];
}
// 高清条带走离散关键帧，不提高全局定时器频率。使用图层本地时间，睡眠期间
// 既有的 speed/timeOffset 暂停机制同时冻结动画和一次性动作的截止时刻。
- (CGSize)clipPixelSize {
    if (!self.enhancement.smooth) return CGSizeZero;
    CGFloat scale = self.spriteLayer.contentsScale;
    return CGSizeMake(ceil(self.spriteCacheSize.width * scale), ceil(self.spriteCacheSize.height * scale));
}
- (BOOL)playClip:(NSString *)name {
    CCPetsClip *clip = self.enhancement.clips[name];
    if (!clip || self.rowIndex != 0 || self.oneShot || self.agentActive || self.draggingPet) return NO;
    if ([self.activeClip isEqual:name]) return YES;
    return [self playClip:name frames:[clip decodeFramesForSize:[self clipPixelSize]]];
}
- (BOOL)playClip:(NSString *)name frames:(NSArray *)frames {
    CCPetsClip *clip = self.enhancement.clips[name];
    if (!clip || !frames.count || self.rowIndex != 0 || self.oneShot || self.agentActive || self.draggingPet) return NO;
    [self cancelIdleDelay];
    [self releaseLoopFrames];
    // 入睡前已长时间没有交互。保留当前图层的强引用，释放工作动作和预览。
    if ([name isEqual:@"sleep"]) [self purgeFrameCaches];
    self.pendingAction = nil;
    [self stopClip];
    self.activeClip = name;
    self.activeClipFrames = frames;
    if ([name isEqual:@"sleep"] && ![self.enhancement.motion isEqual:@"hover"]) [self stopBreathing];
    BOOL loop = [name isEqual:@"idle"] || [name isEqual:@"sleep"];
    double duration = clip.duration * (self.lowPowerMode ? 1.5 : 1) * (self.reduceMotion ? 2 : 1);
    CFTimeInterval now = [self.spriteLayer convertTime:CACurrentMediaTime() fromLayer:nil];
    self.clipEnd = loop ? 0 : now + duration;
    if (frames.count > 1) {
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
        animation.values = frames;
        animation.keyTimes = clip.keyTimes;
        animation.calculationMode = kCAAnimationDiscrete;
        animation.duration = duration;
        animation.beginTime = now;
        animation.repeatCount = loop ? HUGE_VALF : 1;
        animation.fillMode = kCAFillModeForwards;
        animation.removedOnCompletion = NO;
        [self.spriteLayer addAnimation:animation forKey:@"petClip"];
    }
    self.needsDisplay = YES;
    return YES;
}
- (void)stopClip {
    if (!self.activeClip) return;
    // 外部交互可随时打断睡眠或一次性条带，不能等上一段的结束时间才恢复走帧。
    if (self.frameTimer.fireDate.timeIntervalSinceNow > self.frameTimer.timeInterval) {
        self.frameTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.frameTimer.timeInterval];
    }
    if ([self.activeClip isEqual:@"sleep"] && ![self.enhancement.motion isEqual:@"hover"]) [self stopBreathing];
    [self.spriteLayer removeAnimationForKey:@"petClip"];
    self.activeClip = nil;
    self.activeClipFrames = nil;
    self.clipEnd = 0;
    self.needsDisplay = YES;
}
// 只在推进待机序列时消耗眨眼次数。缩放、重绘和其他动作均不改变计数。
- (void)selectSequenceFrame {
    NSInteger frame = self.frames[self.sequenceIndex].integerValue;
    if (self.enhancement && [self isIdleRow:self.rowIndex] && !self.oneShot) {
        if (!self.activeClip) [self playClip:@"idle"];
        frame = [self.enhancement nextIdleFrame:frame];
    }
    self.frameIndex = frame;
}
- (void)playCelebration {
    // ByteMochi 的挥手行后四格是起跳、腾空和落地，其他宠物沿用挥手。
    [self playRow:3 throughFrame:3 oneShot:YES];
    if (!self.enhancement.byteMochiActions) return;
    self.frames = @[@4,@5,@6,@7,@4,@0];
    self.frameHolds = [self uniformHoldsForCount:self.frames.count];
    [self selectSequenceFrame];
}
- (void)playRow:(NSInteger)row throughFrame:(NSInteger)last oneShot:(BOOL)oneShot {
    if (!oneShot && !self.oneShot && self.rowIndex == row) return;
    // 任何外部动作（悬停、拖动、agent 事件）都直接接管，微动无条件让位。
    if (self.microActive) {
        self.microActive = NO;
        [self scheduleNextMicroBehavior];
    }
    self.lookDirection = -1;
    self.frameRows = nil;
    self.rowIndex = row;
    self.frames = [self framesFromZeroThrough:last];
    self.frameHolds = [self isIdleRow:row] && !oneShot
        ? [self idleHoldsForCount:self.frames.count]
        : [self uniformHoldsForCount:self.frames.count];
    self.holdTicks = 0;
    self.sequenceIndex = 0;
    self.oneShot = oneShot;
    [self selectSequenceFrame];
    self.needsDisplay = YES;
}
- (BOOL)isPocketPoint:(NSPoint)point {
    CGFloat centerX = NSMidX(self.bounds);
    CGFloat centerY = NSHeight(self.bounds) * 0.32;
    CGFloat dx = (point.x - centerX) / (NSWidth(self.bounds) * 0.22);
    CGFloat dy = (point.y - centerY) / (NSHeight(self.bounds) * 0.16);
    return dx * dx + dy * dy <= 1.0;
}
- (BOOL)updatePocketHoverForPoint:(NSPoint)point {
    BOOL overPocket = [self isPocketPoint:point];
    if (self.pocketHoverChanged) self.pocketHoverChanged(overPocket);
    if (overPocket) [NSCursor.pointingHandCursor set];
    else [NSCursor.arrowCursor set];
    return overPocket;
}
- (void)updateHoverForPoint:(NSPoint)point {
    [self noteActivity];
    BOOL overPocket = [self updatePocketHoverForPoint:point];
    if ([self.activeClip isEqual:@"wake"]) return;
    if (overPocket) {
        if (self.enhancement.workActions) [self playRow:4 throughFrame:4 oneShot:NO];
        else [self playRow:5 throughFrame:7 oneShot:NO];
    } else if (point.y >= NSHeight(self.bounds) * 0.58) {
        [NSCursor.pointingHandCursor set];
        [self playRow:4 throughFrame:4 oneShot:NO];
    } else if (point.y <= NSHeight(self.bounds) * 0.20) {
        [NSCursor.pointingHandCursor set];
        [self playRow:6 throughFrame:5 oneShot:NO];
    } else if (point.x >= NSWidth(self.bounds) * 0.66) {
        [NSCursor.arrowCursor set];
        [self playRow:3 throughFrame:3 oneShot:NO];
    } else if (point.x <= NSWidth(self.bounds) * 0.34) {
        [NSCursor.arrowCursor set];
        [self playRow:8 throughFrame:5 oneShot:NO];
    } else {
        [NSCursor.arrowCursor set];
        [self playRow:0 throughFrame:5 oneShot:NO];
    }
}
- (void)mouseEntered:(NSEvent *)event {
    [self mouseMoved:event];
}
- (void)mouseMoved:(NSEvent *)event {
    if (self.draggingPet) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    // 一次性动作只锁定动画，不应锁住面板热区。否则鼠标在动作期间进入后停住，
    // oneShot 结束时不会再收到 mouseMoved，额度面板就一直没有机会展示。
    if (self.oneShot || self.agentActive) {
        [self updatePocketHoverForPoint:point];
        return;
    }
    [self updateHoverForPoint:point];
}
- (void)mouseExited:(NSEvent *)event {
    if (self.draggingPet) return;
    if (self.pocketHoverChanged) self.pocketHoverChanged(NO);
    [NSCursor.arrowCursor set];
    if (self.agentActive || self.oneShot) return;
    [self playRow:0 throughFrame:5 oneShot:NO];
}
- (void)cancelIdleDelay {
    if (!self.quietTicks) return;
    self.quietTicks = 0;
    self.frameTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:self.frameTimer.timeInterval];
}
// 分层、定格和 CA 条带在两次动作之间不需要逐拍回调。只推迟这一次唤醒，
// 不更改帧间隔，普通精灵图、拖拽和工作动作依然按原速播放。
- (void)deferIdleTimer:(NSTimer *)timer layers:(CCPetsIdleLayers *)layers {
    if (!timer || self.draggingPet || self.microActive || self.oneShot || self.agentActive ||
        self.rowIndex != 0 || !self.window) return;
    NSTimeInterval interval = timer.timeInterval;
    NSInteger ticks = layers ? layers.ticksUntilMotion : NSIntegerMax;
    if ([self canStartMicroBehavior]) ticks = MIN(ticks, self.microCountdown);
    NSTimeInterval delay = 5;
    if (self.breathEnd) {
        CFTimeInterval now = [self.spriteLayer convertTime:CACurrentMediaTime() fromLayer:nil];
        delay = MIN(delay, self.breathEnd - now);
    }
    if (self.enhancement.clips[@"sleep"]) delay = MIN(delay, [self secondsUntilSleep]);
    ticks = MIN(ticks, (NSInteger)ceil(delay / interval));
    if (ticks <= 1) return;
    self.quietTicks = ticks - 1;
    timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:ticks * interval];
}
- (void)nextFrame:(NSTimer *)timer {
    NSInteger skipped = self.quietTicks;
    self.quietTicks = 0;
    if (self.lookDirection >= 0) {
        if (CFAbsoluteTimeGetCurrent() >= self.attentionUntil) [self releaseAttention];
        return;
    }
    // performWindowDragWithEvent: 会立即返回，且窗口服务器可能吞掉 mouseUp。
    // 动画时钟同时作为释放兜底，避免拖动状态永久停留在 running 行。
    if (self.draggingPet &&
        !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)) {
        [self endPetDrag];
        return;
    }
    [self updateBreathingAnimation];

    if (self.clipEnd || [self.activeClip isEqual:@"sleep"]) {
        // CA 已经在播放条带。只在动作结束或下一次需要启动呼吸时唤醒。
        CFTimeInterval now = [self.spriteLayer convertTime:CACurrentMediaTime() fromLayer:nil];
        if (!self.clipEnd || now < self.clipEnd) {
            CFTimeInterval deadline = self.clipEnd;
            if (self.breathEnd > now && (!deadline || self.breathEnd < deadline)) deadline = self.breathEnd;
            if (!deadline) timer.fireDate = NSDate.distantFuture;
            else if (deadline-now > timer.timeInterval) {
                timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:deadline-now];
            }
            return;
        }
        [self stopClip];
    }
    if (self.enhancement.clips[@"sleep"] && [self readyForSleep] && [self playClip:@"sleep"]) return;

    // 微动调度：只在待机且无人打扰时倒数，到点起一个小动作。
    if ([self canStartMicroBehavior]) {
        self.microCountdown -= 1 + skipped;
        if (self.microCountdown <= 0) {
            [self startMicroBehavior];
            return;
        }
    }

    if (self.activeClip || (self.enhancement.fixedIdleFrame && self.rowIndex == 0 && !self.oneShot)) {
        [self deferIdleTimer:timer layers:nil];
        return;
    }
    if (self.idleLayers && self.rowIndex == 0 && !self.oneShot) {
        if (skipped) [self.idleLayers skipQuietTicks:skipped];
        NSPoint delta = NSZeroPoint;
        if (self.idleLayers.needsGazeDirection && self.window && !self.reduceMotion) {
            NSPoint mouse = self.window.mouseLocationOutsideOfEventStream;
            delta = NSMakePoint(mouse.x - NSMidX(self.frame), mouse.y - NSMidY(self.frame));
        }
        [self.idleLayers tickLookingToward:delta];
        [self deferIdleTimer:timer layers:self.idleLayers];
        return;
    }
    // 当前帧还没停够拍数就原地不动。停留期间连 needsDisplay 都不置，这一拍是纯空转。
    self.holdTicks += 1;
    if (self.holdTicks < [self holdForSequenceIndex:self.sequenceIndex]) return;
    self.holdTicks = 0;

    self.sequenceIndex += 1;
    if (self.sequenceIndex >= self.frames.count) {
        if (self.oneShot) {
            self.rowIndex = 0;
            self.frames = [self framesFromZeroThrough:5];
            self.frameHolds = [self idleHoldsForCount:self.frames.count];
            self.oneShot = NO;
            self.agentActive = NO;
            self.microActive = NO;
            [self scheduleNextMicroBehavior];
        } else if (self.microActive) {
            // 微动播完就回待机。这条分支独立于 oneShot，所以不会清 agentActive。
            [self endMicroBehavior];
            self.needsDisplay = YES;
            return;
        }
        self.sequenceIndex = 0;
    }
    [self selectSequenceFrame];
    self.needsDisplay = YES;
}
- (NSUInteger)holdForSequenceIndex:(NSUInteger)index {
    if (index >= self.frameHolds.count) return 1;
    NSUInteger hold = self.frameHolds[index].unsignedIntegerValue;
    return hold > 0 ? hold : 1;
}
- (void)resetAgentToIdle {
    [self noteActivity];
    self.agentActive = NO;
    if (self.microActive) [self endMicroBehavior];
    [self playRow:0 throughFrame:5 oneShot:NO];
}
- (void)handleAgentEvent:(NSString *)event tool:(NSString *)tool failed:(BOOL)failed {
    // 会话退出不代表任务成功；直接恢复待机，不播放完成动作。
    if ([event isEqualToString:@"SessionEnd"]) {
        [self resetAgentToIdle];
        return;
    }
    [self noteActivity];
    [self bumpExertion];
    if (self.enhancement.workActions) {
        if ([event isEqual:@"UserPromptSubmit"] || [event isEqual:@"AutoReviewRequest"]) {
            self.agentActive = YES;
            [self playRow:8 throughFrame:5 oneShot:NO];
            return;
        }
        if ([event isEqual:@"PermissionRequest"] || [event isEqual:@"Notification"]) {
            self.agentActive = YES;
            [self playRow:6 throughFrame:5 oneShot:[event isEqual:@"Notification"]];
            return;
        }
        if ([event isEqual:@"PreToolUse"]) {
            self.agentActive = YES;
            NSString *lower = tool.lowercaseString;
            BOOL typing = [lower containsString:@"bash"] || [lower containsString:@"exec"] ||
                [lower containsString:@"edit"] || [lower containsString:@"write"] ||
                [lower containsString:@"patch"];
            [self playRow:typing ? 7 : 8 throughFrame:5 oneShot:NO];
            return;
        }
        if ([event isEqual:@"Stop"] || [event isEqual:@"TaskCompleted"] || [event isEqual:@"SubagentStop"]) {
            self.agentActive = YES;
            [self playCelebration];
            return;
        }
    }
    if ([event isEqualToString:@"SessionStart"]) {
        self.agentActive = YES;
        [self playRow:4 throughFrame:4 oneShot:YES];
    } else if ([event isEqualToString:@"UserPromptSubmit"]) {
        self.agentActive = YES;
        [self playRow:5 throughFrame:7 oneShot:NO];
    } else if ([event isEqualToString:@"PermissionRequest"]) {
        self.agentActive = YES;
        [self playRow:4 throughFrame:4 oneShot:NO];
    } else if ([event isEqualToString:@"AutoReviewRequest"]) {
        self.agentActive = YES;
        [self playRow:8 throughFrame:5 oneShot:NO];
    } else if ([event isEqualToString:@"PreToolUse"]) {
        self.agentActive = YES;
        NSString *lower = tool.lowercaseString;
        if ([lower containsString:@"bash"] || [lower containsString:@"exec"]) {
            [self playRow:1 throughFrame:7 oneShot:NO];
        } else if ([lower containsString:@"patch"] || [lower containsString:@"edit"] || [lower containsString:@"write"]) {
            [self playRow:7 throughFrame:5 oneShot:NO];
        } else if ([lower containsString:@"read"] || [lower containsString:@"search"] || [lower containsString:@"find"] ||
                   [lower containsString:@"grep"] || [lower containsString:@"glob"] || [lower containsString:@"web"] ||
                   [lower hasPrefix:@"mcp__"]) {
            [self playRow:3 throughFrame:3 oneShot:NO];
        } else if ([lower isEqualToString:@"task"] || [lower containsString:@"agent"]) {
            [self playRow:6 throughFrame:5 oneShot:NO];
        } else {
            [self playRow:8 throughFrame:5 oneShot:NO];
        }
    } else if ([event isEqualToString:@"SubagentStart"] || [event isEqualToString:@"TaskCreated"]) {
        self.agentActive = YES;
        [self playRow:6 throughFrame:5 oneShot:NO];
    } else if ([event isEqualToString:@"PostToolUse"] || [event isEqualToString:@"PostToolUseFailure"]) {
        self.agentActive = YES;
        [self playRow:failed ? 5 : 7 throughFrame:failed ? 7 : 5 oneShot:YES];
    } else if ([event isEqualToString:@"StopFailure"]) {
        self.agentActive = YES;
        [self playRow:5 throughFrame:7 oneShot:YES];
    } else if ([event isEqualToString:@"Notification"]) {
        self.agentActive = YES;
        [self playRow:4 throughFrame:4 oneShot:YES];
    } else if ([event isEqualToString:@"Stop"] || [event isEqualToString:@"SubagentStop"] ||
               [event isEqualToString:@"TaskCompleted"]) {
        self.agentActive = YES;
        [self playRow:3 throughFrame:3 oneShot:YES];
    }
}
// 不移除正在播放的 contents 或关键帧。旧的异步请求完成后不能把缓存重新填满。
- (void)releaseLoopAtIndex:(NSUInteger)index {
    if (!_loopBytes[index]) return;
    for (NSUInteger i = 0; i < 8; i++) _loopFrames[index][i] = nil;
    _loopBytes[index] = 0;
}
- (void)releaseLoopFrames {
    [self releaseLoopAtIndex:0];
    [self releaseLoopAtIndex:1];
}
- (void)purgeTransientFrames {
    self.pendingAction = nil;
    [self.cellCache removeAllObjects];
    [self.gestureCache removeAllObjects];
    [self.petMenuPreviewCache removeAllObjects];
}
- (void)purgeFrameCaches {
    [self releaseLoopFrames];
    [self purgeTransientFrames];
}
- (void)resizeLoopFrames {
    if (![self.activeClip isEqual:@"idle"] && ![self.activeClip isEqual:@"sleep"]) return;
    NSArray *frames = [self.enhancement.clips[self.activeClip] decodeFramesForSize:[self clipPixelSize]];
    if (!frames.count) return;
    CAKeyframeAnimation *loop = [[self.spriteLayer animationForKey:@"petClip"] copy];
    if (loop) {
        loop.values = frames;
        [self.spriteLayer addAnimation:loop forKey:@"petClip"];
    }
    self.activeClipFrames = frames;
    self.needsDisplay = YES;
}
- (void)rebuildSpriteCache {
    [self purgeFrameCaches];
    CGFloat scale = self.spriteScale;
    CGSize previous = [self clipPixelSize];
    self.spriteLayer.contentsScale = scale;
    // 上限按倍率和行数定，不能写死：11 行素材光十六向朝向就占 16 格，加上待机和动作帧，
    // 固定 6MB（视网膜下约 18 格）会卡在淘汰边缘，鼠标绕着宠物转就不停重栅格化。
    //
    // 但也不能给太多。实测这一块是常驻内存最大的单一新增项：视网膜下每格 328KB，
    // 原来给 48 格 = 15.4MB，而真实活跃工作集只有待机 6 帧 + 当前动作 ≤8 帧 +
    // 偶尔几个朝向格，20 格足够，超出的部分纯粹是白占着。
    NSSize pointSize = NSInsetRect(self.bounds, 2, 0).size;
    self.spriteCacheSize = pointSize;
    if (self.enhancement.smooth && self.activeClip && !CGSizeEqualToSize(previous, [self clipPixelSize])) {
        // 滑动大小时复用原动画，停下再按新倍率换帧，保留 beginTime。
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(resizeLoopFrames) object:nil];
        [self performSelector:@selector(resizeLoopFrames) withObject:nil afterDelay:0.15];
    }
    NSUInteger cellCost = (NSUInteger)(ceil(pointSize.width * scale) *
        ceil(pointSize.height * scale) * 4);
    NSUInteger affordable = MIN((NSUInteger)(self.spriteRowCount * 8), (NSUInteger)20);
    self.cellCache.countLimit = affordable;
    self.cellCache.totalCostLimit = MIN(12 * 1024 * 1024, MAX(cellCost * affordable, (NSUInteger)(2 * 1024 * 1024)));
    [self updateSpriteContents];
}
// 视网膜屏上必须按 backingScaleFactor 栅格化。原来 drawRect: 是直接画进 2x 的后备存储，
// 等于按实际屏幕分辨率采样源格；预栅格化成 1x 位图再让 layer 放大，
// 会比改造前糊一档。
- (CGFloat)spriteScale {
    CGFloat scale = self.window.backingScaleFactor;
    return scale > 0 ? scale : 1.0;
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    // 换显示器会改 backingScaleFactor，缓存里全是按旧倍率栅格化的位图，必须整体作废。
    [self rebuildSpriteCache];
}
// NSCache 可以在插入时或交给 CALayer 之前淘汰当前帧。返回 ARC 管理的对象，
// 让调用方持有图片，避免把仅由缓存保活的 CGImageRef 传给 setContents:。
- (id)cellImageForRow:(NSInteger)row frame:(NSInteger)frame {
    if (!self.sheet || self.spriteRowCount <= 0) return nil;
    // 压力警告下 NSCache 可能刚插入就淘汰。仅给正在循环的动作保留引用，
    // 让第二轮起不再重复解压、缩放和处理白边。单次动作、视线定格不需要。
    BOOL loop = !self.animationSuspended && !self.oneShot && !self.microActive &&
        self.lookDirection < 0 && row == self.rowIndex && frame >= 0 && frame < 8;
    NSUInteger index = row == 8 ? 1 : 0;
    if (loop && _loopFrames[index][frame]) return _loopFrames[index][frame];
    NSNumber *key = @(row * 8 + frame);
    id cached = [self.cellCache objectForKey:key];
    id image = cached ?: [self renderCellForRow:row frame:frame];
    if (!image) return nil;
    CGImageRef bitmap = (__bridge CGImageRef)image;
    NSUInteger bytes = CGImageGetBytesPerRow(bitmap) * CGImageGetHeight(bitmap);
    if (!cached) [self.cellCache setObject:image forKey:key cost:bytes];
    if (loop) {
        NSUInteger limit = self.cellCache.totalCostLimit;
        if (_loopBytes[0] + _loopBytes[1] + bytes > limit) [self releaseLoopAtIndex:1 - index];
        if (_loopBytes[index] + bytes <= limit) {
            _loopFrames[index][frame] = image;
            _loopBytes[index] += bytes;
        }
    }
    return image;
}
- (NSArray *)framesForRow:(NSInteger)row count:(NSInteger)count pointSize:(NSSize)pointSize {
    if (!self.sheet || row < 0 || row >= self.spriteRowCount) return @[];
    NSMutableArray *frames = [NSMutableArray arrayWithCapacity:count];
    for (NSInteger frame = 0; frame < MIN(count, 8); frame++) {
        @autoreleasepool {
            id image = [self renderCellForRow:row frame:frame pointSize:pointSize];
            if (image) [frames addObject:image];
        }
    }
    return frames;
}
- (id)renderCellForRow:(NSInteger)row frame:(NSInteger)frame {
    return [self renderCellForRow:row frame:frame pointSize:NSInsetRect(self.bounds, 2, 0).size];
}
- (id)renderCellForRow:(NSInteger)row frame:(NSInteger)frame pointSize:(NSSize)pointSize {
    if (pointSize.width <= 0 || pointSize.height <= 0) return nil;
    CGFloat scale = self.spriteScale;
    NSInteger pixelWidth = (NSInteger)ceil(pointSize.width * scale);
    NSInteger pixelHeight = (NSInteger)ceil(pointSize.height * scale);

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:pixelWidth pixelsHigh:pixelHeight
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = pointSize;

    CGFloat cellWidth = self.sheet.size.width / 8.0;
    CGFloat cellHeight = self.sheet.size.height / self.spriteRowCount;
    NSRect source = NSMakeRect(frame * cellWidth,
        self.sheet.size.height - (row + 1) * cellHeight, cellWidth, cellHeight);

    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    CGImageRef tile = CopyPetFrame(self.sheet, self.spriteRowCount, row, frame);
    NSImage *image = self.sheet;
    if (tile) {
        image = [[NSImage alloc] initWithCGImage:tile size:NSZeroSize];
        source = (NSRect){NSZeroPoint, image.size};
        CGImageRelease(tile);
    }
    [image drawInRect:NSMakeRect(0, 0, pointSize.width, pointSize.height) fromRect:source
        operation:NSCompositingOperationSourceOver fraction:1.0
        respectFlipped:NO hints:@{NSImageHintInterpolation:
            @(self.enhancement.smooth ? NSImageInterpolationHigh : NSImageInterpolationNone)}];
    [NSGraphicsContext restoreGraphicsState];

    id cell = (__bridge id)rep.CGImage;
    if (!cell) return nil;
    return self.enhancement ? [self.enhancement displayFrame:cell] : cell;
}
// 只打标记，真正换图交给 AppKit 的显示周期。
//
// 不要改回"在 setter 里同步换 contents"：十六向跟随装的是全局鼠标监听，屏幕上每个
// 鼠标移动事件都会写 rowIndex/frameIndex（一次方向变化还是连写两个）。同步更新等于
// 几百次/秒一次不落，实测疯狂动鼠标时 CPU 6~8%，冷缓存期峰值 12.5%。改造前那两个是
// 无副作用的纯属性 + needsDisplay，由 AppKit 合并成每刷新周期最多一次——这里要还原的
// 就是那个语义。
- (void)updateSpriteContents {
    self.needsDisplay = YES;
}
// layer-backed 视图走 updateLayer 而不是 drawRect:，AppKit 每个显示周期最多调一次。
- (BOOL)wantsUpdateLayer {
    return YES;
}
// 换 contents 会触发 CA 默认的 0.25s 淡入。逐帧动画上那就是一层永久的拖影，必须关掉。
- (void)updateLayer {
    BOOL layered = self.idleLayers && self.rowIndex == 0 && !self.activeClip && !self.oneShot;
    BOOL switchingLayers = self.idleLayers && self.idleLayers.root.hidden == layered;
    id cell = layered ? nil : self.activeClip ? self.activeClipFrames.firstObject :
        [self cellImageForRow:self.rowIndex frame:self.frameIndex];
    if (!cell && !layered) return;
    // 逐帧动画默认必须关掉隐式动画，否则每一帧都带 0.25s 淡入，等于一层永久拖影。
    // 整帧动作和分层待机交接时，在切换子图层可见性前做一次过渡。
    if ((self.fadeNextContents || switchingLayers) && !self.reduceMotion) {
        CATransition *fade = [CATransition animation];
        fade.type = kCATransitionFade;
        fade.duration = switchingLayers ? 0.10 : 0.13;
        [self.spriteLayer addAnimation:fade forKey:@"contentsFade"];
    }
    self.fadeNextContents = NO;
    if (switchingLayers) [self stopBreathing];
    [self.idleLayers setVisible:layered reduceMotion:self.reduceMotion lowPower:self.lowPowerMode];
    [self updateBreathingAnimation];
    if (self.spriteLayer.contents == cell) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.spriteLayer.contents = cell;
    [CATransaction commit];
}
- (void)layout {
    [super layout];
    [self refreshSpriteSize];
}
- (void)refreshSpriteSize {
    [self layoutSpriteLayer];
    // 每格缓存的键只包含行/帧，尺寸改变后必须清掉旧尺寸的位图。
    if (!NSEqualSizes(self.spriteCacheSize, NSInsetRect(self.bounds, 2, 0).size)) {
        [self rebuildSpriteCache];
    }
}
- (void)setFrame:(NSRect)newFrame {
    [super setFrame:newFrame];
    [self refreshSpriteSize];
}
- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self refreshSpriteSize];
}
// 锚点是脚底 (0.5, 0)，所以不能直接设 frame——那会把锚点当左下角算。改用 bounds + position。
- (void)layoutSpriteLayer {
    NSRect target = NSInsetRect(self.bounds, 2, 0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.spriteLayer.bounds = CGRectMake(0, 0, NSWidth(target), NSHeight(target));
    [self.idleLayers resize:target.size];
    self.spriteLayer.position = CGPointMake(NSMidX(target), NSMinY(target));
    [CATransaction commit];
}
// 借用原有帧时钟在呼气结束后排下一轮，插值由 CA 完成。图层暂停时本地时间也停止。
- (void)stopBreathing {
    self.breathEnd = 0;
    [self.spriteLayer removeAnimationForKey:@"breath"];
    [self.idleLayers stopBreathing];
}
- (void)updateBreathingAnimation {
    if (!self.window || self.reduceMotion || [self.enhancement.motion isEqual:@"none"]) {
        if (self.breathEnd) [self stopBreathing];
        return;
    }
    if (self.animationSuspended) return;
    CFTimeInterval now = [self.spriteLayer convertTime:CACurrentMediaTime() fromLayer:nil];
    if (now < self.breathEnd) return;
    [self startBreathAtTime:now];
}
- (void)startBreathAtTime:(CFTimeInterval)now {
    NSString *motion = self.enhancement.motion;
    BOOL hover = [motion isEqual:@"hover"];
    BOOL sleeping = [self.activeClip isEqual:@"sleep"];
    BOOL working = self.agentActive && !self.oneShot;
    BOOL layered = self.enhancement.breathing && !self.idleLayers.root.hidden &&
        self.rowIndex == 0 && !self.activeClip && !self.oneShot;
    // 明确的动作已有重心变化，不额外叠加。悬浮型物件仍沿用位置动画。
    if (!hover && (self.draggingPet || self.oneShot || self.microActive ||
        self.clipEnd || (self.rowIndex != 0 && !working))) return;
    NSInteger level = [self exertionLevel];
    double duration = BreathRange(3.8, 4.8);
    double amplitude = layered ? 0.0048 : 0.0022;
    if (hover) {
        duration = 3.6;
    } else if (sleeping) {
        duration = BreathRange(5.1, 6.6);
        amplitude = 0.0036;
    } else if (working) {
        duration = BreathRange(3.2, 4.0);
        amplitude = 0.0013;
    } else if (level) {
        duration *= level == 1 ? 0.91 : 0.78;
        amplitude *= level == 1 ? 1.05 : 1.15;
    } else if (arc4random_uniform(12) == 0) {
        duration *= 1.12;
        amplitude *= 1.23;
    }
    if (self.lowPowerMode) duration *= 1.15;
    // 分层只伸展躯干部位，整帧降级为以脚底为轴的微幅呼吸。比例不随显示倍率改变。
    double peak = hover ? 1.5 : amplitude * BreathRange(0.88, 1.10);
    if (layered) peak *= self.spriteLayer.bounds.size.height;
    CAKeyframeAnimation *curve = [CAKeyframeAnimation animationWithKeyPath:
        layered ? @"bounds.size.height" : hover ? @"position.y" : @"transform.scale.y"];
    curve.additive = layered || hover;
    curve.beginTime = now;
    curve.duration = duration;
    double rest = curve.additive ? 0 : 1;
    curve.values = hover ? @[@0, @(peak), @0] :
        @[@(rest), @(rest+peak), @(rest+peak), @(rest), @(rest)];
    double inhale = BreathRange(0.29, 0.34);
    curve.keyTimes = hover ? @[@0, @0.5, @1] :
        @[@0, @(inhale), @(inhale + 0.045), @(BreathRange(0.83, 0.89)), @1];
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    curve.timingFunctions = hover ? @[ease, ease] : @[ease, ease,
        [CAMediaTimingFunction functionWithControlPoints:0.30 :0 :0.42 :1], ease];
    if (layered) [self.idleLayers applyBreath:curve];
    else [self.spriteLayer addAnimation:curve forKey:@"breath"];
    self.breathEnd = now + duration;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateLookTracking];
    // 进窗口才知道 backingScaleFactor，缓存要按真实倍率重建；呼吸也从这里起步。
    [self rebuildSpriteCache];
    [self updateBreathingAnimation];
    [self restoreLastActivity];
}
- (void)setRowIndex:(NSInteger)value {
    if (_rowIndex == value) return;
    BOOL switchingWork = self.agentActive &&
        ((_rowIndex == 7 && value == 8) || (_rowIndex == 8 && value == 7));
    if (!switchingWork) [self releaseLoopFrames];
    [self cancelIdleDelay];
    self.pendingAction = nil;
    if (value != 0) [self stopClip];
    _rowIndex = value;
    if (self.enhancement.byteMochiActions) [self updateFrameTimer];
    [self updateSpriteContents];
}
- (void)setFrameIndex:(NSInteger)value {
    if (_frameIndex == value) return;
    _frameIndex = value;
    [self updateSpriteContents];
}
- (void)setSheet:(NSImage *)sheet {
    if (_sheet == sheet) return;
    _sheet = sheet;
    [self rebuildSpriteCache];
}
- (void)setSpriteRowCount:(NSInteger)count {
    if (_spriteRowCount == count) return;
    _spriteRowCount = count;
    [self rebuildSpriteCache];
}
- (void)applySheet:(NSImage *)sheet petID:(NSString *)petID rowCount:(NSInteger)rowCount
        spritePath:(NSString *)path {
    // 直接写 ivar 再统一重建：走 setter 会因为 sheet 和 rowCount 分两次设置而拿旧行数
    // 白裁一遍缓存。
    _sheet = sheet;
    _spriteRowCount = rowCount;
    _rowIndex = 0;
    _frameIndex = 0;
    self.lookDirection = -1;
    self.currentPetID = petID;
    self.sequenceIndex = 0;
    self.frames = [self framesFromZeroThrough:5];
    self.frameHolds = [self idleHoldsForCount:self.frames.count];
    self.holdTicks = 0;
    self.oneShot = NO;
    self.microActive = NO;
    self.frameRows = nil;
    [self configureEnhancementForSprite:path];
    [self updateFrameTimer];
    self.interactionClickCount = 0;
    self.lastInteractionClickAt = 0;
    [self rebuildSpriteCache];
    [self rebuildCapabilities];
    [self updateLookTracking];
}
@end
