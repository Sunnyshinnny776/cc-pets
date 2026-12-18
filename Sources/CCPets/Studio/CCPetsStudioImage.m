#import "CCPetsStudioInternal.h"
#import <ImageIO/ImageIO.h>

NSUInteger STRowLength(NSUInteger row) {
    static const NSUInteger counts[] = {6, 8, 8, 4, 5, 8, 6, 6, 6, 8, 8};
    return counts[row];
}

NSString *STRole(NSUInteger row) {
    return @[
        @"idle", @"move right", @"move left", @"acknowledge", @"attention", @"error", @"waiting", @"active",
        @"review", @"directions 0-157.5", @"directions 180-337.5"
    ][row];
}

@implementation STImage {
    id _backing;
}
+ (instancetype)image:(CGImageRef)image {
    STRequire(image != NULL, @"Cannot decode or render image");
    STImage *result = [self new];
    result->_backing = (__bridge id)image;
    return result;
}
- (CGImageRef)cg {
    return (__bridge CGImageRef)_backing;
}
- (NSUInteger)width {
    return CGImageGetWidth(self.cg);
}
- (NSUInteger)height {
    return CGImageGetHeight(self.cg);
}

+ (instancetype)decode:(NSData *)data pngOnly:(BOOL)png pixelLimit:(NSUInteger)limit {
    __attribute__((objc_precise_lifetime)) id backing =
        CFBridgingRelease(CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL));
    CGImageSourceRef source = (__bridge CGImageSourceRef)backing;
    STRequire(source && CGImageSourceGetCount(source) == 1 &&
                  CGImageSourceGetStatus(source) == kCGImageStatusComplete,
              @"Expected a static image");
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    STRequire([type isEqual:@"public.png"] || (!png && [type isEqual:@"org.webmproject.webp"]),
              @"Expected a static PNG or WebP sheet, or a PNG strip");
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger w = [properties[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h = [properties[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (!w || !h || w > limit / h)
        STFail(@"Image exceeds pixel budget: %lu x %lu, at most %lu pixels available",
               (unsigned long)w, (unsigned long)h, (unsigned long)limit);
    if (png) STRequire([properties[(id)kCGImagePropertyDepth] integerValue] <= 8, @"Expected 8-bit PNG");
    id image = CFBridgingRelease(CGImageSourceCreateImageAtIndex(
        source, 0, (__bridge CFDictionaryRef) @{(id)kCGImageSourceShouldCacheImmediately : @YES}));
    STRequire(image && CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete, @"Incomplete image");
    return [self image:(__bridge CGImageRef)image];
}
- (STImage *)cropX:(NSUInteger)x y:(NSUInteger)y width:(NSUInteger)w height:(NSUInteger)h {
    id result = CFBridgingRelease(CGImageCreateWithImageInRect(self.cg, CGRectMake(x, y, w, h)));
    return [STImage image:(__bridge CGImageRef)result];
}
- (NSData *)png {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest =
        CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
    STRequire(dest != NULL, @"Cannot create PNG");
    CGImageDestinationAddImage(dest, self.cg, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    STRequire(ok, @"PNG encoding failed");
    return data;
}
- (NSData *)pixels {
    NSMutableData *data = [NSMutableData dataWithLength:self.width * self.height * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(data.mutableBytes, self.width, self.height, 8, self.width * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    STRequire(ctx != NULL, @"Cannot allocate pixel buffer");
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, self.width, self.height), self.cg);
    CGContextRelease(ctx);
    return data;
}
- (BOOL)hasVisibleAlpha {
    NSData *data = self.pixels;
    const uint8_t *p = data.bytes;
    BOOL visible = NO, translucent = NO;
    for (NSUInteger i = 3; i < data.length; i += 4) {
        visible |= p[i] > 0;
        translucent |= p[i] < 255;
        if (visible && translucent) return YES;
    }
    return NO;
}
@end

STImage *STCanvas(NSUInteger width, NSUInteger height, void (^draw)(CGContextRef)) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, 0, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    STRequire(ctx != NULL, @"Cannot allocate canvas");
    @try {
        CGContextClearRect(ctx, CGRectMake(0, 0, width, height));
        draw(ctx);
        id image = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
        return [STImage image:(__bridge CGImageRef)image];
    } @finally {
        CGContextRelease(ctx);
    }
}

NSArray<STImage *> *STSplitStrip(STImage *strip, NSUInteger count, NSString *name) {
    NSUInteger h = strip.height;
    if (!count || strip.width % count || fabs((double)(strip.width / count) / h * 13 / 12 - 1) > 0.02)
        STFail(@"%@: check frame count and 12:13 cell ratio (2%% tolerance)", name);
    NSUInteger w = strip.width / count;
    NSMutableArray *frames = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++)
        @autoreleasepool {
            STImage *frame = [strip cropX:i * w y:0 width:w height:h];
            if (!frame.hasVisibleAlpha) STFail(@"%@: empty or opaque frame %lu", name, (unsigned long)i);
            [frames addObject:frame];
        }
    return frames;
}

STImage *STPackLayers(NSArray<STImage *> *images) {
    NSUInteger w = images.firstObject.width, h = images.firstObject.height;
    return STCanvas(w * images.count, h, ^(CGContextRef ctx) {
        CGContextSetBlendMode(ctx, kCGBlendModeCopy);
        for (NSUInteger i = 0; i < images.count; i++)
            CGContextDrawImage(ctx, CGRectMake(i * w, 0, w, h), images[i].cg);
    });
}

@implementation STSheet
+ (instancetype)sheet:(STImage *)image data:(NSData *)data rows:(NSUInteger)rows {
    STSheet *sheet = [self new];
    sheet->_data = data;
    sheet->_ext = ((const uint8_t *)data.bytes)[0] == 0x89 ? @"png" : @"webp";
    sheet->_image = image;
    sheet->_rows = rows;
    sheet->_width = image.width / 8;
    sheet->_height = image.height / rows;
    sheet->_idle = [sheet framesForRow:0];
    for (STImage *frame in sheet.idle)
        @autoreleasepool {
            STRequire(frame.hasVisibleAlpha, @"Idle frame is empty or has no transparent background");
        }
    return sheet;
}
- (NSArray<STImage *> *)framesForRow:(NSUInteger)row {
    NSMutableArray *frames = [NSMutableArray array];
    for (NSUInteger i = 0; i < STRowLength(row); i++)
        [frames addObject:[_image cropX:i * _width y:row * _height width:_width height:_height]];
    return frames;
}
+ (instancetype)read:(NSString *)path {
    NSData *data = STRead(STSourcePath(path), STSheetLimit);
    STImage *image = [STImage decode:data pngOnly:NO pixelLimit:64000000];
    NSUInteger w = image.width, h = image.height, rows = 0;
    for (NSUInteger n = 9; n <= 11; n += 2)
        if (!(w % 8) && !(h % n) && w * 13 * n == h * 12 * 8) rows = n;
    STRequire(rows != 0, @"Expected an 8x9 or 8x11 grid of 192:208 cells, up to 64 MP");
    NSString *manifest = STPath(path, @"pet.json");
    if (STDirectoryExists(path) && STExists(manifest)) {
        id version = STReadJSON(manifest, NSDictionary.class)[@"spriteVersionNumber"];
        NSInteger expected = rows == 11 ? 2 : 1;
        STRequire(!version || CCPetsIntegerInRange(version, expected, expected),
                  @"spriteVersionNumber does not match the grid");
    }
    return [self sheet:image data:data rows:rows];
}
+ (instancetype)assemble:(NSString *)directory rows:(NSUInteger)rows {
    NSString *first = STPath(directory, @"0.png");
    STImage *idle = [STImage decode:STRead(first, STSheetLimit) pngOnly:YES pixelLimit:64000000];
    NSUInteger h = idle.height, w = idle.width / STRowLength(0);
    STRequire(w && w * 13 == h * 12 && w * 8 <= 64000000 / (h * rows),
              @"Invalid row 0 cell ratio or atlas exceeds 64 MP");
    STImage *atlas = STCanvas(w * 8, h * rows, ^(CGContextRef ctx) {
        CGContextSetBlendMode(ctx, kCGBlendModeCopy);
        for (NSUInteger row = 0; row < rows; row++)
            @autoreleasepool {
                NSString *file = [NSString stringWithFormat:@"%lu.png", (unsigned long)row];
                STImage *strip = row ? [STImage decode:STRead(STPath(directory, file), STSheetLimit)
                                               pngOnly:YES
                                            pixelLimit:w * 8 * h]
                                     : idle;
                if (strip.width != w * STRowLength(row) || strip.height != h)
                    STFail(@"Row %@: expected %lu equal cells", file, (unsigned long)STRowLength(row));
                STSplitStrip(strip, STRowLength(row), file);
                CGContextDrawImage(ctx, CGRectMake(0, (rows - row - 1) * h, strip.width, h), strip.cg);
            }
    });
    NSData *data = atlas.png;
    STRequire(data.length <= STSheetLimit, @"Encoded atlas exceeds 64 MiB");
    return [self sheet:atlas data:data rows:rows];
}
@end
