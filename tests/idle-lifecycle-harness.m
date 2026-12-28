#import "CCPetsAppDelegate+Private.h"
#import "CCPetsPetCatalog.h"
#import "CCPetsFrameStore.h"
#import "QuotaDashboardView+Private.h"
#import <assert.h>
#import <sys/wait.h>
#import <util.h>

// Exercise the same client registration and terminal checks as the running app.
// The test shell supplies a private state directory and an empty home.
static void Write(NSString *text, NSString *path) {
    assert([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}

static BOOL WaitUntil(BOOL (^ready)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:4];
    while (!ready() && limit.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    }
    return ready();
}

@interface TestDashboard : QuotaDashboardView
@property NSRect invalidated;
@property BOOL fullRefresh;
@property NSUInteger layouts;
@end
@implementation TestDashboard
- (void)refreshQuotaCardLayout { self.layouts++; }
- (void)setNeedsDisplay:(BOOL)needsDisplay { self.fullRefresh = needsDisplay; }
- (void)setNeedsDisplayInRect:(NSRect)rect { self.invalidated = rect; }
@end

@interface TestDashboardHost : AppDelegate
@property NSUInteger positions;
@end
@implementation TestDashboardHost
- (BOOL)petVisible { return YES; }
- (BOOL)shouldRefreshUsageForDashboard { return NO; }
- (void)positionQuotaDashboard { self.positions++; }
@end

// Exercise the visible-panel path without opening a real window.
@interface TestQuotaPanel : NSObject
@property(getter=isVisible) BOOL visible;
@end
@implementation TestQuotaPanel
- (void)orderFrontRegardless { self.visible = YES; }
- (void)orderOut:(id)sender { self.visible = NO; }
- (NSRect)frame { return NSZeroRect; }
- (void)setFrame:(NSRect)frame display:(BOOL)flag {}
- (NSView *)contentView { return nil; }
@end

static void CheckClock(void) {
    TestDashboard *view = [[TestDashboard alloc] initWithFrame:NSMakeRect(0,0,440,340)];
    view.lastCardDrawAt = 120;
    view.invalidated = NSZeroRect;
    [view refreshClockAt:130];
    assert(!NSIsEmptyRect(view.invalidated) && NSMinY(view.invalidated) >= 300);
    view.displayedAge = [view refreshAgeText];
    view.invalidated = NSZeroRect;
    [view refreshClockAt:140];
    assert(NSIsEmptyRect(view.invalidated));
    view.needsDisplay = NO;
    view.usageByProvider = @{@"Codex": @{@"week": @{@"resets_at": @145}}};
    [view refreshClockAt:150];
    assert(view.fullRefresh);

    TestDashboardHost *host = [TestDashboardHost new];
    host.quotaView = view;
    host.quotaPanel = (id)[TestQuotaPanel new];
    [host hideQuotaDashboard];
    assert(view.hidden && !host.quotaClockTimer);
    NSUInteger count = view.layouts;
    for (int i = 0; i < 4; i++) [host resizeQuotaDashboard];
    assert(view.layouts == count);
    for (int i = 0; i < 100; i++) [host updatePocketHover:YES];
    assert(host.positions == 1 && host.pocketHovering);
    assert(!view.hidden && view.layouts == count + 1 && host.quotaClockTimer.valid);
    [host updatePocketHover:NO];
    [host updatePocketHover:YES];
    assert(host.positions == 2 && !view.hidden);
    [host updatePocketHover:NO];
    [host hideQuotaDashboardIfNeeded];
    assert(view.hidden && !host.quotaClockTimer && !host.systemMetricsTimer);
    [host.usageTimer invalidate];

    view.hidden = NO;
    view.systemTemperatureEnabled = YES;
    view.systemTemperatureCelsius = @79.6;
    view.displayedMetrics = [view systemMetrics];
    view.invalidated = NSZeroRect;
    view.systemTemperatureCelsius = @79.9;
    [view invalidateMetricsRow];
    assert(NSIsEmptyRect(view.invalidated));
    // Both readings display 80°C, but only the latter uses the warning color.
    view.systemTemperatureCelsius = @80.1;
    [view invalidateMetricsRow];
    assert(!NSIsEmptyRect(view.invalidated));
}

static void CheckBridge(AppDelegate *app, NSString *root) {
    NSString *bridge = [root stringByAppendingPathComponent:@"bridge"];
    assert([bridge isEqual:CCBridgeHomeDirectory()]);
    NSFileManager *fm = NSFileManager.defaultManager;
    assert([fm createDirectoryAtPath:bridge withIntermediateDirectories:YES attributes:nil error:NULL]);
    Write(@"", [bridge stringByAppendingPathComponent:@"bridge-enabled"]);
    NSString *sent = [CCBridgeStateDirectory() stringByAppendingPathComponent:@"sent"];
    assert([fm createDirectoryAtPath:CCBridgeStateDirectory() withIntermediateDirectories:YES attributes:nil error:NULL]);
    app.bridgeNotifiedAt = DBL_MAX;
    [app refreshBridgeState:nil];
    assert([fm createDirectoryAtPath:sent withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *path = [sent stringByAppendingPathComponent:@"example.json"];
    NSDictionary *entry = @{@"id": @"example", @"status": @"delivered",
        @"updatedAt": @(NSDate.date.timeIntervalSince1970 * 1000),
        @"from": @{@"name": @"a", @"session": @"one"}, @"to": @{@"name": @"b", @"session": @"two"}};
    assert([[NSJSONSerialization dataWithJSONObject:entry options:0 error:NULL] writeToFile:path atomically:YES]);
    assert(WaitUntil(^BOOL{ return app.bridgeRecentDeliveries.count == 1; }));
    // An unchanged timer tick should reuse the session snapshot. A manual refresh must reconcile it.
    NSDictionary *snapshot = app.bridgeSessions;
    NSTimer *tick = [NSTimer timerWithTimeInterval:3 repeats:NO block:^(NSTimer *timer) {}];
    [app refreshBridgeState:tick];
    assert(snapshot == app.bridgeSessions);
    assert([fm moveItemAtPath:path toPath:[root stringByAppendingPathComponent:@"archived"] error:NULL]);
    assert(WaitUntil(^BOOL{ return !app.bridgeRecentDeliveries.count; }));
    app.bridgeMonitor = nil;
}

static void CheckWorktreeLabel(void) {
    for (NSString *suffix in @[@"cc-pets", @"payroll-preparation", @"cc pets", @"项目_开发"]) {
        NSString *name = [@"long-workspace-directory-" stringByAppendingString:suffix];
        NSString *expected = [@"…" stringByAppendingString:suffix];
        NSTextField *label = [NSClassFromString(@"CCPetsWorktreeLabel") labelWithString:name];
        label.font = [NSFont systemFontOfSize:12];
        [label setValue:name forKey:@"fullName"];
        CGFloat width = ceil([expected sizeWithAttributes:@{NSFontAttributeName: label.font}].width) + 6;
        [label setFrameSize:NSMakeSize(width, 18)];
        [label layoutSubtreeIfNeeded];
        assert([label.stringValue isEqual:expected]);
        [label setFrameSize:NSMakeSize(500, 18)];
        [label layoutSubtreeIfNeeded];
        assert([label.stringValue isEqual:name]);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSImage *preview = CCPetsInstalledPetPreview(@(argv[1]), 9);
        assert(preview.size.height == 144 && preview.size.width == 8 * 133);
        assert(PreparePetFrames(@(argv[1]), 9));
        CGImageRef strip = CopyCachedIdleStrip(@(argv[1]), [NSData dataWithContentsOfFile:@(argv[1])], 9, 144);
        assert(strip && CGImageGetWidth(strip) == 8 * 133 && CGImageGetHeight(strip) == 144);
        CGImageRelease(strip);
        CheckClock();
        CheckWorktreeLabel();
        NSString *root = NSProcessInfo.processInfo.environment[@"CC_PETS_STATE_DIR"];
        assert(root.length && [root isEqual:PetStateDirectory()]);
        NSString *home = NSProcessInfo.processInfo.environment[@"HOME"];
        assert([home isEqual:[root stringByAppendingPathComponent:@"home"]]);
        NSString *blocked = [home stringByAppendingPathComponent:@".cc-pets"];
        Write(@"not a directory", blocked);
        NSString *clients = [root stringByAppendingPathComponent:
            [NSString stringWithFormat:@"cc-pets-%u-clients", getuid()]];
        assert([NSFileManager.defaultManager createDirectoryAtPath:clients
            withIntermediateDirectories:YES attributes:nil error:NULL]);
        AppDelegate *app = [AppDelegate new];
        app.quotaView = [QuotaDashboardView new];
        app.agentSessionRecords = [NSMutableDictionary dictionary];
        app.approvalBadgeView = [CCPetsApprovalBadgeView new];
        int master;
        char name[256], ready;
        pid_t pid = forkpty(&master, name, NULL, NULL);
        if (!pid) {
            write(STDOUT_FILENO, "x", 1);
            char byte;
            read(STDIN_FILENO, &byte, 1);
            _exit(0);
        }
        assert(pid > 0 && read(master, &ready, 1) == 1);
        NSString *path = [clients stringByAppendingPathComponent:@(pid).stringValue];
        NSString *tty = @(name).lastPathComponent;
        [app refreshClientLifecycle:nil];
        Write(@"Codex\n", path);
        assert(WaitUntil(^BOOL{ return app.liveClientCount == 1; }));
        assert(app.liveClientCount == 1 && [app.liveUnscopedClientProviders containsObject:@"Codex"]);
        for (NSString *profile in @[@"one", @"two"]) {
            Write([NSString stringWithFormat:@"Codex\n%@\n%@\n", tty, profile], path);
            [app refreshClientLifecycle:nil];
            assert(app.liveClientCount == 1 && [app.liveClientProfileIDs containsObject:profile]);
            id cached = app.clientRegistrations[path.lastPathComponent];
            [app refreshClientLifecycle:nil];
            assert(app.clientRegistrations[path.lastPathComponent] == cached);
            assert(!app.lifecycleLiveRecords);
        }

        for (NSString *profile in @[@"one", @"two"]) {
            [app.agentSessionRecords removeAllObjects];
            app.agentSessionRecords[profile] = @{@"provider": @"Codex", @"profileId": profile,
                @"state": @"approval", @"timestamp": @(NSDate.date.timeIntervalSince1970)};
            [app refreshClientLifecycle:nil];
            assert([app.menuBarStatusSnapshot[@"approvals"] intValue] == 1);
            assert([app.quotaView.pendingApprovalProfileIDs isEqual:[NSSet setWithObject:profile]]);
        }
        Write(@"Codex\ntty-invalid\n", path);
        [app refreshClientLifecycle:nil];
        assert(!app.liveClientCount && !app.clientRegistrations.count);
        Write([NSString stringWithFormat:@"Codex\n%@\n", tty], path);
        [app refreshClientLifecycle:nil];
        assert(app.liveClientCount == 1);
        close(master);
        waitpid(pid, NULL, 0);
        assert(WaitUntil(^BOOL{ return app.liveClientCount == 0; }));
        assert(!app.liveClientCount && !app.clientRegistrations.count);

        // A persistent directory error must not cause a full discovery on every tick.
        [app refreshDetectedProviders];
        NSTimeInterval retry = app.nextProviderDiscovery;
        [app refreshDetectedProviders];
        assert(app.nextProviderDiscovery == retry);
        assert([NSFileManager.defaultManager moveItemAtPath:blocked toPath:
            [home stringByAppendingPathComponent:@"blocked"] error:NULL]);
        assert([NSFileManager.defaultManager createDirectoryAtPath:blocked
            withIntermediateDirectories:NO attributes:nil error:NULL]);
        Write(@"{\"schemaVersion\":1,\"profiles\":[]}", CCPetsProfilesPath());
        [app refreshDetectedProviders];
        assert(app.detectedProfileRevision.count == 5);
        CheckBridge(app, root);
        puts("Client and Bridge events, approvals, profile cache, dashboard and preview checks passed");
    }
}
