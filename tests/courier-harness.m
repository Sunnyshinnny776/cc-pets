// 小信使的窗口生命周期。
//   courier-test <sheet>                 断言
//   courier-test <sheet> snapshot <png>  画出合并与加派的分镜，供人工查看
//   courier-test <sheet> measure <seconds>  本进程在无信使、1 只、3 只时的 CPU 与内存
#import "PetView+Private.h"
#import <libproc.h>
#import <sys/resource.h>
#import "CCPetsCourier.h"
#import "CCPetsImageLoader.h"
#import "CCPetsFrameStore.h"
#import "CCPetsPetSize.h"

const NSTimeInterval PetFrameInterval = 0.22;
static BOOL ok = YES;
static void Check(BOOL condition, NSString *message) {
    if (condition) return;
    NSLog(@"失败：%@", message);
    ok = NO;
}
static void Pump(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (until.timeIntervalSinceNow > 0)
        @autoreleasepool { [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:until]; }
}
// 帧在后台生成，第一次送信要等一下才出发。返回等了多少秒。
static double WaitForCourier(CCPetsCourier *courier) {
    CFTimeInterval began = CACurrentMediaTime();
    while (!courier.panels.count && CACurrentMediaTime() < began + 5) Pump(0.005);
    return CACurrentMediaTime() - began;
}
static void TestCourier(PetView *view, NSString *path) {
    // 测试窗口在屏幕外，离场路程取最短值：1 封约 1.8 秒跑完，5 封约 2.2 秒。
    CCPetsCourier *courier = [[CCPetsCourier alloc] initWithPetView:view spritePath:path];
    NSRect pet = view.window.frame;
    NSPoint icon = NSMakePoint(NSMaxX(pet) + 60, NSMaxY(pet) + 40);
    CCPetsCourierTarget target = ^{ return [NSValue valueWithPoint:icon]; };
    Check(!courier.panels.count, @"没送信时不应有窗口");
    Check(![courier deliverLetters:0 target:nil landed:nil], @"没有信就不跑");

    Check([courier deliverLetters:1 target:target landed:nil], @"应能送信");
    Check([courier deliverLetters:2 target:target landed:nil], @"生成帧期间又来的信也应接下");
    WaitForCourier(courier);
    Check([courier.letterCounts isEqual:@[@3]], @"等待期间的信应由同一只带来");
    [courier cancel];
    [courier deliverLetters:1 target:target landed:nil];
    NSPanel *first = courier.panels.firstObject;
    Check(NSPointInRect(icon, first.frame), @"窗口应容纳信的落点");
    Check(first.ignoresMouseEvents && first.parentWindow == view.window, @"窗口应点击穿透并跟随桌宠");
    Pump(0.6);
    [courier deliverLetters:4 target:target landed:nil];
    Check([courier.letterCounts isEqual:@[@5]], @"抬手前来的信应交给同一只，且不限三封");
    Pump(0.6);
    [courier deliverLetters:2 target:target landed:nil];
    Check([courier.letterCounts isEqual:(@[@5, @2])], @"抬手后来的信应另派一只");
    [courier deliverLetters:1 target:target landed:nil];
    Check([courier.letterCounts isEqual:(@[@5, @3])], @"再来的信应交给最新的一只");
    Pump(0.8);
    Check(courier.panels.firstObject == first, @"加过信的一趟应延后结束，不被原来的回调提前收掉");
    Pump(0.4);
    Check([courier.letterCounts isEqual:@[@3]], @"第一只离场时不应带走第二只");
    Pump(2.0);
    Check(!courier.panels.count, @"全部送达后应收掉窗口");

    [courier deliverLetters:50 target:nil landed:nil];
    Check([courier.letterCounts isEqual:@[@20]], @"一只最多连抛二十封");
    Pump(1.1);
    [courier deliverLetters:1 target:nil landed:nil];
    Check(courier.panels.count == 2, @"应有两只在场");
    [courier cancel];
    Check(!courier.panels.count && !view.window.childWindows.count, @"取消应立即释放全部窗口");
    Pump(1);
    [courier deliverLetters:1 target:nil landed:nil];
    Pump(1.2);
    Check(courier.panels.count == 1, @"取消前排的回调不应关掉新的一趟");
    Pump(1);
    Check(!courier.panels.count, @"结束后应收掉窗口");

    // 落点：抬手时重新确认，出发后才出现的图标也要能飞到；落点没变就不动窗口。
    __block NSValue *moving = nil;
    __block int asked = 0;
    CCPetsCourierTarget changing = ^{ asked++; return moving; };
    [courier deliverLetters:1 target:changing landed:nil];
    NSRect before = courier.panels.firstObject.frame;
    NSPoint far = NSMakePoint(NSMaxX(pet) + 60, NSMaxY(pet) + 200);
    Check(!NSPointInRect(far, before), @"测试落点应在原窗口之外");
    moving = [NSValue valueWithPoint:far];
    Pump(1.1);
    Check(asked == 2, @"应在出发和抬手时各取一次落点");
    Check(NSPointInRect(far, courier.panels.firstObject.frame), @"状态卡途中展开时，窗口应扩到新落点");
    [courier cancel];
    [courier deliverLetters:1 target:target landed:nil];
    before = courier.panels.firstObject.frame;
    Pump(1.1);
    Check(NSEqualRects(before, courier.panels.firstObject.frame), @"落点没变时窗口不应变化");
    [courier cancel];

    // 角标跟着第一封信到达才亮：每批只回调一次，不能派或中途收掉时立即回调。
    __block int landings = 0;
    dispatch_block_t landed = ^{ landings++; };
    [courier deliverLetters:1 target:target landed:landed];
    [courier deliverLetters:2 target:target landed:landed];
    Pump(1.4);
    Check(landings == 0, @"信还在路上时不应回调");
    Pump(0.8);
    Check(landings == 2 && !courier.panels.count, @"信到达后每批各回调一次，收尾时不重复");
    [courier deliverLetters:1 target:target landed:landed];
    [courier cancel];
    Check(landings == 3, @"中途收掉应立即回调");
    view.animationSuspended = YES;
    [courier deliverLetters:1 target:target landed:landed];
    view.animationSuspended = NO;
    Check(landings == 4, @"派不出信使应立即回调");

    // 帧缓存：换宠物、取消都不影响，换尺寸重新生成，明确释放才清空。
    NSArray *frames = courier.cachedFrames;
    Check(frames.count == 20, @"应缓存两个方向的跑步和挥手，取消后仍保留");
    NSImage *sheet = view.sheet;
    view.sheet = [[NSImage alloc] initWithSize:sheet.size];
    [courier deliverLetters:1 target:nil landed:nil];
    Check(courier.panels.count == 1 && [courier.cachedFrames isEqual:frames], @"换宠物后应立即用同一批帧出发");
    view.sheet = sheet;
    [courier cancel];
    NSSize original = view.frame.size;
    [view setFrameSize:NSMakeSize(original.width * 1.25, original.height * 1.25)];
    [courier deliverLetters:1 target:nil landed:nil];
    WaitForCourier(courier);
    Check(courier.panels.count == 1 && courier.cachedFrames.firstObject != frames.firstObject, @"桌宠尺寸变化后应重新生成");
    [view setFrameSize:original];
    [courier cancel];
    [courier releaseFrames];
    Check(!courier.cachedFrames.count, @"关掉开关应释放帧");
    [courier deliverLetters:1 target:nil landed:landed];
    [courier cancel];
    Check(landings == 5, @"等待生成帧时取消也应回调");
    [courier releaseFrames];
    Pump(0.6);
    Check(!courier.panels.count && !courier.cachedFrames.count, @"生成途中关掉，生成好后不应再出发或留下帧");
    CCPetsCourier *broken = [[CCPetsCourier alloc] initWithPetView:view spritePath:@"/nonexistent"];
    [broken deliverLetters:1 target:nil landed:landed];
    Pump(0.2);
    Check(!broken.panels.count && landings == 6, @"素材缺失时应安静放弃");

    view.reduceMotion = YES;
    Check(![courier deliverLetters:1 target:nil landed:nil], @"减弱动态效果时不跑动");
    view.reduceMotion = NO;
    view.animationSuspended = YES;
    Check(![courier deliverLetters:1 target:nil landed:nil], @"桌宠隐藏或睡眠时不送信");
    view.animationSuspended = NO;
}
static void Measure(PetView *view, NSString *path, double seconds) {
    CCPetsCourier *courier = [[CCPetsCourier alloc] initWithPetView:view spritePath:path];
    [courier deliverLetters:1 target:nil landed:nil];
    printf("首次加载 %.0f ms，", WaitForCourier(courier) * 1000);
    [courier cancel];
    [courier releaseFrames];
    [courier deliverLetters:1 target:nil landed:nil];
    printf("再次加载 %.0f ms\n", WaitForCourier(courier) * 1000);
    [courier cancel];
    // 0 是基线；其余按间隔不停派信使，2.6 秒一只互不重叠，1.05 秒一只且每只 5 封是最密的情况。
    const double intervals[] = {0, 2.6, 1.05, 0};
    const int letters[] = {0, 1, 5, 0};
    for (int round = 0; round < 4; round++) {
        NSUInteger peak = 0;
        double memory = 0;
        struct rusage_info_v4 after;
        struct rusage a, b;
        getrusage(RUSAGE_SELF, &a);
        CFTimeInterval began = CACurrentMediaTime(), next = began;
        while (CACurrentMediaTime() < began + seconds) {
            if (intervals[round] && CACurrentMediaTime() >= next) {
                [courier deliverLetters:letters[round] target:nil landed:nil];
                next += intervals[round];
            }
            Pump(0.05);
            peak = MAX(peak, courier.panels.count);
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&after);
            memory = MAX(memory, after.ri_phys_footprint / 1048576.0);
        }
        getrusage(RUSAGE_SELF, &b);
        double cpu = (b.ru_utime.tv_sec - a.ru_utime.tv_sec) + (b.ru_utime.tv_usec - a.ru_utime.tv_usec) / 1e6
            + (b.ru_stime.tv_sec - a.ru_stime.tv_sec) + (b.ru_stime.tv_usec - a.ru_stime.tv_usec) / 1e6;
        printf("同时在场 %lu 只：CPU %.2f%%，内存峰值 %.1f MB\n", (unsigned long)peak,
            cpu / (CACurrentMediaTime() - began) * 100, memory);
        [courier cancel];
        Pump(1);
    }
}

// 每行是一个时刻，左深右浅。圆点代表状态卡图标。
static void Snapshot(PetView *view, NSString *path, NSString *output) {
    CCPetsCourier *courier = [[CCPetsCourier alloc] initWithPetView:view spritePath:path];
    NSArray *moments = @[@0.95, @1.35, @1.8, @1.95, @2.1, @2.25, @2.4, @2.7, @3.1];
    CGFloat scale = 1.5, width = 560, height = 300;
    NSUInteger rows = moments.count;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width * 2 * scale, height * rows * scale, 8, 0,
        space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextScaleCTM(context, scale, scale);
    NSRect pet = view.window.frame;
    NSPoint icon = NSMakePoint(NSMidX(pet) + 85, NSMaxY(pet) + 60);
    // 先来 1 封，0.6 秒又来 4 封（合并），1.05 秒再来 2 封（加派）。
    CCPetsCourierTarget target = ^{ return [NSValue valueWithPoint:icon]; };
    [courier deliverLetters:1 target:target landed:nil];
    WaitForCourier(courier);
    NSTimeInterval started = CACurrentMediaTime();
    for (NSArray *more in @[@[@0.6, @4], @[@1.05, @2]])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([more[0] doubleValue] * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ [courier deliverLetters:[more[1] unsignedIntegerValue] target:target landed:nil]; });
    for (NSUInteger row = 0; row < rows; row++) {
        Pump(MAX(0.01, started + [moments[row] doubleValue] - CACurrentMediaTime()));
        for (int column = 0; column < 2; column++) {
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, column * width, (rows - 1 - row) * height);
            CGContextSetGrayFillColor(context, column ? 0.93 : 0.09, 1);
            CGContextFillRect(context, CGRectMake(0, 0, width, height));
            CGContextTranslateCTM(context, width * 0.5 - NSMidX(pet), 12 - NSMinY(pet));
            CGContextSetGrayFillColor(context, 0.5, 1);
            CGContextFillEllipseInRect(context, CGRectMake(icon.x - 17, icon.y - 17, 34, 34));
            NSMutableArray *windows = [NSMutableArray arrayWithObject:view.window];
            [windows addObjectsFromArray:courier.panels];
            for (NSWindow *window in windows) {
                CGContextSaveGState(context);
                CGContextTranslateCTM(context, NSMinX(window.frame), NSMinY(window.frame));
                CALayer *layer = window.contentView.layer;
                [(layer.presentationLayer ?: layer) renderInContext:context];
                CGContextRestoreGState(context);
            }
            CGContextRestoreGState(context);
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    [[[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG
        properties:@{}] writeToFile:output atomically:YES];
    CGImageRelease(image);
    CGContextRelease(context);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) return 2;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *path = @(argv[1]);
        NSImage *sheet = LoadPetPlaybackImage(path, CCPetsPetDecodeCellSize(), 9);
        if (!sheet) return 1;
        NSPanel *host = [[NSPanel alloc] initWithContentRect:argc == 4 ? NSMakeRect(500, 300, 144, 150)
            : NSMakeRect(-10000, -10000, 144, 150)
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        host.opaque = NO;
        host.backgroundColor = NSColor.clearColor;
        PetView *view = [[PetView alloc] initWithFrame:NSMakeRect(0, 0, 144, 150)
            sheet:sheet rowCount:9 spritePath:path];
        host.contentView = view;
        [host orderFrontRegardless];
        Pump(0.3);
        if (argc == 4 && !strcmp(argv[2], "snapshot")) { Snapshot(view, path, @(argv[3])); return 0; }
        view.reduceMotion = NO;
        if (argc == 4 && !strcmp(argv[2], "measure")) { Measure(view, path, atof(argv[3])); return 0; }
        TestCourier(view, path);
        return ok ? 0 : 1;
    }
}
