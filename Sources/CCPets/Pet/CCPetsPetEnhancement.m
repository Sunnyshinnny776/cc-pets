#import "CCPetsPetEnhancement.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>

static BOOL NumberInRange(id value, double low, double high) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
        [value doubleValue] >= low && [value doubleValue] <= high;
}

static BOOL IntegerInRange(id value, NSInteger low, NSInteger high) {
    return NumberInRange(value, low, high) && [value doubleValue] == [value integerValue];
}

// 胸腹区按原图自上而下标定。仅允许固定的主体层，避免与旋转或摆动争用锚点。
static BOOL ValidBreathing(NSDictionary *spec, NSArray *parts, NSUInteger count) {
    if (!count || ![spec isKindOfClass:NSDictionary.class] ||
        !IntegerInRange(spec[@"body"], 0, count-1)) return NO;
    NSUInteger body = [spec[@"body"] unsignedIntegerValue];
    if (parts ? ![parts[body][@"motion"] isEqual:@"static"] : body != 3) return NO;
    NSArray *band = spec[@"chest"];
    if (![band isKindOfClass:NSArray.class] || band.count != 2 ||
        !NumberInRange(band[0], 0.05, 0.85) || !NumberInRange(band[1], 0.15, 0.95) ||
        [band[1] doubleValue] - [band[0] doubleValue] < 0.1 - 1e-9) return NO;
    NSArray *followers = spec[@"followers"] ?: @[];
    if (![followers isKindOfClass:NSArray.class] || followers.count >= count) return NO;
    NSMutableIndexSet *seen = [NSMutableIndexSet indexSetWithIndex:body];
    for (NSDictionary *entry in followers) {
        if (![entry isKindOfClass:NSDictionary.class] ||
            !IntegerInRange(entry[@"layer"], 0, count-1) ||
            !NumberInRange(entry[@"gain"], 0, 1) ||
            !IntegerInRange(entry[@"delayMs"], 0, 350)) return NO;
        NSUInteger layer = [entry[@"layer"] unsignedIntegerValue];
        if ([seen containsIndex:layer]) return NO;
        [seen addIndex:layer];
    }
    return YES;
}

// 只接受单个小写文件名。动画条带不能引用主图、图层或父目录。
static BOOL ValidActionName(NSString *name) {
    if (!name.length || name.length > 32 || [name hasPrefix:@"row-"] ||
        [@[@"layers", @"spritesheet", @"preview", @"sizes"] containsObject:name]) return NO;
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar ch = [name characterAtIndex:i];
        if (ch >= 'a' && ch <= 'z') continue;
        if (!i || (ch != '-' && (ch < '0' || ch > '9'))) return NO;
    }
    return YES;
}

static BOOL ValidParts(NSArray *parts) {
    if (![parts isKindOfClass:NSArray.class] || !parts.count || parts.count > 8) return NO;
    for (NSDictionary *part in parts) {
        if (![part isKindOfClass:NSDictionary.class]) return NO;
        NSArray *anchor = part[@"anchor"];
        if (![anchor isKindOfClass:NSArray.class] || anchor.count != 2 ||
            !NumberInRange(anchor[0], 0, 1) || !NumberInRange(anchor[1], 0, 1)) return NO;
        NSString *motion = part[@"motion"];
        if ([motion isEqual:@"static"]) continue;
        if (![@[@"spin", @"sway", @"pulse"] containsObject:motion] ||
            !IntegerInRange(part[@"periodMs"], 400, 60000)) return NO;
        if ([motion isEqual:@"sway"] && !NumberInRange(part[@"degrees"], 1, 45)) return NO;
        if ([motion isEqual:@"pulse"] && !NumberInRange(part[@"minOpacity"], 0, 1)) return NO;
    }
    return YES;
}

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
static id DarkFurFrame(id image) {
    CGImageRef source = (__bridge CGImageRef)image;
    NSInteger w = CGImageGetWidth(source), h = CGImageGetHeight(source);
    if (w < 24 || h < 24 || w > 12000000 / h) return image;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w*4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return image;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), source);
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
    if (!IntegerInRange(weight, 1, 100) || !IntegerInRange(cooldown, 0, 3600)) return nil;
    NSArray *times = entry[@"durationsMs"];
    if (![times isKindOfClass:NSArray.class] || !times.count || times.count > 24) return nil;
    double total = 0;
    for (NSNumber *ms in times) {
        if (!IntegerInRange(ms, 40, 5000)) return nil;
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
    return [CCPetsClip framesFromData:_encoded count:_keyTimes.count filterCount:_darkFur ? _keyTimes.count : 0];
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
    BOOL valid = CGImageSourceGetStatus(source) == kCGImageStatusComplete &&
        CGImageSourceGetCount(source) == 1 && CGImageSourceGetType(source) &&
        CFEqual(CGImageSourceGetType(source), CFSTR("public.png")) &&
        [info[(id)kCGImagePropertyDepth] integerValue] <= 8 &&
        [info[(id)kCGImagePropertyHasAlpha] boolValue] &&
        w && h && w % count == 0 && w <= *remaining / h &&
        fabs((double)w / count / h * 13 / 12 - 1) <= 0.02;
    CFRelease(source);
    if (!valid) return nil;
    *remaining -= w * h;
    return data;
}
+ (NSArray *)framesAtPath:(NSString *)path digest:(id)digest count:(NSUInteger)count
                  budget:(NSUInteger *)remaining filterCount:(NSUInteger)filterCount {
    NSData *encoded = [self verifiedStrip:path digest:digest count:count budget:remaining];
    return [self framesFromData:encoded count:count filterCount:filterCount];
}
+ (NSArray *)framesFromData:(NSData *)data count:(NSUInteger)count filterCount:(NSUInteger)filterCount {
    if (!data) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    CGImageRef strip = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!strip) return nil;
    NSMutableArray *frames = [NSMutableArray array];
    NSUInteger width = CGImageGetWidth(strip) / count, h = CGImageGetHeight(strip);
    for (NSUInteger i = 0; i < count; i++) {
        CGRect rect = CGRectMake(frames.count * width, 0, width, h);
        id frame = CFBridgingRelease(CGImageCreateWithImageInRect(strip, rect));
        if (!frame) break;
        [frames addObject:i < filterCount ? DarkFurFrame(frame) : frame];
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
        !IntegerInRange(config[@"version"], 1, 1) ||
        !IntegerInRange(config[@"rows"], rows, rows) ||
        ![@[@"pixel", @"smooth"] containsObject:config[@"sampling"]] ||
        ![config[@"sha256"] isKindOfClass:NSString.class]) return nil;
    NSDictionary *blink = config[@"blink"];
    if (blink && (![blink isKindOfClass:NSDictionary.class] ||
        !IntegerInRange(blink[@"closed"], 0, 5) || !IntegerInRange(blink[@"open"], 0, 5) ||
        [blink[@"closed"] isEqual:blink[@"open"]])) return nil;

    NSData *sheet = ReadFile(path, 64 * 1024 * 1024);
    if (!MatchesDigest(sheet, config[@"sha256"])) return nil;

    CCPetsPetEnhancement *result = [self new];
    result->_intervalScale = 1.0;
    NSDictionary *behavior = config[@"behavior"];
    if ([behavior isKindOfClass:NSDictionary.class]) {
        if (NumberInRange(behavior[@"intervalScale"], 0.5, 3))
            result->_intervalScale = [behavior[@"intervalScale"] doubleValue];
        if ([@[@"none", @"hover", @"breathe", @"subtle", @"layered"] containsObject:behavior[@"motion"]])
            result->_motion = behavior[@"motion"];
        if (IntegerInRange(behavior[@"idleFrame"], 0, 5))
            result->_fixedIdleFrame = behavior[@"idleFrame"];
        result->_disableScan = behavior[@"scan"] == (__bridge id)kCFBooleanFalse;
        result->_disableTracking = behavior[@"track"] == (__bridge id)kCFBooleanFalse;
        result->_disableEmotes = behavior[@"emotes"] == (__bridge id)kCFBooleanFalse;
        result->_rigid = behavior[@"rigid"] == (__bridge id)kCFBooleanTrue;
    }
    result->_smooth = [config[@"sampling"] isEqual:@"smooth"];
    result->_darkFurEdges = [config[@"edgeTreatment"] isEqual:@"dark-fur"];
    result->_byteMochiActions = [config[@"profile"] isEqual:@"byte-mochi-v1"];
    result->_workActions = result.byteMochiActions || [config[@"profile"] isEqual:@"work-v1"];
    result->_closedFrame = blink ? [blink[@"closed"] integerValue] : -1;
    result->_openFrame = [blink[@"open"] integerValue];
    result->_cyclesUntilBlink = 2 + arc4random_uniform(4);
    NSUInteger remaining = 12000000;
    NSDictionary *layers = config[@"idleLayers"];
    if ([layers isKindOfClass:NSDictionary.class] && [layers[@"layout"] isEqual:@"parts-v1"] &&
        ValidParts(layers[@"parts"])) {
        NSString *file = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"layers.png"];
        result->_idleLayers = [CCPetsClip framesAtPath:file digest:layers[@"sha256"] count:[layers[@"parts"] count]
            budget:&remaining filterCount:0];
        if (result->_idleLayers) result->_parts = layers[@"parts"];
    } else if ([layers isKindOfClass:NSDictionary.class] && [layers[@"layout"] isEqual:@"cat-v1"]) {
        NSString *file = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"layers.png"];
        // 第 5、6 格是叠在脸上的眼睛补片，不是外轮廓。
        result->_idleLayers = [CCPetsClip framesAtPath:file digest:layers[@"sha256"] count:6
            budget:&remaining filterCount:result.darkFurEdges ? 4 : 0];
    }
    if ([result.motion isEqual:@"layered"]) {
        if (ValidBreathing(behavior[@"breathing"], result.parts, result.idleLayers.count))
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
            if (ValidActionName(key) && ![aliases.allValues containsObject:key] &&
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
        result->_clips = clips;
        result->_idleActions = actions;
    }
    return result;
}

- (id)displayFrame:(id)frame {
    return self.darkFurEdges ? DarkFurFrame(frame) : frame;
}

- (NSInteger)nextIdleFrame:(NSInteger)frame {
    if (_fixedIdleFrame) return _fixedIdleFrame.integerValue;
    if (frame != _closedFrame) return frame;
    if (--_cyclesUntilBlink > 0) return _openFrame;
    _cyclesUntilBlink = 2 + arc4random_uniform(4);
    return frame;
}
@end
