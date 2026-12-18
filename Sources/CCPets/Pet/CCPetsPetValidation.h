#import <Foundation/Foundation.h>

// Shared validation for the desktop renderer and the native Studio command.
// Gesture strips are decoded on demand. Keep the peak size of any one strip
// (including the resident idle atlas) within the original package limit.
enum {
    CCPetsLegacyPixelBudget = 12000000,
    CCPetsStripPixelLimit = CCPetsLegacyPixelBudget,
    CCPetsExtensionPixelBudget = 24000000
};

static inline BOOL CCPetsNumberInRange(id value, double low, double high) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
        [value doubleValue] >= low && [value doubleValue] <= high;
}

static inline BOOL CCPetsIntegerInRange(id value, NSInteger low, NSInteger high) {
    return CCPetsNumberInRange(value, low, high) && [value doubleValue] == [value integerValue];
}

// Early Studio builds boxed negated flags as JSON numbers. Do not coerce
// strings, null or arbitrary nonzero numbers into behavior overrides.
static inline NSNumber *CCPetsBehaviorFlag(id value) {
    if (value == (__bridge id)kCFBooleanTrue || value == (__bridge id)kCFBooleanFalse) return value;
    if (CCPetsIntegerInRange(value, 0, 1)) return [value integerValue] ? @YES : @NO;
    return nil;
}

// 胸腹区按原图自上而下标定。仅允许固定的主体层，避免与旋转或摆动争用锚点。
static inline BOOL CCPetsValidBreathing(NSDictionary *spec, NSArray *parts, NSUInteger count) {
    if (!count || ![spec isKindOfClass:NSDictionary.class] ||
        !CCPetsIntegerInRange(spec[@"body"], 0, count-1)) return NO;
    NSUInteger body = [spec[@"body"] unsignedIntegerValue];
    if (parts ? ![parts[body][@"motion"] isEqual:@"static"] : body != 3) return NO;
    NSArray *band = spec[@"chest"];
    if (![band isKindOfClass:NSArray.class] || band.count != 2 ||
        !CCPetsNumberInRange(band[0], 0.05, 0.85) || !CCPetsNumberInRange(band[1], 0.15, 0.95) ||
        [band[1] doubleValue] - [band[0] doubleValue] < 0.1 - 1e-9) return NO;
    NSArray *followers = spec[@"followers"] ?: @[];
    if (![followers isKindOfClass:NSArray.class] || followers.count >= count) return NO;
    NSMutableIndexSet *seen = [NSMutableIndexSet indexSetWithIndex:body];
    for (NSDictionary *entry in followers) {
        if (![entry isKindOfClass:NSDictionary.class] ||
            !CCPetsIntegerInRange(entry[@"layer"], 0, count-1) ||
            !CCPetsNumberInRange(entry[@"gain"], 0, 1) ||
            !CCPetsIntegerInRange(entry[@"delayMs"], 0, 350)) return NO;
        NSUInteger layer = [entry[@"layer"] unsignedIntegerValue];
        if ([seen containsIndex:layer]) return NO;
        [seen addIndex:layer];
    }
    return YES;
}

// 只接受单个小写文件名。动画条带不能引用主图、图层或父目录。
static inline BOOL CCPetsValidActionName(NSString *name) {
    if (!name.length || name.length > 32 || [name hasPrefix:@"row-"] ||
        [@[@"layers", @"spritesheet", @"preview", @"sizes"] containsObject:name]) return NO;
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar ch = [name characterAtIndex:i];
        if (ch >= 'a' && ch <= 'z') continue;
        if (!i || (ch != '-' && (ch < '0' || ch > '9'))) return NO;
    }
    return YES;
}

static inline BOOL CCPetsValidParts(NSArray *parts) {
    if (![parts isKindOfClass:NSArray.class] || !parts.count || parts.count > 8) return NO;
    for (NSDictionary *part in parts) {
        if (![part isKindOfClass:NSDictionary.class]) return NO;
        NSArray *anchor = part[@"anchor"];
        if (![anchor isKindOfClass:NSArray.class] || anchor.count != 2 ||
            !CCPetsNumberInRange(anchor[0], 0, 1) || !CCPetsNumberInRange(anchor[1], 0, 1)) return NO;
        NSString *motion = part[@"motion"];
        if ([motion isEqual:@"static"]) continue;
        if ([motion isEqual:@"blink"]) {
            id pose = part[@"pose"] ?: @"open";
            if (![@[@"open", @"closed"] containsObject:pose]) return NO;
            id gaze = part[@"gaze"];
            if (gaze && gaze != (__bridge id)kCFBooleanTrue && gaze != (__bridge id)kCFBooleanFalse) return NO;
            if ([gaze boolValue] && [pose isEqual:@"closed"]) return NO;
            continue;
        }
        if ([motion isEqual:@"twitch"]) {
            if (!CCPetsNumberInRange(part[@"degrees"], -12, 12) ||
                fabs([part[@"degrees"] doubleValue]) < 0.5) return NO;
            continue;
        }
        if (![@[@"spin", @"sway", @"pulse", @"swish"] containsObject:motion] ||
            !CCPetsIntegerInRange(part[@"periodMs"], 400, 60000)) return NO;
        if (([motion isEqual:@"sway"] || [motion isEqual:@"swish"]) &&
            !CCPetsNumberInRange(part[@"degrees"], 1, 45)) return NO;
        if ([motion isEqual:@"pulse"] && !CCPetsNumberInRange(part[@"minOpacity"], 0, 1)) return NO;
    }
    return YES;
}

// Legacy six-part atlases use the same player as user-authored layers.
static inline NSArray *CCPetsLegacyCatParts(void) {
    return @[
        @{@"motion": @"swish", @"anchor": @[@0.66,@0.83], @"periodMs": @6800, @"degrees": @10},
        @{@"motion": @"twitch", @"anchor": @[@0.34,@0.30], @"degrees": @5.5},
        @{@"motion": @"twitch", @"anchor": @[@0.66,@0.30], @"degrees": @(-5.5)},
        @{@"motion": @"static", @"anchor": @[@0.5,@0.5]},
        @{@"motion": @"blink", @"anchor": @[@0.39,@0.43], @"gaze": @YES},
        @{@"motion": @"blink", @"anchor": @[@0.61,@0.43], @"gaze": @YES}
    ];
}

static inline NSArray *CCPetsLayerParts(NSDictionary *layers) {
    if (![layers isKindOfClass:NSDictionary.class]) return nil;
    if ([layers[@"layout"] isEqual:@"cat-v1"]) return CCPetsLegacyCatParts();
    if ([layers[@"layout"] isEqual:@"parts-v1"] && CCPetsValidParts(layers[@"parts"])) return layers[@"parts"];
    return nil;
}
