#import "CCPetsStudioInternal.h"
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

// Compare like-sized luminance patches, not the whole silhouette. An ear twitch
// or blink alone should not look like a translated head.
enum { ThumbW = 192, ThumbH = 208 };
typedef struct {
    uint8_t gray[ThumbW * ThumbH];
    int left, top, right, bottom;
} Thumb;
static void Normalize(STImage *frame, Thumb *thumb) {
    STImage *small = STCanvas(ThumbW, ThumbH, ^(CGContextRef ctx) {
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(0, 0, ThumbW, ThumbH), frame.cg);
    });
    NSData *pixels = small.pixels;
    const uint8_t *p = pixels.bytes;
    thumb->left = ThumbW;
    thumb->top = ThumbH;
    for (int y = 0; y < ThumbH; y++)
        for (int x = 0; x < ThumbW; x++, p += 4) {
            thumb->gray[y * ThumbW + x] = (77 * p[0] + 150 * p[1] + 29 * p[2] + 128 * (255 - p[3]) + 128) >> 8;
            if (p[3] < 128) continue;
            thumb->left = MIN(thumb->left, x);
            thumb->right = MAX(thumb->right, x + 1);
            thumb->top = MIN(thumb->top, y);
            thumb->bottom = MAX(thumb->bottom, y + 1);
        }
}
static int Difference(Thumb *a, Thumb *b, int x0, int x1, int y0, int y1, int dx, int dy) {
    int sum = 0;
    for (int y = y0; y < y1; y++) {
        const uint8_t *row = a->gray + y * ThumbW;
        if (y + dy < 0 || y + dy >= ThumbH) return INT_MAX;
        const uint8_t *next = b->gray + (y + dy) * ThumbW;
        for (int x = x0; x < x1; x++)
            sum += abs(row[x] - next[x + dx]);
    }
    return sum;
}
NSArray *STWarnings(NSArray<STImage *> *frames) {
    if (frames.count < 2) return @[];
    NSMutableData *buffer = [NSMutableData dataWithLength:frames.count * sizeof(Thumb)];
    Thumb *all = buffer.mutableBytes;
    for (NSUInteger i = 0; i < frames.count; i++)
        @autoreleasepool {
            Normalize(frames[i], &all[i]);
        }
    NSMutableArray *warnings = [NSMutableArray array];
    for (NSUInteger i = 0; i < frames.count; i++) {
        NSUInteger j = (i + 1) % frames.count;
        Thumb *a = &all[i], *b = &all[j];
        int w = a->right - a->left, h = a->bottom - a->top;
        if (w < 16 || h < 24 || !b->bottom) continue;
        int x0 = a->left + lround(.24 * w), x1 = a->right - lround(.24 * w);
        int y0 = a->top + lround(.16 * h), y1 = a->top + lround(.51 * h);
        int initial = Difference(a, b, x0, x1, y0, y1, 0, 0), best = initial, shift = 0;
        if (initial > 2 * (x1 - x0) * (y1 - y0)) {
            for (int dy = -20; dy <= 20; dy++)
                for (int dx = -3; dx <= 3; dx++) {
                    int error = Difference(a, b, x0, x1, y0, y1, dx, dy);
                    if (error < best || (error == best && abs(dy) < abs(shift))) {
                        best = error;
                        shift = dy;
                    }
                }
            if (best >= initial * 0.55) shift = 0;
        }
        int baseline = b->bottom - a->bottom;
        if (MAX(abs(shift), abs(baseline)) > ThumbH * 0.01)
            [warnings addObject:@{
                @"start" : @(i),
                @"end" : @(j),
                @"upperPct" : @(round(10000. * shift / ThumbH) / 100),
                @"baselinePct" : @(round(10000. * baseline / ThumbH) / 100)
            }];
    }
    return warnings;
}

static void Background(CGContextRef ctx) {
    CGContextSetRGBFillColor(ctx, 0.906, 0.929, 0.961, 1);
    CGContextFillRect(ctx, CGContextGetClipBoundingBox(ctx));
}

static void Tile(CGContextRef ctx, STImage *frame, CGRect rect, NSString *label, BOOL smooth) {
    CGContextSaveGState(ctx);
    CGContextSetRGBFillColor(ctx, .98, .988, 1, 1);
    CGPathRef path = CGPathCreateWithRoundedRect(CGRectInset(rect, 3, 3), 10, 10, NULL);
    CGContextAddPath(ctx, path);
    CGContextFillPath(ctx);
    CGPathRelease(path);
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica-Bold"), 11, NULL);
    NSDictionary *attrs =
        @{(id)kCTFontAttributeName : (__bridge id)font,
          (id)kCTForegroundColorFromContextAttributeName : @YES};
    NSAttributedString *title = [[NSAttributedString alloc] initWithString:label attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)title);
    CGContextSetRGBFillColor(ctx, .13, .28, .42, 1);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx, CGRectGetMinX(rect) + 12, CGRectGetMaxY(rect) - 19);
    CTLineDraw(line, ctx);
    CFRelease(line);
    CFRelease(font);
    CGContextSetInterpolationQuality(ctx, smooth ? kCGInterpolationHigh : kCGInterpolationNone);
    CGRect image = CGRectInset(rect, 8, 8);
    image.size.height -= 20;
    CGContextDrawImage(ctx, image, frame.cg);
    CGContextRestoreGState(ctx);
}

STImage *STContact(STSheet *sheet, BOOL references) {
    return STCanvas(624, 488, ^(CGContextRef ctx) {
        Background(ctx);
        const NSUInteger rows[] = {0, 1, 2, 3, 5, 8}, cols[] = {0, 0, 0, 1, 3, 1};
        NSArray *names = @[ @"FRONT", @"RIGHT", @"LEFT", @"RESPONSE", @"ERROR", @"REVIEW" ];
        for (int i = 0; i < 6; i++) {
            NSUInteger r = references ? rows[i] : 0, c = references ? cols[i] : (NSUInteger)i;
            STImage *frame = [sheet.image cropX:c * sheet.width
                                              y:r * sheet.height
                                          width:sheet.width
                                         height:sheet.height];
            NSString *title = references ? [NSString stringWithFormat:@"%@   /   %lu,%lu", names[i],
                                                                      (unsigned long)r, (unsigned long)c]
                                         : [NSString stringWithFormat:@"IDLE   /   %d", i];
            Tile(ctx, frame, CGRectMake((i % 3) * 208, (1 - i / 3) * 244, 208, 244), title, NO);
        }
    });
}

NSArray<STImage *> *STLayerPreview(NSArray<STImage *> *images, NSArray *parts, BOOL smooth) {
    NSMutableArray *result = [NSMutableArray array];
    for (NSUInteger time = 0; time < 4000; time += 100)
        @autoreleasepool {
            STImage *pose = STCanvas(288, 312, ^(CGContextRef ctx) {
                CGContextSetInterpolationQuality(ctx, smooth ? kCGInterpolationHigh : kCGInterpolationNone);
                for (NSUInteger i = 0; i < images.count; i++) {
                    NSDictionary *part = parts[i];
                    NSString *motion = part[@"motion"];
                    CGContextSaveGState(ctx);
                    // Show a deterministic sample of the player's intermittent events.
                    if ([motion isEqual:@"blink"]) {
                        BOOL closed = time == 1000 || time == 3000 || time == 3200;
                        if (closed != [part[@"pose"] isEqual:@"closed"]) CGContextSetAlpha(ctx, 0);
                        if ([part[@"gaze"] boolValue] && time >= 1400 && time <= 2600) {
                            double amount = sin(M_PI * (time - 1400) / 1200);
                            CGContextTranslateCTM(ctx, 288 * 0.012 * amount, 312 * 0.007 * amount);
                        }
                    } else if ([motion isEqual:@"twitch"]) {
                        double start = 1600 + (i % 2) * 200;
                        double phase = MIN(1, MAX(0, (time - start) / 600));
                        double x = 288 * [part[@"anchor"][0] doubleValue];
                        double y = 312 * (1 - [part[@"anchor"][1] doubleValue]);
                        CGContextTranslateCTM(ctx, x, y);
                        CGContextRotateCTM(ctx, sin(phase * M_PI) * [part[@"degrees"] doubleValue] * M_PI / 180);
                        CGContextTranslateCTM(ctx, -x, -y);
                    } else if (![motion isEqual:@"static"]) {
                        NSUInteger period = [part[@"periodMs"] unsignedIntegerValue];
                        double phase = (double)(time % period) / period, wave = (1 - cos(2 * M_PI * phase)) / 2;
                        if ([motion isEqual:@"swish"]) wave = sin(4 * M_PI * phase);
                        if ([motion isEqual:@"pulse"]) {
                            CGContextSetAlpha(ctx, 1 - wave * (1 - [part[@"minOpacity"] doubleValue]));
                        } else {
                            double x = 288 * [part[@"anchor"][0] doubleValue],
                                   y = 312 * (1 - [part[@"anchor"][1] doubleValue]);
                            CGContextTranslateCTM(ctx, x, y);
                            CGContextRotateCTM(ctx, [motion isEqual:@"spin"]
                                                        ? -2 * M_PI * phase
                                                        : wave * [part[@"degrees"] doubleValue] * M_PI / 180);
                            CGContextTranslateCTM(ctx, -x, -y);
                        }
                    }
                    CGContextDrawImage(ctx, CGRectMake(0, 0, 288, 312), images[i].cg);
                    CGContextRestoreGState(ctx);
                }
            });
            [result addObject:pose];
        }
    return result;
}

static void GIF(NSString *file, NSArray<NSNumber *> *delays, STImage * (^frame)(NSUInteger)) {
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file],
                                                                 CFSTR("com.compuserve.gif"), delays.count, NULL);
    if (!dest) STFail(@"Cannot create %@", file);
    NSDictionary *options = @{(id)kCGImagePropertyGIFDictionary : @{(id)kCGImagePropertyGIFLoopCount : @0}};
    CGImageDestinationSetProperties(dest, (__bridge CFDictionaryRef)options);
    @try {
        for (NSUInteger i = 0; i < delays.count; i++)
            @autoreleasepool {
                NSDictionary *timing = @{
                    (id)kCGImagePropertyGIFDictionary :
                        @{(id)kCGImagePropertyGIFDelayTime : @(delays[i].doubleValue / 1000)}
                };
                CGImageDestinationAddImage(dest, frame(i).cg, (__bridge CFDictionaryRef)timing);
            }
        if (!CGImageDestinationFinalize(dest)) STFail(@"Cannot encode %@", file);
    } @finally {
        CFRelease(dest);
    }
}

static NSArray *ConstantTimes(NSUInteger count, NSInteger ms) {
    NSMutableArray *times = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++)
        [times addObject:@(ms)];
    return times;
}
static void StripGIF(NSString *file, NSString *title, NSArray<STImage *> *frames, NSArray *times, BOOL smooth,
                     CGSize size) {
    GIF(file, times, ^STImage *(NSUInteger i) {
        return STCanvas(size.width, size.height, ^(CGContextRef ctx) {
            Background(ctx);
            Tile(ctx, frames[i], (CGRect){CGPointZero, size}, title, smooth);
        });
    });
}
void STClipGIF(NSString *out, NSString *name, NSArray<STImage *> *frames, NSArray *durations, BOOL smooth) {
    StripGIF(STPath(out, [name stringByAppendingPathExtension:@"gif"]), name.uppercaseString, frames, durations,
             smooth, CGSizeMake(296, 336));
}

void STPreview(NSString *out, STSheet *original, STSheet *sheet, NSDictionary *config, NSArray<STImage *> *poses,
               NSArray *times, BOOL newPet, BOOL showRows, NSDictionary *budget) {
    BOOL smooth = [config[@"sampling"] isEqual:@"smooth"];
    NSDictionary *blink = config[@"blink"];
    NSArray<STImage *> *right = poses ?: sheet.idle;
    NSArray *checked = right;
    NSMutableArray *leftFrames = [NSMutableArray array], *rightFrames = [NSMutableArray array],
                   *delays = [NSMutableArray array];
    if (poses) {
        // Merge the original and custom frame boundaries, then quantize to GIF centiseconds.
        NSMutableIndexSet *cuts = [NSMutableIndexSet indexSetWithIndex:0];
        NSUInteger period = 0;
        for (NSNumber *ms in times)
            period += ms.unsignedIntegerValue;
        STRequire(period && times.count == poses.count, @"Invalid preview timing");
        NSUInteger end = MAX(1320, period);
        for (NSUInteger t = 0; t < end; t += 220)
            [cuts addIndex:t];
        for (NSUInteger t = 0; t < end;)
            for (NSNumber *ms in times) {
                t += ms.unsignedIntegerValue;
                if (t < end) [cuts addIndex:t];
            }
        [cuts addIndex:end];
        for (NSUInteger t = 0; t < end; t = [cuts indexGreaterThanIndex:t]) {
            NSUInteger stop = [cuts indexGreaterThanIndex:t];
            NSInteger delay = (lround(stop / 10.) - lround(t / 10.)) * 10;
            if (!delay) continue;
            NSUInteger pos = t % period, index = 0;
            while (index + 1 < times.count && pos >= [times[index] unsignedIntegerValue])
                pos -= [times[index++] unsignedIntegerValue];
            [leftFrames addObject:@(t / 220 % 6)];
            [rightFrames addObject:@(index)];
            [delays addObject:@(delay)];
        }
        if (!newPet) {
            STImage *sizes = STCanvas(592, 522, ^(CGContextRef ctx) {
                Background(ctx);
                Tile(ctx, original.idle[0], CGRectMake(70, 336, 156, 186), @"Original   /   1x", NO);
                Tile(ctx, right[0], CGRectMake(366, 336, 156, 186), @"HD   /   1x", smooth);
                Tile(ctx, original.idle[0], CGRectMake(0, 0, 296, 336), @"Original   /   2x", NO);
                Tile(ctx, right[0], CGRectMake(296, 0, 296, 336), @"HD   /   2x", smooth);
            });
            STWrite(sizes.png, STPath(out, @"sizes.png"));
        }
    } else {
        NSNumber *fixed = config[@"behavior"][@"idleFrame"];
        if (fixed) checked = @[ right[fixed.unsignedIntegerValue] ];
        for (int cycle = 1; cycle <= (blink ? 7 : 1); cycle++)
            for (int i = 0; i < 6; i++) {
                int j = blink && i == [blink[@"closed"] intValue] && cycle != 3 && cycle != 7
                            ? [blink[@"open"] intValue]
                            : i;
                [leftFrames addObject:@(i)];
                [rightFrames addObject:fixed ?: @(j)];
                [delays addObject:@220];
            }
    }
    NSMutableArray *warnings = STWarnings(checked).mutableCopy;
    if (blink && !poses) {
        NSMutableArray *open = sheet.idle.mutableCopy;
        open [[blink[@"closed"] unsignedIntegerValue]] = open [[blink[@"open"] unsignedIntegerValue]];
        for (NSDictionary *finding in STWarnings(open))
            if (![warnings containsObject:finding]) {
                NSMutableDictionary *entry = finding.mutableCopy;
                entry[@"variant"] = @"open";
                [warnings addObject:entry];
            }
    }
    STWrite(STJSON(
                @{@"frames" : @(checked.count),
                  @"thresholdPct" : @1,
                  @"pixelBudget" : budget,
                  @"warnings" : warnings}),
            STPath(out, @"idle-review.json"));
    if (warnings.count) fprintf(stderr, "Review idle motion in idle-review.json\n");
    GIF(STPath(out, @"preview.gif"), delays, ^STImage *(NSUInteger i) {
        return STCanvas(newPet ? 296 : 592, 336, ^(CGContextRef ctx) {
            Background(ctx);
            if (!newPet)
                Tile(ctx, original.idle [[leftFrames[i] unsignedIntegerValue]], CGRectMake(0, 0, 296, 336),
                     @"ORIGINAL", NO);
            Tile(ctx, right [[rightFrames[i] unsignedIntegerValue]], CGRectMake(newPet ? 0 : 296, 0, 296, 336),
                 @"CC PETS", smooth);
        });
    });
    if (showRows)
        for (NSUInteger r = 0; r < sheet.rows; r++)
            @autoreleasepool {
                NSString *file = [NSString stringWithFormat:@"row-%lu.gif", (unsigned long)r];
                StripGIF(STPath(out, file), STRole(r).uppercaseString, [sheet framesForRow:r],
                         ConstantTimes(STRowLength(r), 220), smooth, CGSizeMake(208, 244));
            }
}
