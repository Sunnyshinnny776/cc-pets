#import "CCPetsFrameStore.h"
// Standalone PetView benchmark. Never starts the app delegate or writes user preferences.
#import "PetView+Private.h"
#import "CCPetsImageLoader.h"
#import "CCPetsPetSize.h"
#import <libproc.h>
#import <sys/resource.h>

const NSTimeInterval PetFrameInterval = 0.22;
@interface PetView (Benchmark)
- (void)updateFrameTimer;
- (void)stopLookTracking;
- (void)nextFrame:(NSTimer *)timer;
@end

@interface MeasuredPet : PetView
@property NSUInteger ticks, draws;
@end
@implementation MeasuredPet
- (void)nextFrame:(NSTimer *)timer {
    self.ticks++;
    if (getenv("CC_PETS_EVICT_TEST")) [self.cellCache removeAllObjects];
    [super nextFrame:timer];
}
- (void)updateLayer {
    self.draws++;
    [super updateLayer];
}
@end

typedef struct {
    double wall, cpu, footprint, peak;
    uint64_t wakeups, energy;
    NSUInteger ticks, draws;
} Reading;

static Reading Read(MeasuredPet *view) {
    struct rusage usage = {0};
    struct rusage_info_v6 info = {0};
    if (getrusage(RUSAGE_SELF, &usage) != 0 ||
        (proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&info) &&
         proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info))) {
        perror("rusage");
        exit(1);
    }
    return (Reading){CACurrentMediaTime(),
        usage.ru_utime.tv_sec + usage.ru_stime.tv_sec +
        (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6,
        info.ri_phys_footprint/1048576., info.ri_lifetime_max_phys_footprint/1048576.,
        info.ri_interrupt_wkups, info.ri_energy_nj, view.ticks, view.draws};
}

static void Pump(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (until.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            if (![NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:until]) break;
        }
    }
}

static void Report(const char *stage, Reading base, Reading start, MeasuredPet *view) {
    Reading end = Read(view);
    double elapsed = end.wall-start.wall;
    printf("%s,%.3f,%.3f,%.2f,%.2f,%.2f,%.2f,%lu,%lu,", stage, elapsed,
        (end.cpu-start.cpu)*100/elapsed, end.footprint, end.footprint-base.footprint,
        end.peak, (end.wakeups-start.wakeups)/elapsed,
        (unsigned long)(end.ticks-start.ticks), (unsigned long)(end.draws-start.draws));
    if (end.energy > start.energy) printf("%.3f", (end.energy-start.energy)/1e6/elapsed);
    else printf("n/a");
    puts("");
    fflush(stdout);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4) return 2;
        NSString *path = @(argv[1]);
        NSInteger rows = atoi(argv[2]);
        double seconds = atof(argv[3]);
        if ((rows != 9 && rows != 11) || !(seconds >= 1 && seconds <= 3600)) return 2;
        if (getenv("CC_PETS_PREPARE_FRAMES")) return PreparePetFrames(path, rows) ? 0 : 1;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSWindow *host = [[NSWindow alloc] initWithContentRect:NSMakeRect(-10000,-10000,144,150)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        host.excludedFromWindowsMenu = YES;
        host.ignoresMouseEvents = YES;
        host.opaque = NO;
        host.backgroundColor = NSColor.clearColor;
        [host orderFrontRegardless];
        Pump(0.5);
        puts("phase,seconds,cpu_pct,phys_mib,added_mib,peak_mib,interrupts_s,ticks,draws,process_mw");
        Reading base = Read(nil);
        MeasuredPet *view;
        @autoreleasepool {
            NSImage *sheet = LoadPetPlaybackImage(path, CCPetsPetDecodeCellSize(), rows);
            if (!sheet) return 1;
            view = [[MeasuredPet alloc] initWithFrame:NSMakeRect(0,0,144,150)
                sheet:sheet rowCount:rows spritePath:path];
            host.contentView = view;
            view.lastActivityTime = CFAbsoluteTimeGetCurrent();
            view.microCountdown = NSIntegerMax;
            [view stopLookTracking];
            [view displayIfNeeded];
            [CATransaction flush];
        }
        Report("load", base, base, view);
        fprintf(stderr, "%s  scale=%.1f  layers=%lu  clips=%lu\n",
            path.UTF8String, host.backingScaleFactor, (unsigned long)view.enhancement.idleLayers.count,
            (unsigned long)view.enhancement.clips.count);
        Pump(1.6);
        Reading start = Read(view);
        Pump(seconds);
        Report("idle", base, start, view);

        view.lowPowerMode = YES;
        [view updateFrameTimer];
        [view updateLayer];
        start = Read(view);
        Pump(seconds);
        Report("low-power", base, start, view);
        view.lowPowerMode = NO;
        [view updateFrameTimer];
        start = Read(view);
        [view playRow:7 throughFrame:5 oneShot:NO];
        Pump(seconds);
        Report("action", base, start, view);
        start = Read(view);
        Pump(seconds);
        Report("warm-action", base, start, view);
        if (getenv("CC_PETS_EVICT_TEST")) {
            [view handleAgentEvent:@"UserPromptSubmit" tool:nil failed:NO];
            Pump(1.6);
            start = Read(view);
            Pump(seconds);
            Report("thinking", base, start, view);
            start = Read(view);
            for (int i = 0; i < 16; i++) {
                [view handleAgentEvent:i%2 ? @"UserPromptSubmit" : @"PreToolUse" tool:@"Edit" failed:NO];
                Pump(0.27);
            }
            Report("switches", base, start, view);
            [view resetAgentToIdle];
        }
        [view playRow:0 throughFrame:5 oneShot:NO];
        if (view.enhancement.idleActions.count) {
            // Exercise the actual random-action path, selecting one eligible strip at a time.
            view.microBehaviorTable = @[];
            for (int pass = 0; pass < 2; pass++) {
                start = Read(view);
                for (NSString *name in view.enhancement.idleActions) {
                    @autoreleasepool {
                        for (NSString *other in view.enhancement.idleActions)
                            view.nextActionTimes[other] = @(DBL_MAX);
                        [view.nextActionTimes removeObjectForKey:name];
                        [view startMicroBehavior];
                        Pump(0.35);
                        if (!view.nextActionTimes[name]) {
                            fprintf(stderr, "Clip did not start in time: %s\n", name.UTF8String);
                            return 1;
                        }
                        [view stopClip];
                    }
                }
                Report(pass ? "warm-clips" : "clips", base, start, view);
            }
        }
        if (view.enhancement.clips[@"sleep"]) {
            if (![view playClip:@"sleep"]) return 1;
            Pump(0.6);
            start = Read(view);
            Pump(seconds);
            Report("sleep", base, start, view);
            [view stopClip];
            [view playRow:7 throughFrame:5 oneShot:NO];
            start = Read(view);
            Pump(0.6);
            if (view.ticks == start.ticks) return 1;
            [view playRow:0 throughFrame:5 oneShot:NO];
        }
        [host orderOut:nil];
        view.animationSuspended = YES;
        Pump(0.5);
        start = Read(view);
        Pump(seconds);
        Report("hidden", base, start, view);
        if (view.ticks != start.ticks || view.frameTimer.valid) return 1;
    }
    return 0;
}
