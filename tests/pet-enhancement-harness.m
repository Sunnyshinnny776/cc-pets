#import "PetView+Private.h"
#import "CCPetsPetValidation.h"
#import "CCPetsFrameStore.h"
#import <CommonCrypto/CommonDigest.h>
#import <assert.h>

const NSTimeInterval PetFrameInterval = 0.22;
@interface PetView (TestClock)
- (void)purgeTransientFrames;
- (void)nextFrame:(NSTimer *)timer;
- (void)startBreathAtTime:(CFTimeInterval)time;
- (void)stopBreathing;
- (void)resizeLoopFrames;
@end

static void Save(NSDictionary *config, NSString *path) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:config options:0 error:NULL];
    assert([json writeToFile:path atomically:YES]);
}

static void WaitForAction(PetView *view) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (view.pendingAction && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
    assert(!view.pendingAction);
}

static NSString *Digest(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hash = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof digest; i++) [hash appendFormat:@"%02x", digest[i]];
    return hash;
}

static void VerifyClips(PetView *view, NSString *path, NSMutableDictionary *config) {
    NSString *directory = path.stringByDeletingLastPathComponent;
    NSString *sidecar = [directory stringByAppendingPathComponent:@"cc-pet.json"];
    NSBitmapImageRep *strip = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:24 pixelsHigh:13 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(strip.bitmapData, 0, strip.bytesPerRow * 13);
    NSUInteger red[] = {255, 0, 0, 255}, blue[] = {0, 0, 255, 255};
    [strip setPixel:red atX:5 y:5];
    [strip setPixel:blue atX:17 y:5];
    NSData *png = [strip representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSDictionary *entry = @{@"sha256": Digest(png), @"durationsMs": @[@100, @300]};
    NSMutableDictionary *clips = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"idle", @"sleep", @"wake", @"stretch"]) {
        NSString *file = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]];
        assert([png writeToFile:file options:NSDataWritingWithoutOverwriting error:NULL]);
        clips[name] = entry;
    }
    config[@"clips"] = clips;
    Save(config, sidecar);
    view.lowPowerMode = view.reduceMotion = NO;
    [view applySheet:view.sheet petID:@"clips" rowCount:9 spritePath:path];
    assert([view.activeClip isEqual:@"idle"]);
    [view updateLayer];
    assert(CGImageGetWidth((__bridge CGImageRef)view.spriteLayer.contents) == 12);
    CAKeyframeAnimation *animation = (id)[view.spriteLayer animationForKey:@"petClip"];
    assert(animation.values.count == 2 && fabs(animation.duration - 0.4) < 0.001);
    assert(fabs(animation.keyTimes.lastObject.doubleValue - 0.25) < 0.001);
    view.lastActivityTime = CFAbsoluteTimeGetCurrent() - 179;
    [view nextFrame:nil];
    assert([view.activeClip isEqual:@"idle"]);
    view.lastActivityTime = CFAbsoluteTimeGetCurrent() - 180;
    [view nextFrame:nil];
    assert([view.activeClip isEqual:@"sleep"]);
    view.lastActivitySavedAt = CFAbsoluteTimeGetCurrent();
    [view noteActivity];
    assert([view.activeClip isEqual:@"wake"]);
    view.animationSuspended = YES;
    assert(!view.frameTimer && view.spriteLayer.speed == 0);
    view.animationSuspended = NO;
    view.clipEnd = 1;
    [view nextFrame:nil];
    assert([view.activeClip isEqual:@"idle"]);
    assert([view playClip:@"stretch"]);
    [view handleAgentEvent:@"PreToolUse" tool:@"edit" failed:NO];
    assert(!view.activeClip && ![view.spriteLayer animationForKey:@"petClip"]);
    assert(view.rowIndex == 7 && view.agentActive && ![view playClip:@"sleep"]);
    [view resetAgentToIdle];
    assert([view.activeClip isEqual:@"idle"]);
    clips[@"sleep"] = @{@"sha256": @"bad", @"durationsMs": @[@100, @100]};
    clips[@"stretch"] = @{@"sha256": Digest(png), @"durationsMs": @[@0, @100]};
    clips[@"idle"] = @{@"sha256": Digest(png), @"durationsMs": @[@100]};
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"broken" rowCount:9 spritePath:path];
    assert(!view.activeClip && ![view.spriteLayer animationForKey:@"petClip"]);
    assert(!view.enhancement.clips[@"sleep"] && !view.enhancement.clips[@"stretch"]);
    assert(!view.enhancement.clips[@"wake"]);
    [config removeObjectForKey:@"clips"];
}

static void VerifyObject(PetView *view, NSString *path, NSMutableDictionary *config) {
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *sidecar = [dir stringByAppendingPathComponent:@"cc-pet.json"];
    config[@"behavior"] = @{@"scan": @0, @"track": @0, @"emotes": @0, @"rigid": @1};
    Save(config, sidecar);
    CCPetsPetEnhancement *legacy = [CCPetsPetEnhancement loadForSprite:path rowCount:9];
    assert(legacy.disableScan && legacy.disableTracking && legacy.disableEmotes && legacy.rigid);
    for (id bad in @[@"0", @2, @(-1), @0.5, NSNull.null]) {
        config[@"behavior"] = @{@"scan": bad, @"track": bad, @"emotes": bad, @"rigid": bad};
        Save(config, sidecar);
        CCPetsPetEnhancement *pet = [CCPetsPetEnhancement loadForSprite:path rowCount:9];
        assert(pet && !pet.disableScan && !pet.disableTracking && !pet.disableEmotes && !pet.rigid);
    }
    config[@"behavior"] = @{@"motion": @"none", @"scan": @NO, @"track": @NO,
                            @"emotes": @NO, @"rigid": @YES, @"idleFrame": @3};
    config[@"profile"] = @"work-v1";
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"box" rowCount:9 spritePath:path];
    assert([view.enhancement.motion isEqual:@"none"] && view.enhancement.disableEmotes && view.enhancement.rigid);
    assert(view.microBehaviorTable.count == 0 && !view.hasLookRows);
    for (int i = 0; i < 30; i++) [view nextFrame:nil];
    assert(view.frameIndex == 3 && !view.activeClip);
    [view startMicroBehavior];
    assert(!view.microActive && view.rowIndex == 0);
    [view playRow:3 throughFrame:3 oneShot:YES];
    for (int i = 0; i < 4; i++) [view nextFrame:nil];
    assert(view.rowIndex == 0 && view.frameIndex == 3);
    [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
    assert(view.rowIndex == 8);
    [view handleAgentEvent:@"Stop" tool:nil failed:NO];
    assert(view.rowIndex == 3 && view.frameIndex == 0 && view.frames.count == 4);
    [view resetAgentToIdle];

    // Reuse the test strip as two registered parts and three independent event clips.
    NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"idle.png"]];
    NSDictionary *entry = @{@"sha256": Digest(data), @"durationsMs": @[@100, @300]};
    for (NSString *name in @[@"layers", @"standby", @"resume", @"accent"]) {
        NSString *file = [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]];
        assert([data writeToFile:file options:NSDataWritingWithoutOverwriting error:NULL]);
    }
    config[@"behavior"] = @{@"motion": @"none", @"scan": @NO, @"track": @NO};
    config[@"clips"] = @{@"standby": entry, @"resume": entry, @"accent": entry};
    NSDictionary *spin = @{@"motion": @"spin", @"anchor": @[@0.5, @0.25], @"periodMs": @2000};
    NSDictionary *pulse = @{@"motion": @"pulse", @"anchor": @[@0.5, @0.5],
                            @"periodMs": @1200, @"minOpacity": @0.3};
    NSMutableDictionary *layers = [@{@"layout": @"parts-v1", @"sha256": Digest(data),
                                     @"parts": @[spin, pulse]} mutableCopy];
    config[@"idleLayers"] = layers;
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"machine" rowCount:9 spritePath:path];
    [view updateLayer];
    CALayer *root = view.idleLayers.root;
    assert(root.sublayers.count == 2 && !root.hidden && !view.spriteLayer.contents);
    assert(root.sublayers[0].anchorPoint.y == 0.75);
    CABasicAnimation *rotation = (id)[root.sublayers[0] animationForKey:@"partMotion"];
    CABasicAnimation *opacity = (id)[root.sublayers[1] animationForKey:@"partMotion"];
    assert([rotation.keyPath isEqual:@"transform.rotation.z"] && rotation.duration == 2);
    assert([opacity.keyPath isEqual:@"opacity"] && opacity.autoreverses);
    view.reduceMotion = YES;
    [view updateLayer];
    assert(!root.sublayers[0].animationKeys.count && !root.sublayers[1].animationKeys.count);
    view.reduceMotion = NO;
    [view startMicroBehavior];
    assert(view.pendingAction);
    [view noteActivity];
    assert(!view.pendingAction);
    [view startMicroBehavior];
    WaitForAction(view);
    assert([view.activeClip isEqual:@"stretch"] && !view.microActive);
    view.clipEnd = 1;
    view.lastActivityTime = CFAbsoluteTimeGetCurrent() - 181;
    [view nextFrame:nil];
    assert([view.activeClip isEqual:@"sleep"]);
    [view nextFrame:view.frameTimer];
    assert(view.frameTimer.fireDate.timeIntervalSinceNow > 10);
    [view noteActivity];
    assert([view.activeClip isEqual:@"wake"]);
    assert(view.frameTimer.fireDate.timeIntervalSinceNow < 1);
    [view handleAgentEvent:@"PreToolUse" tool:@"edit" failed:NO];
    assert(!view.activeClip && view.rowIndex == 7);
    [view resetAgentToIdle];

    NSDictionary *body = @{@"motion": @"static", @"anchor": @[@0.5, @0.5]};
    NSDictionary *band = @{@"body": @1, @"chest": @[@0.4,@0.64],
        @"followers": @[@{@"layer": @0, @"gain": @0.55, @"delayMs": @140}]};
    config[@"behavior"] = @{@"motion": @"layered", @"breathing": band};
    Save(config, sidecar);
    assert([[CCPetsPetEnhancement loadForSprite:path rowCount:9].motion isEqual:@"subtle"]);
    layers[@"parts"] = @[spin, body];
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"layered" rowCount:9 spritePath:path];
    [view updateLayer];
    [view startBreathAtTime:CACurrentMediaTime()];
    CALayer *subject = view.idleLayers.root.sublayers[1];
    CALayer *accessory = view.idleLayers.root.sublayers[0];
    CAKeyframeAnimation *lift = (id)[subject animationForKey:@"breath"];
    CAKeyframeAnimation *follow = (id)[accessory animationForKey:@"breath"];
    assert([lift.keyPath isEqual:@"bounds.size.height"] && [follow.keyPath isEqual:@"position.y"]);
    assert(subject.anchorPoint.y == 0 && subject.position.y == 0);
    assert(fabs(subject.contentsCenter.origin.y - 0.36) < 0.0001);
    assert(fabs(follow.beginTime - lift.beginTime - 0.14) < 0.0001);
    assert(fabs([follow.values[1] doubleValue] / [lift.values[1] doubleValue] - 0.55) < 0.0001);
    assert([accessory animationForKey:@"partMotion"]);
    [view bumpExertion];
    [view bumpExertion];
    assert([subject animationForKey:@"breath"].beginTime == lift.beginTime);
    view.reduceMotion = YES;
    [view updateBreathingAnimation];
    assert(![subject animationForKey:@"breath"] && ![accessory animationForKey:@"breath"]);
    view.reduceMotion = NO;
    // A closed-eye overlay on an open face follows the head and supersedes the old full-body blink.
    NSDictionary *eyelids = @{@"motion": @"blink", @"pose": @"closed", @"anchor": @[@0.5,@0.5]};
    layers[@"parts"] = @[body, eyelids];
    config[@"behavior"] = @{@"motion": @"layered", @"breathing": @{@"body": @0, @"chest": @[@0.5,@0.7]}};
    config[@"clips"] = @{@"blink": entry, @"accent": entry};
    assert([data writeToFile:[dir stringByAppendingPathComponent:@"blink.png"] atomically:YES]);
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"eyes" rowCount:9 spritePath:path];
    [view updateLayer];
    [view startBreathAtTime:CACurrentMediaTime()];
    CALayer *patch = view.idleLayers.root.sublayers[1];
    assert(!patch.opacity && !view.idleLayers.needsGazeDirection);
    assert(view.enhancement.clips[@"blink"] && ![view.enhancement.idleActions containsObject:@"blink"]);
    assert([view.enhancement.idleActions containsObject:@"stretch"]);
    // The harness has no NSWindow, so tick the layers directly to keep breathing active.
    for (int i = 0; i < 7; i++) [view.idleLayers tickLookingToward:CGPointMake(50, 30)];
    CAKeyframeAnimation *close = (id)[patch animationForKey:@"blink"];
    assert(close.duration == 0.19 && [close.values[2] isEqual:@1] && [close.values.lastObject isEqual:@0]);
    assert(![patch animationForKey:@"gazeX"] && [patch animationForKey:@"breath"]);
    [view.idleLayers setVisible:YES reduceMotion:YES lowPower:NO];
    for (int i = 0; i < 40; i++) [view.idleLayers tickLookingToward:CGPointMake(50, 30)];
    assert(!patch.animationKeys.count && !patch.opacity);
    layers[@"parts"] = @[spin, body];
    Save(config, sidecar);
    assert([[CCPetsPetEnhancement loadForSprite:path rowCount:9].idleActions containsObject:@"blink"]);
    config[@"clips"] = @{@"standby": entry, @"resume": entry, @"accent": entry};
    layers[@"parts"] = @[@{@"motion": @"spin", @"periodMs": @1}, pulse];
    Save(config, sidecar);
    [view applySheet:view.sheet petID:@"invalid-parts" rowCount:9 spritePath:path];
    assert(!view.idleLayers && !root.superlayer && view.enhancement.clips.count == 3);
    [config removeObjectsForKeys:@[@"behavior", @"idleLayers", @"clips", @"profile"]];
}

static void VerifyFurEdges(CCPetsPetEnhancement *pet) {
    assert(pet.darkFurEdges);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, 96, 96, 8, 384, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 0.6);
    CGContextFillRect(ctx, CGRectMake(8, 8, 80, 80));
    CGContextSetRGBFillColor(ctx, 0.15, 0.16, 0.18, 1);
    CGContextFillRect(ctx, CGRectMake(9, 9, 78, 78));
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillRect(ctx, CGRectMake(40, 40, 16, 16));
    unsigned char *rgba = CGBitmapContextGetData(ctx);
    const NSInteger edge = (48*96+8)*4, eye = (48*96+48)*4;
    unsigned char alpha = rgba[edge+3];
    assert(rgba[edge] > 140);
    id input = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
    id output = [pet displayFrame:input];
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 96, 96), (__bridge CGImageRef)output);
    assert(rgba[edge] < 80 && rgba[edge+3] == alpha);
    assert(rgba[eye] == 255 && rgba[eye+3] == 255 && rgba[3] == 0);
    CGContextRelease(ctx);
}

static void VerifyByteMochi(PetView *view, NSString *path) {
    NSImage *sheet = [[NSImage alloc] initWithContentsOfFile:path];
    assert(sheet && sheet.size.width == 3072 && sheet.size.height == 3744);
    [view applySheet:sheet petID:@"builtin:ByteMochi.webp" rowCount:9 spritePath:path];
    assert(view.enhancement.byteMochiActions && view.enhancement.clips.count == 7);
    assert([view.enhancement.parts isEqual:CCPetsLayerParts(@{@"layout": @"cat-v1"})]);
    assert(view.enhancement.idleActions.count == 5);
    assert(view.enhancement.clips[@"yawn"].weight == 4 && view.enhancement.clips[@"yawn"].cooldown == 30);
    VerifyFurEdges(view.enhancement);
    [view updateLayer];
    CALayer *layers = view.idleLayers.root;
    assert(layers.sublayers.count == 6 && !layers.hidden && !view.spriteLayer.contents);
    assert([layers.sublayers[0] animationForKey:@"sway"]);
    [view startBreathAtTime:CACurrentMediaTime()];
    CAKeyframeAnimation *breath = (id)[layers.sublayers[3] animationForKey:@"breath"];
    assert(breath.additive && ![view.spriteLayer animationForKey:@"breath"]);
    assert([breath.values[0] doubleValue] == 0 && [breath.values[4] doubleValue] == 0);
    assert([breath.values[1] doubleValue] > 0 && [breath.values[1] doubleValue] < 1.1);
    assert(breath.keyTimes[3].doubleValue - breath.keyTimes[2].doubleValue > breath.keyTimes[1].doubleValue);
    assert(![layers.sublayers[0] animationForKey:@"breath"]);
    assert([layers.sublayers[4] animationForKey:@"breath"].beginTime == breath.beginTime);
    assert([layers.sublayers[1] animationForKey:@"breath"].beginTime > breath.beginTime);
    assert(view.idleLayers.ticksUntilMotion == 3);
    [view.idleLayers skipQuietTicks:2];
    assert(view.idleLayers.needsGazeDirection);
    for (int i = 0; i < 5; i++) [view nextFrame:nil];
    assert([layers.sublayers[4] animationForKey:@"blink"]);
    assert([layers.sublayers[4] animationForKey:@"gazeX"] && [layers.sublayers[5] animationForKey:@"gazeY"]);
    assert([layers.sublayers[4] animationForKey:@"blink"].repeatCount ==
           [layers.sublayers[5] animationForKey:@"blink"].repeatCount);
    for (int i = 0; i < 5; i++) [view nextFrame:nil];
    assert([layers.sublayers[1] animationForKey:@"twitch"] || [layers.sublayers[2] animationForKey:@"twitch"]);
    for (NSInteger row = 1; row <= 8; row++) {
        [view playRow:row throughFrame:3 oneShot:NO];
        [view updateLayer];
        assert(layers.hidden && view.spriteLayer.contents);
    }
    [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
    assert(view.rowIndex == 8);
    [view handleAgentEvent:@"PreToolUse" tool:@"Edit" failed:NO];
    assert(view.rowIndex == 7 && view.frameTimer.timeInterval < PetFrameInterval);
    [view handleAgentEvent:@"PermissionRequest" tool:nil failed:NO];
    assert(view.rowIndex == 6);
    [view handleAgentEvent:@"Stop" tool:nil failed:NO];
    assert(view.oneShot && view.frameIndex == 4 && view.rowIndex == 3);
    for (int i = 0; i < 6; i++) [view nextFrame:nil];
    [view updateLayer];
    assert(!view.agentActive && !layers.hidden && view.frameTimer.timeInterval == PetFrameInterval);
    // Force each new gesture to be the only eligible one, then exhaust the pool.
    view.microBehaviorTable = @[];
    [view startMicroBehavior];
    assert(view.pendingAction);
    view.animationSuspended = YES;
    assert(!view.pendingAction);
    view.animationSuspended = NO;
    for (NSString *name in @[@"yawn", @"stretch", @"chin-rest", @"eye-rub", @"blush"]) {
        for (NSString *other in view.enhancement.idleActions) view.nextActionTimes[other] = @(DBL_MAX);
        [view.nextActionTimes removeObjectForKey:name];
        [view startMicroBehavior];
        WaitForAction(view);
        assert([view.activeClip isEqual:name] && !view.microActive);
        assert([view.gestureCache objectForKey:name] == view.activeClipFrames);
        CGImageRef first = (__bridge CGImageRef)view.activeClipFrames.firstObject;
        assert(CGImageGetWidth(first) >= 140 && CGImageGetWidth(first) < 384);
        assert(view.nextActionTimes[name].doubleValue == view.clipEnd + view.enhancement.clips[name].cooldown);
        [view updateLayer];
        assert(layers.hidden && [view.spriteLayer animationForKey:@"petClip"]);
        view.clipEnd = 1;
        [view nextFrame:nil];
        assert(!view.activeClip && !view.activeClipFrames);
        view.microCountdown = 0;
        [view startMicroBehavior];
        assert(!view.activeClip && !view.microActive && view.microCountdown > 0);
    }
    assert([view.gestureCache objectForKey:@"blush"]);
    [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
    assert(view.agentActive && view.rowIndex == 8);
    assert(![view.gestureCache objectForKey:@"blush"]);
    [view resetAgentToIdle];
    for (NSString *name in @[@"sleep", @"wake"]) {
        if ([name isEqual:@"sleep"]) [view.gestureCache setObject:@[] forKey:@"old"];
        assert([view playClip:name]);
        assert(![view.gestureCache objectForKey:@"old"]);
        CGImageRef frame = (__bridge CGImageRef)view.activeClipFrames.firstObject;
        assert(CGImageGetWidth(frame) >= 140 && CGImageGetWidth(frame) < 384);
        [view updateLayer];
        assert(layers.hidden && [view.spriteLayer animationForKey:@"petClip"]);
        if ([name isEqual:@"sleep"]) {
            CFTimeInterval start = [view.spriteLayer animationForKey:@"petClip"].beginTime;
            NSSize original = view.frame.size;
            [view setFrameSize:NSMakeSize(288, 300)];
            [view resizeLoopFrames];
            assert(CGImageGetWidth((__bridge CGImageRef)view.activeClipFrames.firstObject) >= 284);
            assert([view.spriteLayer animationForKey:@"petClip"].beginTime == start);
            [view setFrameSize:original];
        }
        [view startBreathAtTime:CACurrentMediaTime()];
        CAAnimation *sleepBreath = [view.spriteLayer animationForKey:@"breath"];
        if ([name isEqual:@"sleep"]) assert(sleepBreath.duration >= 5.1 && sleepBreath.duration <= 6.6);
        else assert(!sleepBreath);
    }
    [view playRow:1 throughFrame:7 oneShot:NO];
    assert(!view.activeClip);
    [view applySheet:sheet petID:@"fallback" rowCount:9 spritePath:nil];
    assert(!view.idleLayers && !layers.superlayer && view.frameTimer.timeInterval == PetFrameInterval);
    assert(!view.nextActionTimes.count);
    [view startBreathAtTime:CACurrentMediaTime()];
    CAKeyframeAnimation *subtle = (id)[view.spriteLayer animationForKey:@"breath"];
    assert([subtle.keyPath isEqual:@"transform.scale.y"] && !subtle.additive);
    assert([subtle.values[0] doubleValue] == 1 && [subtle.values[1] doubleValue] < 1.004);
}

// Simulate pressure at the two points where setContents: used to receive a
// borrowed frame: immediately on insert and just after a cache hit.
@interface EvictingFrameCache : NSCache
@property(nonatomic) NSUInteger insertions;
@property(nonatomic, weak) id lastInserted;
@property(nonatomic) BOOL discardOnInsert;
@end

@implementation EvictingFrameCache
- (void)setObject:(id)object forKey:(id)key cost:(NSUInteger)cost {
    self.insertions++;
    self.lastInserted = object;
    if (!self.discardOnInsert) [super setObject:object forKey:key cost:cost];
}
@end

@interface FrameLifetimeView : PetView
@property(nonatomic) BOOL purgeBeforeDisplay;
@end

@implementation FrameLifetimeView
- (void)updateBreathingAnimation {
    [super updateBreathingAnimation];
    if (!self.purgeBeforeDisplay) return;
    self.purgeBeforeDisplay = NO;
    [self purgeFrameCaches];
    EvictingFrameCache *cache = (id)self.cellCache;
    assert(cache.lastInserted);
}
@end

static void VerifyFrameLifetime(NSImage *sheet, NSString *path) {
    FrameLifetimeView *view = [[FrameLifetimeView alloc] initWithFrame:NSMakeRect(0,0,144,150)
        sheet:sheet rowCount:9 spritePath:path];
    EvictingFrameCache *cache = [EvictingFrameCache new];
    view.cellCache = cache;
    for (int i = 0; i < 12; i++) @autoreleasepool {
        [view resetAgentToIdle];
        [view updateLayer];
        assert(!view.spriteLayer.contents);
        cache.discardOnInsert = YES;
        [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
        view.purgeBeforeDisplay = YES;
        [view updateLayer];
        assert(view.rowIndex == 8 && view.spriteLayer.contents == cache.lastInserted);

        cache.discardOnInsert = NO;
        [view handleAgentEvent:@"PreToolUse" tool:@"Edit" failed:NO];
        view.frameIndex = i % 6;
        @autoreleasepool { [view updateLayer]; }
        view.spriteLayer.contents = nil;
        view.purgeBeforeDisplay = YES;
        [view updateLayer];
        assert(view.rowIndex == 7 && view.spriteLayer.contents == cache.lastInserted);
    }
    puts("PetView frame ownership during cache eviction passed");
}

// 即使 NSCache 每次插入都淘汰，工具开始/结束来回切换也只处理每格一次。
static void VerifyLoopReuse(NSImage *sheet, NSString *path) {
    PetView *view = [[PetView alloc] initWithFrame:NSMakeRect(0,0,144,150)
        sheet:sheet rowCount:9 spritePath:path];
    EvictingFrameCache *cache = [EvictingFrameCache new];
    cache.discardOnInsert = YES;
    cache.totalCostLimit = view.cellCache.totalCostLimit;
    view.cellCache = cache;
    NSMutableArray *first = [NSMutableArray array];
    for (int pass = 0; pass < 40; pass++) {
        for (NSString *event in @[@"PreToolUse", @"UserPromptSubmit"]) {
            [view handleAgentEvent:event tool:@"Edit" failed:NO];
            for (int frame = 0; frame < 6; frame++) @autoreleasepool {
                view.frameIndex = frame;
                [view updateLayer];
                NSUInteger index = (view.rowIndex == 7 ? 0 : 6) + frame;
                if (!pass) [first addObject:view.spriteLayer.contents];
                else assert(view.spriteLayer.contents == first[index]);
            }
            [view purgeTransientFrames];
        }
    }
    assert(cache.insertions == 12);
    [view purgeFrameCaches];
    [view updateLayer];
    assert(cache.insertions == 13 && view.spriteLayer.contents != first.lastObject);
    [view setAnimationSuspended:YES];
    [view setAnimationSuspended:NO];
    [view updateLayer];
    assert(cache.insertions == 14);
    [view resetAgentToIdle];
    [view updateLayer];
    [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
    [view updateLayer];
    assert(cache.insertions == 15);
    [view setFrameSize:NSMakeSize(284, 300)];
    [view updateLayer];
    assert(cache.insertions == 16);
    assert(CGImageGetWidth((__bridge CGImageRef)view.spriteLayer.contents) == 280);
    // 预算不够时当前行优先。上一行应在切回后重新生成。
    [view purgeFrameCaches];
    cache.totalCostLimit = 400 * 1024;
    for (NSString *event in @[@"UserPromptSubmit", @"PreToolUse", @"UserPromptSubmit"]) {
        [view handleAgentEvent:event tool:@"Edit" failed:NO];
        [view updateLayer];
    }
    assert(cache.insertions == 19);
    puts("480 work frames reused under forced eviction, release and size limits passed");
}

// A 3x 8x9 sheet used to fall just outside the frame store's pixel budget.
static void VerifyLargeFrameStore(NSString *directory) {
    NSString *path = [directory stringByAppendingPathComponent:@"large.png"];
    @autoreleasepool {
        NSBitmapImageRep *sheet = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:4608 pixelsHigh:5616 bitsPerSample:8 samplesPerPixel:1 hasAlpha:NO isPlanar:NO
            colorSpaceName:NSDeviceWhiteColorSpace bytesPerRow:0 bitsPerPixel:0];
        // 36 dpi makes the point dimensions exceed the limit even after the budget increase.
        sheet.size = NSMakeSize(sheet.pixelsWide * 2, sheet.pixelsHigh * 2);
        memset(sheet.bitmapData, 0, sheet.bytesPerRow * sheet.pixelsHigh);
        NSData *png = [sheet representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        assert([png writeToFile:path options:NSDataWritingWithoutOverwriting error:NULL]);
    }
    assert(PreparePetFrames(path, 9));
    NSImage *image = LoadPetPlaybackImage(path, NSMakeSize(280, 300), 9);
    assert(PetHasFrameStore(image));
    CGImageRef last = CopyPetFrame(image, 9, 8, 7);
    assert(last && CGImageGetWidth(last) == 576 && CGImageGetHeight(last) == 624);
    CGImageRelease(last);
}

// Verify native pixel parity and stable stationary regions after scaling and edge filtering.
static void VerifyFrameStore(NSString *path) {
    assert(PreparePetFrames(path, 9));
    NSImage *packed = LoadPetPlaybackImage(path, NSMakeSize(140,150), 9);
    assert(PetHasFrameStore(packed));
    NSImage *preview = CachedPetFirstFrame(packed, nil, 9);
    assert(preview.size.width == 384 && preview.size.height == 416);
    NSImage *diskPreview = CachedPetFirstFrame(nil, path, 9);
    assert(diskPreview && NSEqualSizes(preview.size, diskPreview.size));
    assert(!CachedPetFirstFrame(packed, nil, 11));
    assert(!CachedPetFirstFrame(nil, nil, 9));
    VerifyFrameLifetime(packed, path);
    VerifyLoopReuse(packed, path);
    assert(!CopyPetFrame(packed, 11, 0, 0) && !CopyPetFrame(packed, 9, -1, 0));
    assert(!CopyPetFrame(packed, 9, 0, 8) && !CopyPetFrame(packed, 9, 9, 0));
    NSImage *original = [[NSImage alloc] initWithContentsOfFile:path];
    PetView *reference = [[PetView alloc] initWithFrame:NSMakeRect(0,0,144,150)
        sheet:original rowCount:9 spritePath:path];
    PetView *view = [[PetView alloc] initWithFrame:reference.frame sheet:packed rowCount:9 spritePath:path];
    for (int zoom = 0; zoom <= 2; zoom++) {
        reference.frame = view.frame = zoom ? NSMakeRect(0,0,140*zoom+4,150*zoom) : NSMakeRect(0,0,388,416);
        NSData *first = nil;
        for (int i = 0; i < 6; i++) @autoreleasepool {
            reference.rowIndex = view.rowIndex = 7;
            reference.frameIndex = view.frameIndex = i;
            [reference updateLayer];
            [view updateLayer];
            CGImageRef a = (__bridge CGImageRef)reference.spriteLayer.contents;
            CGImageRef b = (__bridge CGImageRef)view.spriteLayer.contents;
            assert(a && b && CGImageGetWidth(a) == CGImageGetWidth(b) && CGImageGetHeight(a) == CGImageGetHeight(b));
            NSData *left = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(a)));
            NSData *right = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(b)));
            assert(left.length && left.length == right.length);
            if (!zoom) assert([left isEqual:right]);
            else {
                // Cropping from the whole sheet used fractional sampling phases. In the
                // new path the head and feet must stay registered while the paws move.
                if (!first) first = right;
                NSUInteger stride = CGImageGetBytesPerRow(b);
                NSUInteger top = stride * CGImageGetHeight(b) / 2;
                NSUInteger bottom = stride * (CGImageGetHeight(b) / 10);
                assert(!memcmp(first.bytes, right.bytes, top));
                assert(!memcmp((const uint8_t *)first.bytes + first.length - bottom,
                               (const uint8_t *)right.bytes + right.length - bottom, bottom));
            }
        }
    }
    [view setAnimationSuspended:YES];
    assert(![view.cellCache objectForKey:@61]);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc == 3);
        NSString *directory = @(argv[2]);
        NSString *path = [directory stringByAppendingPathComponent:@"spritesheet.webp"];
        NSString *sidecar = [directory stringByAppendingPathComponent:@"cc-pet.json"];
        NSData *data = [NSData dataWithContentsOfFile:@(argv[1])];
        assert([data writeToFile:path options:NSDataWritingWithoutOverwriting error:NULL]);
        assert(![CCPetsPetEnhancement loadForSprite:path rowCount:9]);
        NSMutableDictionary *config = [@{@"version": @1, @"rows": @9, @"sha256": Digest(data),
            @"sampling": @"smooth", @"blink": @{@"closed": @2, @"open": @1}} mutableCopy];
        Save(config, sidecar);
        assert(![CCPetsPetEnhancement loadForSprite:path rowCount:11]);

        NSImage *sheet = [[NSImage alloc] initWithContentsOfFile:path];
        assert(sheet);
        PetView *view = [[PetView alloc] initWithFrame:NSMakeRect(0, 0, 144, 150)
            sheet:sheet rowCount:9 spritePath:path];
        assert(view.enhancement.smooth);
        assert([view.spriteLayer.magnificationFilter isEqual:kCAFilterLinear]);
        NSInteger lastBlink = 0;
        for (NSInteger cycle = 1; cycle <= 40; cycle++) {
            for (NSInteger frame = 0; frame < 6; frame++) {
                if (frame == 2) {
                    if (view.frameIndex == 2) {
                        assert(cycle - lastBlink >= 2 && cycle - lastBlink <= 5);
                        lastBlink = cycle;
                    } else {
                        assert(view.frameIndex == 1 && cycle - lastBlink < 5);
                    }
                } else assert(view.frameIndex == frame);
                [view nextFrame:nil];
            }
        }
        [view playRow:4 throughFrame:4 oneShot:YES];
        for (NSInteger i = 0; i < 5; i++) {
            assert(view.rowIndex == 4 && view.frameIndex == i);
            [view nextFrame:nil];
        }
        assert(view.rowIndex == 0 && !view.oneShot);
        [view applySheet:sheet petID:@"original" rowCount:9 spritePath:nil];
        assert(!view.enhancement && [view.spriteLayer.minificationFilter isEqual:kCAFilterNearest]);
        for (NSInteger i = 0; i < 12; i++) {
            assert(view.frameIndex == i % 6);
            [view nextFrame:nil];
        }

        for (id bad in @[@{}, @42, @{@"closed": @6, @"open": @1},
                         @{@"closed": @YES, @"open": @2}, @{@"closed": @2, @"open": @2},
                         @{@"closed": @0.5, @"open": @2}]) {
            config[@"blink"] = bad;
            Save(config, sidecar);
            assert(![CCPetsPetEnhancement loadForSprite:path rowCount:9]);
        }
        config[@"blink"] = @{@"closed": @0, @"open": @3};
        Save(config, sidecar);
        [view applySheet:sheet petID:@"enhanced" rowCount:9 spritePath:path];
        assert(view.frameIndex == 3);
        [config removeObjectForKey:@"blink"];
        Save(config, sidecar);
        assert([CCPetsPetEnhancement loadForSprite:path rowCount:9].smooth);
        VerifyClips(view, path, config);
        VerifyObject(view, path, config);
        config[@"sha256"] = @"mismatch";
        Save(config, sidecar);
        assert(![CCPetsPetEnhancement loadForSprite:path rowCount:9]);
        assert([@"{" writeToFile:sidecar atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(![CCPetsPetEnhancement loadForSprite:path rowCount:9]);
        VerifyByteMochi(view, @(argv[1]));
        VerifyFrameStore(@(argv[1]));
        VerifyLargeFrameStore(directory);
        puts("PetView enhanced idle, action, switch, fallback and built-in ByteMochi checks passed");
    }
    return 0;
}
