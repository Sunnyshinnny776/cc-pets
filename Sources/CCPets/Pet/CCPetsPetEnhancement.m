#import "CCPetsPetEnhancement.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>

#import "CCPetsPetValidation.h"

// Only hash sheets that actually have a sidecar. Bound reads on the main thread.
static NSData *ReadFile(NSString *path, NSUInteger limit) {
    NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if (![info.fileType isEqual:NSFileTypeRegular] || !info.fileSize || info.fileSize > limit) return nil;
    return [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
}

static BOOL MatchesDigest(NSData *data, id expected) {
    if (!data || ![expected isKindOfClass:NSString.class]) return NO;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hash = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof digest; i++) [hash appendFormat:@"%02x", digest[i]];
    return [hash isEqual:expected];
}

// 白色轮廓光有时已经完全不透明。按到透明边界的距离取内侧毛色，
// 只替换偏亮的中性色，不侵蚀轮廓，不改变 alpha。每个缓存格只做一次。
static id RenderFrame(id image, BOOL darkFur, CGSize targetSize) {
    CGImageRef source = (__bridge CGImageRef)image;
    NSInteger w = CGImageGetWidth(source), h = CGImageGetHeight(source);
    if (targetSize.width > 0 && targetSize.height > 0) {
        double scale = MIN(1, MAX(targetSize.width / w, targetSize.height / h));
        w = ceil(w * scale);
        h = ceil(h * scale);
    }
    if (!darkFur && w == (NSInteger)CGImageGetWidth(source) && h == (NSInteger)CGImageGetHeight(source))
        return image;
    if (w < 24 || h < 24 || w > CCPetsStripPixelLimit / h) return image;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w*4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return image;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), source);
    if (!darkFur) {
        id result = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
        CGContextRelease(ctx);
        return result ?: image;
    }
    uint8_t *pixels = CGBitmapContextGetData(ctx);
    NSInteger radius = MAX(2, MIN(24, lround(h * 0.018)));
    uint8_t *depth = malloc(w*h);
    if (!depth) { CGContextRelease(ctx); return image; }
    // 两次扫描求距透明像素的距离。内侧采样点超出处理带，扫描顺序不影响结果。
    for (NSInteger i = 0; i < w*h; i++) {
        int d = pixels[4*i+3] < 112 ? 0 : 2*radius;
        if (d && i >= w) d = MIN(d, depth[i-w]+1);
        if (d && i % w) d = MIN(d, depth[i-1]+1);
        depth[i] = d;
    }
    for (NSInteger i = w*h-1; i >= 0; i--) {
        int d = depth[i];
        if (d && i+w < w*h) d = MIN(d, depth[i+w]+1);
        if (d && (i+1) % w) d = MIN(d, depth[i+1]+1);
        depth[i] = d;
    }
    for (NSInteger i = 0; i < w*h; i++) {
        uint8_t *p = pixels+4*i;
        if (!p[3] || depth[i] >= radius || p[0]*4 < p[3] || p[0] > p[2]+12) continue;
        NSInteger x = i%w, y = i/w;
        int best = 0;
        const uint8_t *inside = NULL;
        for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
            NSInteger xx = x + dx*radius, yy = y + dy*radius;
            if (xx < 0 || xx >= w || yy < 0 || yy >= h) continue;
            NSInteger j = yy*w+xx;
            if (depth[j] < radius || depth[j] <= best) continue;
            best = depth[j];
            inside = pixels+4*j;
        }
        // 尖端可能找不到足够深的样本。用低饱和深灰保留细毛，避免白点。
        static const uint8_t charcoal[] = {58, 60, 72, 255};
        if (!inside) inside = charcoal;
        if (inside[0] > 132) continue;
        float ratio = (float)p[3] / inside[3];
        if (p[0] <= inside[0]*ratio) continue;
        float t = (float)depth[i]/radius;
        float mix = 0.98f * (1 - t*t);
        for (int k = 0; k < 3; k++) {
            // 只压低亮度，蓝色滚边不能向相邻深色区域扩张。
            float target = MIN(p[k], inside[k]*ratio);
            p[k] = (uint8_t)lroundf(p[k] + mix*(target - p[k]));
        }
    }
    free(depth);
    id result = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
    CGContextRelease(ctx);
    return result ?: image;
}

@implementation CCPetsClip {
    NSData *_encoded;
    BOOL _darkFur;
}
+ (instancetype)load:(NSDictionary *)entry path:(NSString *)path budget:(NSUInteger *)remaining
            darkFur:(BOOL)darkFur {
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    NSNumber *weight = entry[@"weight"] ?: @1;
    NSNumber *cooldown = entry[@"cooldownSeconds"] ?: @0;
    if (!CCPetsIntegerInRange(weight, 1, 100) || !CCPetsIntegerInRange(cooldown, 0, 3600)) return nil;
    NSArray *times = entry[@"durationsMs"];
    if (![times isKindOfClass:NSArray.class] || !times.count || times.count > 24) return nil;
    double total = 0;
    for (NSNumber *ms in times) {
        if (!CCPetsIntegerInRange(ms, 40, 5000)) return nil;
        total += ms.doubleValue;
    }
    NSData *encoded = [self verifiedStrip:path digest:entry[@"sha256"] count:times.count budget:remaining];
    if (!encoded) return nil;
    NSMutableArray *starts = [NSMutableArray array];
    double elapsed = 0;
    for (NSNumber *ms in times) {
        [starts addObject:@(elapsed / total)];
        elapsed += ms.doubleValue;
    }
    CCPetsClip *clip = [self new];
    clip->_encoded = encoded;
    clip->_darkFur = darkFur;
    clip->_keyTimes = starts;
    clip->_duration = total / 1000;
    clip->_weight = weight.unsignedIntegerValue;
    clip->_cooldown = cooldown.doubleValue;
    return clip;
}
- (NSArray *)decodeFrames {
    return [self decodeFramesForSize:CGSizeZero];
}
- (NSArray *)decodeFramesForSize:(CGSize)pixels {
    return [CCPetsClip framesFromData:_encoded count:_keyTimes.count darkFur:_darkFur pixels:pixels];
}
+ (NSData *)verifiedStrip:(NSString *)path digest:(id)digest count:(NSUInteger)count
                   budget:(NSUInteger *)remaining {
    NSData *data = ReadFile(path, 8 * 1024 * 1024);
    if (!MatchesDigest(data, digest)) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger w = [info[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h = [info[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    // Validate all assets at selection time, but defer full RGBA decoding and edge work.
    NSUInteger limit = MIN(*remaining, CCPetsStripPixelLimit);
    if (h && w > limit / h)
        NSLog(@"Skipping %@ (%lu x %lu): pixel limit %lu, package pixels remaining %lu",
              path.lastPathComponent, (unsigned long)w, (unsigned long)h, (unsigned long)limit,
              (unsigned long)*remaining);
    BOOL valid = CGImageSourceGetStatus(source) == kCGImageStatusComplete &&
        CGImageSourceGetCount(source) == 1 && CGImageSourceGetType(source) &&
        CFEqual(CGImageSourceGetType(source), CFSTR("public.png")) &&
        [info[(id)kCGImagePropertyDepth] integerValue] <= 8 &&
        [info[(id)kCGImagePropertyHasAlpha] boolValue] &&
        w && h && w % count == 0 && w <= limit / h &&
        fabs((double)w / count / h * 13 / 12 - 1) <= 0.02;
    CFRelease(source);
    if (!valid) return nil;
    *remaining -= w * h;
    return data;
}
+ (NSArray *)framesAtPath:(NSString *)path digest:(id)digest count:(NSUInteger)count
                  budget:(NSUInteger *)remaining {
    NSData *encoded = [self verifiedStrip:path digest:digest count:count budget:remaining];
    return [self framesFromData:encoded count:count darkFur:NO pixels:CGSizeZero];
}
+ (NSArray *)framesFromData:(NSData *)data count:(NSUInteger)count darkFur:(BOOL)darkFur pixels:(CGSize)pixels {
    if (!data) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    CGImageRef strip = CGImageSourceCreateImageAtIndex(source, 0,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately: @YES});
    CFRelease(source);
    if (!strip) return nil;
    NSMutableArray *frames = [NSMutableArray array];
    NSUInteger width = CGImageGetWidth(strip) / count, h = CGImageGetHeight(strip);
    for (NSUInteger i = 0; i < count; i++) {
        CGRect rect = CGRectMake(frames.count * width, 0, width, h);
        id frame = CFBridgingRelease(CGImageCreateWithImageInRect(strip, rect));
        if (!frame) break;
        [frames addObject:RenderFrame(frame, darkFur, pixels)];
    }
    CGImageRelease(strip);
    if (frames.count != count) return nil;
    return frames;
}
@end

@implementation CCPetsPetEnhancement {
    NSInteger _closedFrame;
    NSInteger _openFrame;
    NSUInteger _cyclesUntilBlink;
}

+ (instancetype)loadForSprite:(NSString *)path rowCount:(NSInteger)rows {
    if (!path.length || (rows != 9 && rows != 11)) return nil;
    NSString *sidecar = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"cc-pet.json"];
    NSData *data = ReadFile(sidecar, 16384);
    if (!data) return nil;
    id config = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![config isKindOfClass:NSDictionary.class] ||
        !CCPetsIntegerInRange(config[@"version"], 1, 1) ||
        !CCPetsIntegerInRange(config[@"rows"], rows, rows) ||
        ![@[@"pixel", @"smooth"] containsObject:config[@"sampling"]] ||
        ![config[@"sha256"] isKindOfClass:NSString.class]) return nil;
    NSDictionary *blink = config[@"blink"];
    if (blink && (![blink isKindOfClass:NSDictionary.class] ||
        !CCPetsIntegerInRange(blink[@"closed"], 0, 5) || !CCPetsIntegerInRange(blink[@"open"], 0, 5) ||
        [blink[@"closed"] isEqual:blink[@"open"]])) return nil;

    NSData *sheet = ReadFile(path, 64 * 1024 * 1024);
    if (!MatchesDigest(sheet, config[@"sha256"])) return nil;

    CCPetsPetEnhancement *result = [self new];
    result->_intervalScale = 1.0;
    NSDictionary *behavior = config[@"behavior"];
    if ([behavior isKindOfClass:NSDictionary.class]) {
        if (CCPetsNumberInRange(behavior[@"intervalScale"], 0.5, 3))
            result->_intervalScale = [behavior[@"intervalScale"] doubleValue];
        if ([@[@"none", @"hover", @"breathe", @"subtle", @"layered"] containsObject:behavior[@"motion"]])
            result->_motion = behavior[@"motion"];
        if (CCPetsIntegerInRange(behavior[@"idleFrame"], 0, 5))
            result->_fixedIdleFrame = behavior[@"idleFrame"];
        result->_disableScan = [CCPetsBehaviorFlag(behavior[@"scan"]) isEqual:@NO];
        result->_disableTracking = [CCPetsBehaviorFlag(behavior[@"track"]) isEqual:@NO];
        result->_disableEmotes = [CCPetsBehaviorFlag(behavior[@"emotes"]) isEqual:@NO];
        result->_rigid = [CCPetsBehaviorFlag(behavior[@"rigid"]) boolValue];
    }
    result->_smooth = [config[@"sampling"] isEqual:@"smooth"];
    result->_darkFurEdges = [config[@"edgeTreatment"] isEqual:@"dark-fur"];
    result->_byteMochiActions = [config[@"profile"] isEqual:@"byte-mochi-v1"];
    result->_workActions = result.byteMochiActions || [config[@"profile"] isEqual:@"work-v1"];
    result->_closedFrame = blink ? [blink[@"closed"] integerValue] : -1;
    result->_openFrame = [blink[@"open"] integerValue];
    result->_cyclesUntilBlink = 2 + arc4random_uniform(4);
    NSUInteger remaining = CCPetsExtensionPixelBudget;
    NSDictionary *layers = config[@"idleLayers"];
    NSArray *parts = CCPetsLayerParts(layers);
    if (parts) {
        NSString *file = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"layers.png"];
        NSArray *frames = [CCPetsClip framesAtPath:file digest:layers[@"sha256"] count:parts.count
            budget:&remaining];
        if (frames) {
            result->_parts = parts;
            if (result.darkFurEdges) {
                NSMutableArray *filtered = frames.mutableCopy;
                for (NSUInteger i = 0; i < parts.count; i++)
                    if (![parts[i][@"motion"] isEqual:@"blink"]) filtered[i] = RenderFrame(frames[i], YES, CGSizeZero);
                frames = filtered;
            }
            result->_idleLayers = frames;
        }
    }
    if ([result.motion isEqual:@"layered"]) {
        if (CCPetsValidBreathing(behavior[@"breathing"], result.parts, result.idleLayers.count))
            result->_breathing = behavior[@"breathing"];
        else result->_motion = @"subtle";
    }
    if ([config[@"clips"] isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *clips = [NSMutableDictionary dictionary];
        // 先载入基础状态。旧包中的 accent 和 stretch 始终指同一个动作。
        NSDictionary *aliases = @{@"sleep": @"standby", @"wake": @"resume", @"stretch": @"accent"};
        NSMutableArray *names = [@[@"idle", @"sleep", @"wake", @"stretch"] mutableCopy];
        NSDictionary *entries = config[@"clips"];
        for (NSString *key in [entries.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            if (CCPetsValidActionName(key) && ![aliases.allValues containsObject:key] &&
                ![names containsObject:key]) [names addObject:key];
        }
        NSMutableArray *actions = [NSMutableArray array];
        for (NSString *name in names) {
            if ([name isEqual:@"wake"] && !clips[@"sleep"]) continue;
            NSString *alias = aliases[name];
            NSString *key = alias && config[@"clips"][alias] ? alias : name;
            NSString *file = [key stringByAppendingPathExtension:@"png"];
            NSString *clipPath = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:file];
            CCPetsClip *clip = [CCPetsClip load:config[@"clips"][key] path:clipPath budget:&remaining
                darkFur:result.darkFurEdges];
            if (!clip) continue;
            clips[name] = clip;
            if (![@[@"idle", @"sleep", @"wake"] containsObject:name]) [actions addObject:name];
        }
        // Keep the original clip on disk for older clients, but don't interrupt layered blinking.
        for (NSDictionary *part in result.parts)
            if ([part[@"motion"] isEqual:@"blink"]) [actions removeObject:@"blink"];
        result->_clips = clips;
        result->_idleActions = actions;
    }
    return result;
}

- (id)displayFrame:(id)frame {
    return self.darkFurEdges ? RenderFrame(frame, YES, CGSizeZero) : frame;
}

- (NSInteger)nextIdleFrame:(NSInteger)frame {
    if (_fixedIdleFrame) return _fixedIdleFrame.integerValue;
    if (frame != _closedFrame) return frame;
    if (--_cyclesUntilBlink > 0) return _openFrame;
    _cyclesUntilBlink = 2 + arc4random_uniform(4);
    return frame;
}
@end
