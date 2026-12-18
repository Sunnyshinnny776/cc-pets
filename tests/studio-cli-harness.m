// Run the production executable with an isolated HOME and no executable search path.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import "CCPetsStudioPublish.h"
#include <assert.h>

static NSString *Binary, *Home, *Sample, *Work;
static NSString *Join(NSString *dir, NSString *name) {
    return [dir stringByAppendingPathComponent:name];
}
static BOOL Exists(NSString *file) {
    return [NSFileManager.defaultManager fileExistsAtPath:file];
}
static NSData *Read(NSString *file) {
    NSData *data = [NSData dataWithContentsOfFile:file];
    assert(data.length);
    return data;
}
static NSDictionary *JSON(NSString *file) {
    return [NSJSONSerialization JSONObjectWithData:Read(file) options:0 error:NULL];
}
static void Write(NSString *file, id obj) {
    NSData *data =
        [obj isKindOfClass:NSData.class] ? obj : [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL];
    assert([data writeToFile:file atomically:YES]);
}
static NSString *Dir(NSString *name) {
    NSString *dir = Join(Work, name);
    assert([NSFileManager.defaultManager createDirectoryAtPath:dir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:NULL]);
    return dir;
}
static id Invoke(BOOL ok, NSArray *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:Binary];
    task.arguments = [@[ @"studio" ] arrayByAddingObjectsFromArray:args];
    task.environment = @{@"HOME" : Home, @"PATH" : @"/nonexistent", @"CC_PETS_LANGUAGE" : @"en"};
    task.currentDirectoryURL = [NSURL fileURLWithPath:Home];
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
    task.standardOutput = out;
    task.standardError = err;
    assert([task launchAndReturnError:NULL]);
    NSData *data = out.fileHandleForReading.readDataToEndOfFile;
    NSString *message = [[NSString alloc] initWithData:err.fileHandleForReading.readDataToEndOfFile
                                              encoding:NSUTF8StringEncoding];
    [task waitUntilExit];
    if (task.terminationStatus != (ok ? 0 : 2)) NSLog(@"%@ exited %d: %@", args, task.terminationStatus, message);
    assert(task.terminationStatus == (ok ? 0 : 2));
    if (!ok) return message;
    if ([args[0] isEqual:@"workspace"])
        return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
            stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    assert([json isKindOfClass:NSDictionary.class]);
    if ([json[@"pixelBudget"][@"nearLimit"] boolValue])
        assert([message containsString:@"pixels remaining"]);
    if ([json[@"pixelBudget"][@"exceedsLegacyLimit"] boolValue])
        assert([message containsString:@"older clients"]);
    return json;
}
#define Run(...) Invoke(YES, (@[ __VA_ARGS__ ]))
#define Reject(...) Invoke(NO, (@[ __VA_ARGS__ ]))

static void SizedFixture(NSString *path, int cols, int rows, BOOL jump, BOOL empty, int scale) {
    int w = 12 * scale, h = 13 * scale;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w * cols, h * rows, 8, 0, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    CGContextClearRect(ctx, CGRectMake(0, 0, w * cols, h * rows));
    if (!empty)
        for (int r = 0; r < rows; r++)
            for (int i = 0; i < cols; i++) {
                int x = i * w, y = (rows - r - 1) * h, dy = jump && i == 5 ? 10 : 0;
                CGContextSetRGBFillColor(ctx, .18, .24, .36, 1);
                CGContextFillRect(ctx, CGRectMake(x + w * .23, y + h * .05, w * .52, h * .8));
                CGContextSetRGBFillColor(ctx, .95, .68, .25, 1);
                CGContextFillRect(ctx, CGRectMake(x + w * .32, y + h * .48 + dy, w * .36, h * .20));
                CGContextSetRGBFillColor(ctx, .1, .1, .1, 1);
                CGContextFillRect(
                    ctx, CGRectMake(x + w * .36 + i % 2, y + h * .60 + dy, w * .08, jump && i == 2 ? 1 : h * .06));
            }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                                 CFSTR("public.png"), 1, NULL);
    assert(dest);
    CGImageDestinationAddImage(dest, image, NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest);
    CGImageRelease(image);
    CGContextRelease(ctx);
}

static void Fixture(NSString *path, int cols, int rows, BOOL jump, BOOL empty) {
    SizedFixture(path, cols, rows, jump, empty, jump ? 16 : 2);
}

static void CheckImage(NSString *path, NSUInteger width, NSUInteger height, NSUInteger count, NSArray *ms) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)Read(path), NULL);
    assert(src);
    NSUInteger frames = CGImageSourceGetCount(src);
    if (count)
        assert(frames == count);
    else
        assert(frames > 10);
    for (NSUInteger i = 0; i < frames; i++)
        @autoreleasepool {
            NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, i, NULL));
            CGImageRef image = CGImageSourceCreateImageAtIndex(src, i, NULL);
            assert(image && CGImageGetWidth(image) == width && CGImageGetHeight(image) == height);
            if (ms.count) {
                NSDictionary *gif = props[(id)kCGImagePropertyGIFDictionary];
                double delay = [gif[(id)kCGImagePropertyGIFDelayTime] doubleValue] * 1000;
                assert(fabs(delay - [ms[i % ms.count] doubleValue]) < 1);
            }
            CGImageRelease(image);
        }
    CFRelease(src);
}

static void TestWorkspaces(void) {
    Work = Run(@"workspace", @"桌宠 Test");
    assert([Work containsString:@"/.cc-pets/workspace/桌宠 Test/"]);
    assert(![Work isEqual:Run(@"workspace", @"桌宠 Test")]);
    for (NSString *bad in @[ @"../escape", @".private", @"x/y", @" " ])
        Reject(@"workspace", bad);
    NSString *link = Join(Work, @"link");
    assert([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:Home error:NULL]);
    for (NSString *bad in @[ Join(Home, @"out"), Join(link, @"out"), Join(Home, @".cc-pets/pets/other") ]) {
        NSString *error = Reject(@"build", Sample, bad, @"--smooth");
        assert([error containsString:@"workspace"] && !Exists(bad));
    }
    NSString *contact = Join(Work, @"idle.png");
    NSDictionary *info = Run(@"inspect", Sample, contact);
    assert([info[@"cell"] isEqual:(@[ @384, @416 ])]);
    CheckImage(contact, 624, 488, 1, nil);
    Reject(@"inspect", Sample, contact);
    Run(@"inspect", Sample, Join(Work, @"refs.png"), @"--references");
    NSString *out = Join(Work, @"original");
    NSDictionary *cfg = Run(@"build", Sample, out, @"--blink", @"2", @"1", @"--dark-fur-edges");
    assert([cfg[@"edgeTreatment"] isEqual:@"dark-fur"] && [cfg[@"blink"][@"closed"] intValue] == 2);
    assert([Read(Join(out, @"spritesheet.webp")) isEqual:Read(Join(Sample, @"spritesheet.webp"))]);
    CheckImage(Join(out, @"preview.gif"), 592, 336, 42, @[ @220 ]);
    Reject(@"build", Sample, out, @"--smooth");
    for (NSString *arg in @[ @"1", @"6", @"-1", @"3.5" ])
        Reject(@"build", Sample, Join(Work, @"bad"), @"--blink", arg, @"1");
    NSString *empty = Join(Work, @"empty.png");
    Fixture(empty, 8, 9, NO, YES);
    Reject(@"inspect", empty, Join(Work, @"bad.png"));
    Fixture(empty, 7, 9, NO, NO);
    Reject(@"inspect", empty, Join(Work, @"bad.png"));
}

static void TestRows(void) {
    for (NSNumber *n in @[ @9, @11 ]) {
        NSString *plan = Join(Work, n.stringValue);
        if (n.intValue == 11)
            Run(@"plan", @"Demo", plan, @"--new", @"--kind", @"machine", @"--directions", @"--features", @"rows");
        else
            Run(@"plan", Sample, plan, @"--kind", @"object");
        NSArray *jobs = JSON(Join(plan, @"jobs.json"))[@"rows"];
        assert(jobs.count == n.unsignedIntegerValue);
        for (NSDictionary *job in jobs)
            Fixture(Join(plan, job[@"file"]), [job[@"frames"] intValue], 1, NO, NO);
        NSString *out = [plan stringByAppendingString:@"-pack"];
        if (n.intValue == 11) {
            Reject(@"build", @"Other", out, @"--new", @"--kind", @"machine", @"--directions", @"--rows", plan,
                   @"--plan", plan);
            Run(@"build", @"Demo", out, @"--new", @"--kind", @"machine", @"--directions", @"--rows", plan,
                @"--plan", plan);
            NSDictionary *installed = Run(@"install", out);
            assert([installed[@"installed"] hasSuffix:@"/pets/Demo"]);
            Reject(@"install", out, @"--mode", @"replace");
        } else
            Run(@"build", Sample, out, @"--kind", @"object", @"--rows", plan);
        NSDictionary *cfg = JSON(Join(out, @"cc-pet.json"));
        assert([cfg[@"profile"] isEqual:@"work-v1"] && ![cfg[@"behavior"][@"track"] boolValue]);
        assert(cfg[@"behavior"][@"rigid"] == (__bridge id)kCFBooleanTrue);
        assert(!cfg[@"pixelBudget"]);
        CheckImage(Join(out, @"spritesheet.png"), 192, 26 * n.intValue, 1, nil);
        assert(Exists(Join(out, n.intValue == 11 ? @"row-10.gif" : @"row-8.gif")));
    }
    NSString *v2 = Dir(@"external");
    Fixture(Join(v2, @"custom.png"), 8, 11, NO, NO);
    Write(Join(v2, @"pet.json"), @{@"spriteVersionNumber" : @2, @"spritesheetPath" : @"custom.png"});
    NSDictionary *cfg = Run(@"build", v2, Join(Work, @"tracked"), @"--kind", @"machine", @"--track",
                            @"--scan", @"--emotes", @"--no-rigid");
    assert([cfg[@"rows"] intValue] == 11 && cfg[@"behavior"][@"rigid"] == (__bridge id)kCFBooleanFalse);
    NSDictionary *off = Run(@"build", v2, Join(Work, @"untracked"), @"--kind", @"creature", @"--no-track",
                            @"--no-scan", @"--no-emotes", @"--rigid");
    assert(off[@"behavior"][@"rigid"] == (__bridge id)kCFBooleanTrue);
    for (NSString *flag in @[ @"track", @"scan", @"emotes" ]) {
        assert(cfg[@"behavior"][flag] == (__bridge id)kCFBooleanTrue);
        assert(off[@"behavior"][flag] == (__bridge id)kCFBooleanFalse);
    }
    Write(Join(v2, @"pet.json"), @{@"spriteVersionNumber" : @1, @"spritesheetPath" : @"custom.png"});
    Reject(@"inspect", v2, Join(Work, @"bad.png"));
    Reject(@"build", @"Demo", Join(Work, @"missing"), @"--new");
}

static void TestMotion(void) {
    NSString *source = Join(Work, @"jump.png");
    Fixture(source, 8, 9, YES, NO);
    NSDictionary *report = Run(@"inspect", source, Join(Work, @"jump-check.png"));
    NSArray *warnings = report[@"idleWarnings"];
    assert(warnings.count == 2 && [warnings[0][@"start"] intValue] == 4 && [warnings[1][@"end"] intValue] == 0);
    assert([warnings[0][@"upperPct"] doubleValue] < -4 && ![warnings[0][@"baselinePct"] intValue]);
    NSString *out = Join(Work, @"fixed");
    NSDictionary *cfg = Run(@"build", source, out, @"--kind", @"object", @"--idle-frame", @"3");
    assert([cfg[@"behavior"][@"idleFrame"] intValue] == 3 && ![cfg[@"behavior"][@"scan"] boolValue]);
    assert([JSON(Join(out, @"idle-review.json"))[@"warnings"] count] == 0);
    NSString *layers = Dir(@"parts");
    NSArray *parts = @[
        @{@"motion" : @"static"},
        @{@"motion" : @"spin",
          @"periodMs" : @1200,
          @"anchor" : @[ @0.25, @0.5 ]},
        @{@"motion" : @"pulse",
          @"minOpacity" : @0.4,
          @"periodMs" : @1600},
        @{@"motion" : @"sway",
          @"degrees" : @8,
          @"periodMs" : @1100}
    ];
    for (int i = 0; i < 4; i++)
        Fixture(Join(layers, [NSString stringWithFormat:@"%d.png", i]), 1, 1, NO, NO);
    Write(Join(layers, @"layers.json"), parts);
    Write(
        Join(layers, @"breathing.json"), @{
            @"body" : @0,
            @"chest" : @[ @0.35, @0.62 ],
            @"followers" : @[
                @{@"layer" : @1,
                  @"gain" : @0.7,
                  @"delayMs" : @80}
            ]
        });
    out = Join(Work, @"layers-out");
    cfg = Run(@"build", source, out, @"--kind", @"humanoid", @"--layers", layers);
    assert([cfg[@"behavior"][@"motion"] isEqual:@"layered"] && [cfg[@"idleLayers"][@"parts"] count] == 4);
    CheckImage(Join(out, @"layers.png"), 96, 26, 1, nil);
    CheckImage(Join(out, @"sizes.png"), 592, 522, 1, nil);
    CheckImage(Join(out, @"preview.gif"), 592, 336, 0, nil);
    Write(Join(layers, @"breathing.json"), @{@"body" : @1, @"chest" : @[ @0.35, @0.62 ]});
    Reject(@"build", source, Join(Work, @"bad"), @"--motion", @"layered", @"--layers", layers);
    Write(Join(layers, @"layers.json"), @[ @{@"motion" : @"static", @"anchor" : @[ @1, @2 ]} ]);
    Reject(@"build", source, Join(Work, @"bad"), @"--layers", layers);
    for (NSDictionary *bad in @[
        @{@"motion" : @"blink", @"gaze" : @1},
        @{@"motion" : @"blink", @"pose" : @"closed", @"gaze" : @YES},
        @{@"motion" : @"blink", @"pose" : @"invalid"},
        @{@"motion" : @"twitch", @"degrees" : @0},
        @{@"motion" : @"twitch", @"degrees" : @15},
        @{@"motion" : @"swish", @"degrees" : @9}
    ]) {
        Write(Join(layers, @"layers.json"), @[ bad ]);
        Reject(@"build", source, Join(Work, @"bad"), @"--layers", layers);
    }
    Write(Join(layers, @"layers.json"), @[
        @{@"motion" : @"static"}, @{@"motion" : @"blink", @"pose" : @"closed"},
        @{@"motion" : @"twitch", @"degrees" : @(-4)}
    ]);
    Write(Join(layers, @"breathing.json"), @{@"body" : @0, @"chest" : @[ @0.35, @0.62 ]});
    NSString *changed = Join(Work, @"new-eyes");
    NSDictionary *result = Run(@"repair", out, changed, @"--layers", layers);
    assert([result[@"updated"] containsObject:@"layers"]);
    assert([JSON(Join(changed, @"cc-pet.json"))[@"idleLayers"][@"parts"] count] == 3);
    assert([Read(Join(changed, @"spritesheet.png")) isEqual:Read(Join(out, @"spritesheet.png"))]);
    NSString *exported = Join(Work, @"exported");
    assert([Run(@"inspect", Sample, exported, @"--export-layers")[@"count"] intValue] == 6);
    Reject(@"inspect", Sample, exported, @"--export-layers");
    CheckImage(Join(exported, @"4.png"), 384, 416, 1, nil);
    NSString *roundTrip = Join(Work, @"round-trip");
    Run(@"repair", Sample, roundTrip, @"--layers", exported);
    NSDictionary *before = JSON(Join(Sample, @"cc-pet.json")), *after = JSON(Join(roundTrip, @"cc-pet.json"));
    assert([before[@"idleLayers"][@"parts"] isEqual:after[@"idleLayers"][@"parts"]]);
    assert([before[@"behavior"] isEqual:after[@"behavior"]] && [before[@"clips"] isEqual:after[@"clips"]]);
    assert([Read(Join(Sample, @"stretch.png")) isEqual:Read(Join(roundTrip, @"stretch.png"))]);
    CheckImage(Join(roundTrip, @"preview.gif"), 592, 336, 0, nil);
}

static void TestPlanCoverage(void) {
    NSString *plan = Join(Work, @"coverage"), *out = Join(Work, @"coverage-out");
    Reject(@"plan", Sample, plan, @"--kind", @"object", @"--features", @"unknown");
    Reject(@"plan", Sample, plan, @"--kind", @"machine", @"--features", @"resume");
    Reject(@"plan", Sample, plan, @"--kind", @"abstract", @"--features", @"layered", @"pulse", @"pulse",
           @"pulse", @"pulse", @"pulse", @"pulse", @"pulse", @"pulse");
    Run(@"plan", Sample, plan, @"--kind", @"creature", @"--features", @"blink", @"gaze", @"layered",
        @"twitch", @"twitch");
    NSDictionary *jobs = JSON(Join(plan, @"jobs.json"));
    assert(jobs[@"actions"][@"stretch"] && jobs[@"actions"][@"yawn"]);
    assert([jobs[@"features"] count] == 5 && [jobs[@"motion"] isEqual:@"layered"]);
    NSString *message = Reject(@"build", Sample, out, @"--kind", @"creature", @"--plan", plan);
    assert([message containsString:@"clip:stretch"] && [message containsString:@"feature:gaze"] &&
           [message containsString:@"feature:layered"] && !Exists(out));
    Reject(@"build", Sample, out, @"--kind", @"machine", @"--plan", plan);
    Reject(@"build", Sample, out, @"--kind", @"creature", @"--personality", @"lazy", @"--plan", plan);
    Reject(@"build", Join(Work, @"jump.png"), out, @"--kind", @"creature", @"--plan", plan);

    NSString *custom = Join(Work, @"custom-plan"), *layers = Dir(@"custom-parts");
    Run(@"plan", Sample, custom, @"--kind", @"creature", @"--actions", @"--features", @"blink", @"gaze",
        @"layered", @"twitch", @"twitch");
    assert([JSON(Join(custom, @"jobs.json"))[@"actions"] count] == 0);
    NSMutableArray *parts = [@[ @{@"motion" : @"static"}, @{@"motion" : @"blink", @"gaze" : @YES},
                                @{@"motion" : @"twitch", @"degrees" : @4} ] mutableCopy];
    for (int i = 0; i < 4; i++)
        Fixture(Join(layers, [NSString stringWithFormat:@"%d.png", i]), 1, 1, NO, NO);
    Write(Join(layers, @"breathing.json"), @{@"body" : @0, @"chest" : @[ @0.35, @0.62 ]});
    Write(Join(layers, @"layers.json"), parts);
    message = Reject(@"build", Sample, out, @"--kind", @"creature", @"--plan", custom, @"--layers", layers);
    assert([message containsString:@"feature:twitch"] && !Exists(out));
    [parts addObject:@{@"motion" : @"twitch", @"degrees" : @(-4)}];
    Write(Join(layers, @"layers.json"), parts);
    Run(@"build", Sample, out, @"--kind", @"creature", @"--plan", custom, @"--layers", layers);
}

static void TestClips(void) {
    NSString *plan = Join(Work, @"character");
    Run(@"plan", Sample, plan, @"--kind", @"humanoid", @"--personality", @"lazy", @"--actions", @"yawn", @"stretch",
        @"hair-fix", @"custom-nod", @"--features", @"standby", @"resume");
    NSString *clips = Join(plan, @"actions");
    NSMutableDictionary *times = JSON(Join(clips, @"clips.json")).mutableCopy;
    NSDictionary *jobs = JSON(Join(plan, @"jobs.json"));
    assert(!jobs[@"optionalClips"][@"standby"] && !jobs[@"optionalClips"][@"resume"]);
    assert([jobs[@"states"][@"standby"][@"frames"] intValue] == 2 && [times[@"standby"] count] == 2);
    assert([jobs[@"states"][@"resume"][@"frames"] intValue] == 3 && [times[@"resume"] count] == 3);
    assert([times[@"yawn"][@"weight"] intValue] > [times[@"hair-fix"][@"weight"] intValue]);
    times[@"custom-nod"] = @{@"durationsMs" : @[ @120, @240 ], @"weight" : @7, @"cooldownSeconds" : @42};
    times[@"standby"] = @[ @800 ];
    times[@"resume"] = @[ @180 ];
    for (NSString *name in times) {
        id timing = times[name];
        NSArray *ms = [timing isKindOfClass:NSArray.class] ? timing : timing[@"durationsMs"];
        Fixture(Join(clips, [name stringByAppendingPathExtension:@"png"]), (int)ms.count, 1, NO, NO);
    }
    NSString *out = Join(Work, @"clips-out");
    NSMutableDictionary *partial = times.mutableCopy;
    [partial removeObjectsForKeys:@[ @"stretch", @"resume" ]];
    Write(Join(clips, @"clips.json"), partial);
    NSString *message = Reject(@"build", Sample, out, @"--kind", @"humanoid", @"--clips", clips,
                               @"--personality", @"lazy", @"--plan", plan);
    assert([message containsString:@"clip:stretch"] && [message containsString:@"feature:resume"] && !Exists(out));
    Write(Join(clips, @"clips.json"), times);
    NSDictionary *cfg =
        Run(@"build", Sample, out, @"--kind", @"humanoid", @"--clips", clips, @"--personality", @"lazy",
            @"--plan", plan);
    assert([cfg[@"behavior"][@"motion"] isEqual:@"subtle"] && [cfg[@"behavior"][@"intervalScale"] isEqual:@1.3]);
    assert([cfg[@"clips"][@"custom-nod"][@"weight"] intValue] == 7);
    assert([cfg[@"clips"][@"custom-nod"][@"cooldownSeconds"] intValue] == 42);
    CheckImage(Join(out, @"custom-nod.gif"), 296, 336, 2, @[ @120, @240 ]);
    NSString *idle = Dir(@"still");
    Fixture(Join(idle, @"idle.png"), 1, 1, NO, NO);
    Write(Join(idle, @"clips.json"), @{@"idle" : @[ @1320 ]});
    Run(@"build", Sample, Join(Work, @"still-out"), @"--clips", idle, @"--smooth");
    CheckImage(Join(Work, @"still-out/sizes.png"), 592, 522, 1, nil);
    Reject(@"build", Sample, Join(Work, @"bad"), @"--clips", idle, @"--blink", @"2", @"1");
    for (id spec in @[
             @{@"../oops" : @[ @120 ]},
             @{@"layers" : @[ @120 ]},
             @{@"resume" : @[ @120 ]},
             @{@"yawn" : @{@"durationsMs" : @[ @100 ], @"weight" : @YES}},
             @{@"stretch" : @[ @39 ]},
             @{@"idle" : @[ @5001 ]},
             @{@"idle" : @[ @120, @120 ]}
         ]) {
        Write(Join(idle, @"clips.json"), spec);
        Reject(@"build", Sample, Join(Work, @"bad"), @"--clips", idle);
        assert(!Exists(Join(Work, @"bad")));
    }
    NSString *add = Dir(@"extra");
    Write(Join(add, @"clips.json"), @{@"nod" : @[ @120, @240 ]});
    Fixture(Join(add, @"nod.png"), 2, 1, NO, NO);
    out = Join(Work, @"extended");
    NSDictionary *extended = Run(@"extend", Sample, out, @"--clips", add);
    assert([extended[@"pixelBudget"][@"used"] integerValue] ==
           [Run(@"budget", Sample)[@"pixelBudget"][@"used"] integerValue] + 2 * 24 * 26);
    for (NSString *file in @[ @"spritesheet.webp", @"sleep.png", @"layers.png", @"stretch.png" ])
        assert([Read(Join(out, file)) isEqual:Read(Join(Sample, file))]);
    NSDictionary *old = JSON(Join(Sample, @"cc-pet.json"));
    assert([JSON(Join(out, @"cc-pet.json"))[@"idleLayers"] isEqual:old[@"idleLayers"]]);
    NSString *repaired = Join(Work, @"repaired");
    Reject(@"extend", out, repaired, @"--clips", add);
    Write(Join(add, @"clips.json"), @{@"nod" : @[ @210, @320 ]});
    NSMutableDictionary *legacy = JSON(Join(out, @"cc-pet.json")).mutableCopy;
    legacy[@"behavior"] = @{@"scan": @0, @"rigid": @1};
    Write(Join(out, @"cc-pet.json"), legacy);
    NSDictionary *fixed = Run(@"repair", out, repaired, @"--clips", add, @"--sheet", Join(Sample, @"spritesheet.webp"));
    assert([fixed[@"pixelBudget"] isEqual:extended[@"pixelBudget"]]);
    NSDictionary *flags = JSON(Join(repaired, @"cc-pet.json"))[@"behavior"];
    assert(flags[@"scan"] == (__bridge id)kCFBooleanFalse && flags[@"rigid"] == (__bridge id)kCFBooleanTrue);
    assert([JSON(Join(repaired, @"cc-pet.json"))[@"clips"][@"nod"][@"durationsMs"] isEqual:(@[ @210, @320 ])]);
    Reject(@"repair", out, Join(Work, @"bad"), @"--sheet", Join(Work, @"jump.png"));
}

static void TestBudget(void) {
    NSString *clips = Dir(@"large-clips"), *out = Join(Work, @"near-limit");
    NSArray *times = @[ @100, @100, @100, @100 ];
    SizedFixture(Join(clips, @"a.png"), 4, 1, NO, NO, 136);
    Write(Join(clips, @"b.png"), Read(Join(clips, @"a.png")));
    Write(Join(clips, @"clips.json"), @{@"a": times, @"b": times});
    NSDictionary *budget = Run(@"build", Sample, out, @"--clips", clips)[@"pixelBudget"];
    NSUInteger used = 8 * 1632 * 1768;
    assert([budget[@"used"] unsignedIntegerValue] == used && [budget[@"nearLimit"] boolValue]);
    assert([budget[@"remaining"] unsignedIntegerValue] == 24000000 - used);
    assert([budget[@"exceedsLegacyLimit"] boolValue]);
    assert([budget isEqual:JSON(Join(out, @"idle-review.json"))[@"pixelBudget"]]);
    assert([budget isEqual:Run(@"budget", out)[@"pixelBudget"]]);
    assert([budget isEqual:Run(@"install", out)[@"pixelBudget"]]);
    NSString *bad = Join(Work, @"over-limit");
    Write(Join(clips, @"c.png"), Read(Join(clips, @"a.png")));
    Write(Join(clips, @"clips.json"), @{@"c": times});
    assert([Reject(@"extend", out, bad, @"--clips", clips) containsString:@"pixel budget"] && !Exists(bad));
    SizedFixture(Join(clips, @"c.png"), 5, 1, NO, NO, 136);
    Write(Join(clips, @"clips.json"), @{@"c": @[ @100, @100, @100, @100, @100 ]});
    assert([Reject(@"build", Sample, bad, @"--clips", clips) containsString:@"pixel budget"] && !Exists(bad));
}

static void TestInstallation(void) {
    NSString *pet = Join(Home, @".cc-pets/pets/墨团");
    assert([NSFileManager.defaultManager createDirectoryAtPath:pet
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:NULL]);
    NSString *sprite = Join(pet, @"spritesheet.png"), *note = Join(pet, @".custom");
    Fixture(sprite, 8, 9, NO, NO);
    NSData *raw = Read(sprite);
    Write(note, [@"notes" dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *package = Join(Work, @"replace");
    Run(@"build", pet, package, @"--smooth");
    NSDictionary *installed = Run(@"install", package);
    assert([installed[@"installed"] hasSuffix:@"/墨团-HD"] && Exists(note));
    assert(![installed[@"files"] containsObject:@"preview.gif"]);
    Reject(@"install", package);
    Reject(@"install", package, @"../unsafe");
    Reject(@"install", package, @"Other", @"--mode", @"replace");
    Write(sprite, [@"modified" dataUsingEncoding:NSUTF8StringEncoding]);
    Reject(@"install", package, @"--mode", @"replace");
    Write(sprite, raw);
    installed = Run(@"install", package, @"--mode", @"replace");
    assert(Exists(Join(installed[@"backup"], @".custom")) && !Exists(note));
    assert(Exists(Join(pet, @"cc-pet.json")));
    NSDictionary *again = Run(@"install", package, @"--mode", @"replace");
    assert(![again[@"backup"] isEqual:installed[@"backup"]]);
    Write(Join(package, @"spritesheet.png"), [@"broken" dataUsingEncoding:NSUTF8StringEncoding]);
    Reject(@"install", package, @"--mode", @"replace");
    assert([Read(sprite) isEqual:raw]);
    NSString *backup = Join(Work, @"rollback");
    assert(!CCPetsStudioPublish(Join(Work, @"missing-stage"), pet, backup, NULL));
    assert(Exists(sprite) && !Exists(backup));
    NSString *legacy = Dir(@"legacy");
    for (NSString *file in @[ @"pet.json", @"cc-pet.json", @"spritesheet.png" ])
        Write(Join(legacy, file), Read(Join(pet, file)));
    assert([Run(@"install", legacy, @"Old")[@"installed"] hasSuffix:@"/Old-HD"]);
    assert([NSFileManager.defaultManager createSymbolicLinkAtPath:Join(Home, @".cc-pets/pets/Old")
                                              withDestinationPath:pet
                                                            error:NULL]);
    Reject(@"install", legacy, @"Old", @"--mode", @"replace");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc == 4);
        Binary = @(argv[1]);
        Sample = @(argv[2]);
        Home = @(argv[3]);
        assert(Binary.isAbsolutePath && Sample.isAbsolutePath && Home.isAbsolutePath);
        TestWorkspaces();
        TestRows();
        TestMotion();
        TestPlanCoverage();
        TestClips();
        TestBudget();
        TestInstallation();
        puts("Native Studio CLI passed: workspace, inspect, plan, build, extend, repair, install and rollback");
    }
    return 0;
}
