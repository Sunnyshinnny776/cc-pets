// CC Bridge 开关、消息角标与菜单。
#import "CCPetsRemoteService.h"
#import "CCPetsAppDelegate+Private.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsBridgeSlack.h"
#import "CCPetsSlackConfiguration.h"
#import "CCPetsCLISupport.h"
#import <CoreServices/CoreServices.h>

// 目录树内的消息、回执和会话变更由同一个流合并。stream 和 owner 均在主队列使用。
@interface CCPetsBridgeMonitor : NSObject
@property FSEventStreamRef stream;
@property(weak) AppDelegate *owner;
@property(copy) NSString *root;
@end

static void BridgeChanged(ConstFSEventStreamRef stream, void *context, size_t count,
    void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    CCPetsBridgeMonitor *monitor = (__bridge CCPetsBridgeMonitor *)context;
    AppDelegate *owner = monitor.owner;
    if (owner.bridgeMonitor != monitor) return;
    BOOL refresh = NO;
    NSArray<NSString *> *changed = (__bridge NSArray *)paths;
    for (size_t i = 0; i < count; i++) {
        if (flags[i] & kFSEventStreamEventFlagMustScanSubDirs) {
            owner.bridgeSentStamp = nil;
            refresh = YES;
            break;
        }
        NSString *path = changed[i];
        if (path.length <= monitor.root.length + 1 || ![path hasPrefix:monitor.root]) {
            refresh = YES;
            break;
        }
        NSString *kind = [path substringFromIndex:monitor.root.length + 1].pathComponents.firstObject;
        if ([@[@"sessions", @"sent", @"inbox", @"claimed"] containsObject:kind]) refresh = YES;
    }
    if (refresh) [owner refreshBridgeState:nil];
}

@implementation CCPetsBridgeMonitor
- (instancetype)init {
    if (!(self = [super init])) return nil;
    // 第一次启动时 sent、claimed 等子目录可能尚未创建，直接监听已存在的根。
    _root = CCBridgeStateDirectory().stringByResolvingSymlinksInPath;
    NSArray *paths = @[_root];
    FSEventStreamContext context = {0, (__bridge void *)self, NULL, NULL, NULL};
    _stream = FSEventStreamCreate(NULL, BridgeChanged, &context, (__bridge CFArrayRef)paths,
        kFSEventStreamEventIdSinceNow, 0.5, kFSEventStreamCreateFlagUseCFTypes);
    if (_stream) {
        FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue());
        if (!FSEventStreamStart(_stream)) {
            FSEventStreamInvalidate(_stream);
            FSEventStreamRelease(_stream);
            _stream = NULL;
        }
    }
    return self;
}
- (void)dealloc {
    if (!_stream) return;
    FSEventStreamStop(_stream);
    FSEventStreamInvalidate(_stream);
    FSEventStreamRelease(_stream);
}
@end

@implementation AppDelegate (Bridge)
// 菜单开关 → cc-pets bridge enable / disable / configure。逻辑全在 CLI 里，桌宠只负责调用，
// 命令行与菜单两条路的行为才一致。enable 要跑 claude / codex mcp add，要几秒，所以异步执行；
// 执行期间忽略新的切换，结束后按实际状态刷新（菜单下次打开时现读）。
- (void)runBridgeCommand:(NSArray<NSString *> *)arguments sender:(NSButton *)sender
    successMessage:(NSString *)successMessage {
    NSDictionary<NSString *, NSString *> *locator = CCBridgeCLILocator();
    if (!locator) {
        [self showAlertWithTitle:L(@"Can't Change Bridge Settings")
            message:L(@"The cc-pets command-line tool wasn't found. Run cc-pets install in a terminal, then try again.")];
        [self syncBridgeSwitch:sender];
        return;
    }
    if (self.bridgeCommandRunning) {
        [self syncBridgeSwitch:sender];
        return;
    }
    self.bridgeCommandRunning = YES;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:locator[@"binary"]];
    task.arguments = [@[@"bridge"] arrayByAddingObjectsFromArray:arguments];
    NSMutableDictionary<NSString *, NSString *> *environment =
        [NSProcessInfo.processInfo.environment mutableCopy];
    NSString *existingPath = environment[@"PATH"].length > 0 ? environment[@"PATH"] : @"/usr/bin:/bin:/usr/sbin:/sbin";
    // claude / codex 常装在 nvm 之类的目录里，从 Finder 启动的桌宠 PATH 里没有；
    // 用 cc-pets 上次在终端里运行时记下的 PATH。
    NSString *terminalPath = locator[@"path"];
    environment[@"PATH"] = terminalPath.length > 0 ? [NSString stringWithFormat:@"%@:%@", terminalPath, existingPath] : existingPath;
    task.environment = environment;
    NSPipe *output = [NSPipe pipe];
    task.standardOutput = output;
    task.standardError = output;
    __weak typeof(self) weakSelf = self;
    task.terminationHandler = ^(NSTask *finished) {
        NSData *data = [output.fileHandleForReading readDataToEndOfFile];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.bridgeCommandRunning = NO;
            [strongSelf refreshBridgeState:nil];
            // 开关 Bridge 会改各账号是否算"已集成"，让打开的多账号页重读。
            [NSNotificationCenter.defaultCenter postNotificationName:CCPetsProfilesDidChangeNotification object:nil];
            if (finished.terminationStatus == EXIT_SUCCESS) {
                if (successMessage.length > 0) {
                    [strongSelf sendNotificationWithTitle:@"CC Bridge" body:successMessage];
                }
                return;
            }
            [strongSelf syncBridgeSwitch:sender];
            NSString *detail = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            [strongSelf showAlertWithTitle:L(@"Bridge Setup Failed")
                message:detail.length > 0 ? detail : L(@"The command failed.")];
        });
    };
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        self.bridgeCommandRunning = NO;
        [self syncBridgeSwitch:sender];
        [self showAlertWithTitle:L(@"Bridge Setup Failed") message:error.localizedDescription];
    }
}
// 与其他菜单开关一致：目标状态按"实际存储的状态取反"算，不信任开关视图自己翻转后的 state——
// 菜单停留期间状态可能已被命令行改过。命令没执行成功时再把开关翻回实际状态。
- (BOOL)currentBridgeStateForSwitch:(NSButton *)sender {
    NSDictionary *options = CCBridgeOptions();
    if (sender.action == @selector(toggleBridgeEnabled:)) return CCBridgeEnabled();
    if (sender.action == @selector(toggleBridgeWake:)) return [options[@"wake"] boolValue];
    if (sender.action == @selector(toggleBridgeEditGuard:)) return [options[@"editGuard"] boolValue];
    if (sender.action == @selector(toggleBridgeTabTitle:)) return [options[@"tabTitle"] boolValue];
    if (sender.action == @selector(toggleBridgeApproval:)) {
        NSSet *tools = [NSSet setWithArray:CCBridgeToolGroup([self bridgeApprovalGroupForTag:sender.tag])];
        BOOL hasAntigravity = CCPetsProfilesForProvider(CCPetsProfileProviderAntigravity).count > 0;
        return tools.count > 0 && [tools isSubsetOfSet:[NSSet setWithArray:options[@"codexApprove"]]] &&
            [tools isSubsetOfSet:[NSSet setWithArray:options[@"claudeAllow"]]] &&
            (!hasAntigravity || [tools isSubsetOfSet:[NSSet setWithArray:options[@"antigravityAllow"]]]);
    }
    return NO;
}
- (void)syncBridgeSwitch:(NSButton *)sender {
    if (!sender) return;
    sender.state = [self currentBridgeStateForSwitch:sender] ? NSControlStateValueOn : NSControlStateValueOff;
}
// 返回目标状态，并先把开关视图摆到目标状态上（命令失败时 syncBridgeSwitch 再翻回来）。
- (BOOL)targetBridgeStateForSwitch:(NSButton *)sender {
    BOOL target = ![self currentBridgeStateForSwitch:sender];
    sender.state = target ? NSControlStateValueOn : NSControlStateValueOff;
    return target;
}
- (NSString *)bridgeApprovalGroupForTag:(NSInteger)tag {
    NSArray<NSString *> *groups = CCBridgeToolGroupNames();
    return tag >= 1 && tag <= (NSInteger)groups.count ? groups[tag - 1] : @"";
}
- (void)toggleBridgeEnabled:(NSButton *)sender {
    BOOL enable = [self targetBridgeStateForSwitch:sender];
    [self runBridgeCommand:@[enable ? @"enable" : @"disable"] sender:sender
        successMessage:enable
            ? L(@"Enabled. Running Codex sessions need a restart and must be trusted in /hooks; Claude sessions get the cc-bridge tools after a restart.")
            : L(@"Disabled. The related hooks and MCP registrations were removed.")];
}
// 菜单上的一个分组同时更新已集成 Agent 各自的工具权限。
- (void)toggleBridgeApproval:(NSButton *)sender {
    NSArray<NSString *> *tools = CCBridgeToolGroup([self bridgeApprovalGroupForTag:sender.tag]);
    if (tools.count == 0) return;
    BOOL allow = [self targetBridgeStateForSwitch:sender];
    NSDictionary *options = CCBridgeOptions();
    NSString *(^apply)(NSArray<NSString *> *) = ^NSString *(NSArray<NSString *> *current) {
        NSMutableOrderedSet<NSString *> *next = [NSMutableOrderedSet orderedSetWithArray:current];
        if (allow) [next addObjectsFromArray:tools]; else [next removeObjectsInArray:tools];
        return [next.array componentsJoinedByString:@","];
    };
    NSMutableArray *command = [@[@"configure",
        [@"--codex-approve=" stringByAppendingString:apply(options[@"codexApprove"])],
        [@"--claude-allow=" stringByAppendingString:apply(options[@"claudeAllow"])]] mutableCopy];
    if (CCPetsProfilesForProvider(CCPetsProfileProviderAntigravity).count > 0) {
        [command addObject:[@"--agy-allow=" stringByAppendingString:apply(options[@"antigravityAllow"])]];
    }
    [self runBridgeCommand:command sender:sender successMessage:nil];
}
- (void)toggleBridgeWake:(NSButton *)sender {
    [self runBridgeCommand:@[@"configure",
        [self targetBridgeStateForSwitch:sender] ? @"--wake=on" : @"--wake=off"] sender:sender successMessage:nil];
}
- (void)toggleBridgeEditGuard:(NSButton *)sender {
    [self runBridgeCommand:@[@"configure",
        [self targetBridgeStateForSwitch:sender] ? @"--edit-guard=on" : @"--edit-guard=off"]
        sender:sender successMessage:nil];
}
- (void)toggleBridgeTabTitle:(NSButton *)sender {
    [self runBridgeCommand:@[@"configure",
        [self targetBridgeStateForSwitch:sender] ? @"--tab-title=on" : @"--tab-title=off"]
        sender:sender successMessage:nil];
}
- (void)toggleBridgeBadge:(NSButton *)sender {
    BOOL enabled = !CCPetsPrefBool(BridgeBadgeEnabledKey);
    [self updateBridgeBadgeEnabled:enabled];
    sender.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
}
- (void)updateBridgeBadgeEnabled:(BOOL)enabled {
    CCPetsPrefSetBool(BridgeBadgeEnabledKey, enabled);
    [self refreshBridgeBadge];
}
// 与"系统通知"那组开关同一套授权流程：第一次打开时向系统申请通知权限。
- (void)toggleBridgeNotification:(NSButton *)sender {
    [self updateNotification:BridgeNotificationKey enabled:!CCPetsPrefBool(BridgeNotificationKey)
        completion:^(BOOL enabled) {
        sender.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    }];
}
- (void)stopManagedSlackAdapter {
    NSPipe *lifetime = self.managedSlackTask.standardInput;
    [lifetime.fileHandleForWriting closeAndReturnError:nil];
}

- (void)updateManagedSlackAdapter:(BOOL)bridgeEnabled {
    struct stat file;
    NSArray *revision = nil;
    if (bridgeEnabled && stat(CCBridgeSlackConfigPath().fileSystemRepresentation, &file) == 0 && S_ISREG(file.st_mode)) {
        revision = @[@(file.st_ino), @(file.st_mtimespec.tv_sec), @(file.st_mtimespec.tv_nsec), @(file.st_size)];
    }
    if (self.slackConfigRevision != revision && ![self.slackConfigRevision isEqual:revision]) {
        self.slackConfigRevision = revision;
        self.slackRetryAt = 0;
        NSDictionary *slack = revision ? CCBridgeSlackLoadConfiguration(CCBridgeSlackConfigPath()) : nil;
        if (slack != self.slackConfiguration && ![slack isEqual:self.slackConfiguration]) {
            self.slackConfiguration = slack;
            self.slackAutoStart = CCBridgeSlackAutoStartEnabled(slack);
            [self stopManagedSlackAdapter];
        }
    }
    if (self.managedSlackTask.running) return;
    self.managedSlackTask = nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!self.slackAutoStart || now < self.slackRetryAt) return;
    self.slackRetryAt = now + 30;
    if (CCBridgeSlackAdapterRunning()) return;

    NSTask *task = [CCPetsRemoteService adapterTaskForProvider:@"slack" arguments:@[@"--managed"]];
    if (!task) { NSLog(@"CC Pets remote helper unavailable"); return; }
    task.standardInput = [NSPipe pipe];
    NSMutableDictionary *environment = [task.environment mutableCopy];
    NSString *path = CCBridgeCLILocator()[@"path"];
    if (path.length) environment[@"PATH"] = path;
    task.environment = environment;
    NSError *error = nil;
    if ([task launchAndReturnError:&error]) self.managedSlackTask = task;
    else NSLog(@"cc-bridge Slack: %@", error.localizedDescription);
}
// 读 bridge 状态（会话名、最近送达、信箱积压），刷新角标。bridge 未开启时清空并隐藏。
// 回执目录没变就不重读文件，只按时间窗重新过滤缓存——回执状态一变，写入端的
// "临时文件 + rename" 必然改动目录的修改时间。
- (void)refreshBridgeState:(NSTimer *)timer {
    BOOL enabled = CCBridgeEnabled();
    [self updateManagedSlackAdapter:enabled];
    if (!enabled) {
        if (!self.bridgeMonitor && !self.bridgeSessions && !self.quotaView.bridgeActivityProfileIDs.count) return;
        self.bridgeMonitor = nil;
        self.bridgeDeliveryCache = nil;
        self.bridgeSessions = nil;
        self.bridgeRecentDeliveries = nil;
        self.bridgePendingCounts = nil;
        self.bridgeSentStamp = nil;
        if (self.quotaView.bridgeActivityProfileIDs.count) {
            self.quotaView.bridgeActivityProfileIDs = [NSSet set];
            if (!self.quotaView.hidden) self.quotaView.needsDisplay = YES;
        }
        [self refreshBridgeBadge];
        return;
    }
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (!self.bridgeMonitor && [NSFileManager.defaultManager fileExistsAtPath:CCBridgeStateDirectory()]) {
        self.bridgeMonitor = [CCPetsBridgeMonitor new];
        self.bridgeMonitor.owner = self;
    }
    // 积压的会话可能直接退出，最近送达也会到期。这两种情况保持原来的检查时效。
    NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
    NSDictionary *oldest = self.bridgeRecentDeliveries.lastObject;
    BOOL expired = oldest && [oldest[@"at"] doubleValue] < now - BridgeRecentWindow;
    if (timer && self.bridgeMonitor.stream && self.bridgeSessions && !self.bridgePendingCounts.count &&
        !expired && uptime < self.bridgeReconcileAt) return;
    self.bridgeReconcileAt = uptime + StateReconcileInterval;
    NSString *directory = CCBridgeStateDirectory();
    self.bridgeSessions = CCBridgeSessions();
    NSDate *stamp = [NSFileManager.defaultManager attributesOfItemAtPath:
        [directory stringByAppendingPathComponent:@"sent"] error:nil].fileModificationDate;
    if (!stamp || ![stamp isEqualToDate:self.bridgeSentStamp] || !self.bridgeDeliveryCache) {
        self.bridgeDeliveryCache = CCBridgeRecentDeliveries(now - BridgeRecentWindow, 50);
        self.bridgeSentStamp = stamp;
    }
    NSMutableArray<NSDictionary *> *recent = [NSMutableArray array];
    for (NSDictionary *delivery in self.bridgeDeliveryCache) {
        if ([delivery[@"at"] doubleValue] >= now - BridgeRecentWindow) [recent addObject:delivery];
    }
    self.bridgeRecentDeliveries = recent;
    // 只算仍在线的会话：已退出会话的积压已经投不出去，提醒也无从处理。
    NSMutableDictionary<NSString *, NSNumber *> *pending = [NSMutableDictionary dictionary];
    NSDictionary *counts = CCBridgePendingCounts();
    [counts enumerateKeysAndObjectsUsingBlock:^(NSString *session, NSNumber *count, BOOL *stop) {
        if (self.bridgeSessions[session]) pending[session] = count;
    }];
    self.bridgePendingCounts = pending;
    NSMutableSet<NSString *> *bridgeProfiles = [NSMutableSet set];
    for (NSString *session in pending) {
        NSString *profileID = self.bridgeSessions[session][@"profileId"];
        if (profileID.length > 0) [bridgeProfiles addObject:profileID];
    }
    for (NSDictionary *delivery in recent) {
        if ([delivery[@"at"] doubleValue] <= self.bridgeSeenAt) continue;
        for (NSString *key in @[@"toSession", @"fromSession"]) {
            NSString *session = [delivery[key] isKindOfClass:NSString.class] ? delivery[key] : nil;
            NSString *profileID = session.length > 0 ? self.bridgeSessions[session][@"profileId"] : nil;
            if (profileID.length > 0) [bridgeProfiles addObject:profileID];
        }
    }
    if (![self.quotaView.bridgeActivityProfileIDs isEqualToSet:bridgeProfiles]) {
        self.quotaView.bridgeActivityProfileIDs = bridgeProfiles;
        if (!self.quotaView.hidden) self.quotaView.needsDisplay = YES;
    }
    [self notifyNewBridgeDeliveries];
    [self refreshBridgeBadge];
}
// 新送达的跨会话消息发系统通知：只含谁发给谁，不含正文。一次刷新里来了多条时合并成一条。
- (void)notifyNewBridgeDeliveries {
    NSMutableArray<NSDictionary *> *fresh = [NSMutableArray array];
    for (NSDictionary *delivery in self.bridgeRecentDeliveries) {
        if ([delivery[@"at"] doubleValue] > self.bridgeNotifiedAt) [fresh addObject:delivery];
    }
    if (fresh.count == 0) return;
    for (NSDictionary *delivery in fresh) {
        self.bridgeNotifiedAt = MAX(self.bridgeNotifiedAt, [delivery[@"at"] doubleValue]);
    }
    NSTimeInterval newest = self.bridgeNotifiedAt;
    __weak typeof(self) weakSelf = self;
    [self deliverMessengerLetters:fresh landed:^{
        weakSelf.bridgeLandedAt = MAX(weakSelf.bridgeLandedAt, newest);
        [weakSelf refreshBridgeBadge];
    }];
    if (![NSUserDefaults.standardUserDefaults boolForKey:BridgeNotificationKey]) return;
    NSDictionary *latest = fresh.firstObject;
    NSString *body = fresh.count == 1
        ? [NSString stringWithFormat:@"%@ → %@", CCBridgeSessionDisplayName(latest[@"fromIdentity"]), CCBridgeSessionDisplayName(latest[@"toIdentity"])]
        : [NSString stringWithFormat:L(@"%1$@ → %2$@ and %3$lu more"), CCBridgeSessionDisplayName(latest[@"fromIdentity"]), CCBridgeSessionDisplayName(latest[@"toIdentity"]),
            (unsigned long)fresh.count - 1];
    [self sendNotificationWithTitle:L(@"New CC Bridge Message") body:body];
}
// 蓝色 = 有新的跨会话消息送达；橙色 = 有消息卡在某个会话的信箱里（那个 Claude 会话长时间空闲、
// 唤醒 watcher 已退出，要等用户在那个终端开口才会送进去），需要用户过去看一眼。
- (void)refreshBridgeBadge {
    CCPetsApprovalBadgeView *badge = (CCPetsApprovalBadgeView *)self.bridgeBadgeView;
    if (!badge) return;
    if (![NSUserDefaults.standardUserDefaults boolForKey:BridgeBadgeEnabledKey]) {
        badge.count = 0;
        return;
    }
    NSUInteger unseen = 0;
    for (NSDictionary *delivery in self.bridgeRecentDeliveries) {
        NSTimeInterval at = [delivery[@"at"] doubleValue];
        if (at > self.bridgeSeenAt && at <= self.bridgeLandedAt) unseen++;
    }
    NSUInteger waiting = 0;
    for (NSNumber *count in self.bridgePendingCounts.allValues) waiting += count.unsignedIntegerValue;
    // 正常投递也会在信箱里停一下。有信使时先等几秒，真卡住了再亮橙色，不抢在信使前面。
    NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
    if (!waiting) self.bridgePendingSince = 0;
    else if (!self.bridgePendingSince) self.bridgePendingSince = uptime;
    NSTimeInterval grace = self.bridgePendingSince + BridgePendingGrace - uptime;
    if (waiting && grace > 0 && [self courierAvailable]) {
        waiting = 0;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(grace * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf refreshBridgeBadge];
        });
    }
    badge.fillColor = waiting > 0
        ? [NSColor colorWithRed:0.92 green:0.58 blue:0.12 alpha:1]
        : [NSColor colorWithRed:0.20 green:0.47 blue:0.90 alpha:1];
    badge.count = unseen + waiting;
    [self layoutApprovalBadge];
}
- (NSString *)bridgeSessionIdForRecord:(NSDictionary *)record {
    NSString *session = SanitizedShortString(record[@"session"], 128);
    if (session.length > 0 && self.bridgeSessions[session]) return session;
    // 事件里没有 session id 的记录，退回按 provider + tty 对上 bridge 注册表。
    NSDictionary *terminal = [record[@"terminal"] isKindOfClass:NSDictionary.class] ? record[@"terminal"] : nil;
    NSString *tty = SanitizedShortString([terminal[@"tty"] lastPathComponent], 64);
    NSString *provider = SanitizedShortString(record[@"provider"], 32);
    if (tty.length == 0) return nil;
    __block NSString *match = nil;
    [self.bridgeSessions enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *entry, BOOL *stop) {
        if ([entry[@"tty"] isEqualToString:tty] && [entry[@"provider"] isEqualToString:provider]) {
            match = key;
            *stop = YES;
        }
    }];
    return match;
}
- (NSDictionary *)bridgeSessionEntryForRecord:(NSDictionary *)record {
    NSString *session = [self bridgeSessionIdForRecord:record];
    return session ? self.bridgeSessions[session] : nil;
}
// 点击时重新解析共享 Codex 的归属：标题回补或另一终端 resume 可能晚于最后一条卡片事件。
- (NSDictionary *)focusTargetForRecord:(NSDictionary *)record {
    NSDictionary *terminal = [record[@"terminal"] isKindOfClass:NSDictionary.class] ? record[@"terminal"] : nil;
    if ([record[@"provider"] isEqual:@"Codex"] && (!terminal.count || terminal[@"clientPid"])) {
        NSDictionary *resolved = CodexTerminalForRecordedSession(record);
        if (resolved.count || terminal[@"clientPid"]) return resolved;
    }
    return terminal;
}
// 新注册包含完整的终端身份；旧注册再用事件和 TTY 定位。
- (NSDictionary *)terminalTargetForBridgeSession:(NSString *)sessionId {
    NSDictionary *registered = CCBridgeReadSession(sessionId);
    NSDictionary *bound = [registered[@"terminal"] isKindOfClass:NSDictionary.class] ? registered[@"terminal"] : nil;
    if (bound && !CCBridgeSessionLive(registered)) return nil;
    if (bound.count) return bound;
    NSString *tty = self.bridgeSessions[sessionId][@"tty"];
    NSDictionary *byTty = nil;
    for (NSDictionary *record in self.agentSessionRecords.allValues) {
        NSDictionary *terminal = [record[@"terminal"] isKindOfClass:NSDictionary.class] ? record[@"terminal"] : nil;
        if ([SanitizedShortString(record[@"session"], 128) isEqualToString:sessionId]) {
            NSDictionary *target = [self focusTargetForRecord:record];
            if (target.count) return target;
        }
        if (terminal.count == 0) continue;
        if (tty.length > 0 && [[terminal[@"tty"] lastPathComponent] isEqualToString:tty]) byTty = terminal;
    }
    if (byTty) return byTty;
    if (tty.length > 0 && self.lastTerminalFocusTarget.count > 0) {
        NSMutableDictionary *target = [self.lastTerminalFocusTarget mutableCopy];
        target[@"tty"] = tty;
        [target removeObjectsForKeys:@[@"session", @"ideInstance", @"ideTerminal", @"rexBlock", @"bridgeTitleToken", @"clientPid", @"clientStartedAt"]];
        return target;
    }
    return nil;
}
- (void)focusBridgeSession:(NSMenuItem *)sender {
    NSString *sessionId = [sender.representedObject isKindOfClass:NSString.class] ? sender.representedObject : nil;
    NSDictionary *target = sessionId ? [self terminalTargetForBridgeSession:sessionId] : nil;
    if (target.count > 0) ActivateTerminalFocusTarget(target);
}
- (void)addBridgeItemsToMenu:(NSMenu *)menu deliveries:(NSArray<NSDictionary *> *)deliveries
    pending:(NSDictionary<NSString *, NSNumber *> *)pending {
    NSMenuItem *heading = [menu addItemWithTitle:L(@"CC Bridge Messages") action:nil keyEquivalent:@""];
    heading.enabled = NO;
    [pending enumerateKeysAndObjectsUsingBlock:^(NSString *session, NSNumber *count, BOOL *stop) {
        NSString *name = CCBridgeSessionDisplayName(self.bridgeSessions[session]);
        if (name.length == 0) name = session;
        NSString *title = [NSString stringWithFormat:count.unsignedLongValue != 1
            ? L(@"📬 %1$@ has %2$lu undelivered messages (say anything in that terminal to deliver)")
            : L(@"📬 %1$@ has %2$lu undelivered message (say anything in that terminal to deliver)"),
            name, count.unsignedLongValue];
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(focusBridgeSession:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = session;
    }];
    NSUInteger shown = 0;
    for (NSDictionary *delivery in deliveries) {
        if (shown++ >= BridgeMenuDeliveryLimit) break;
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:[delivery[@"at"] doubleValue]];
        NSString *time = [NSDateFormatter localizedStringFromDate:date
            dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
        BOOL unseen = [delivery[@"at"] doubleValue] > self.bridgeSeenAt;
        NSString *title = [NSString stringWithFormat:@"%@%@ → %@ · %@",
            unseen ? @"✉️ " : @"", CCBridgeSessionDisplayName(delivery[@"fromIdentity"]), CCBridgeSessionDisplayName(delivery[@"toIdentity"]), time];
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(focusBridgeSession:) keyEquivalent:@""];
        item.target = self;
        NSDictionary *terminalIdentity = delivery[@"terminalIdentity"];
        item.representedObject = terminalIdentity[@"session"];
        item.toolTip = [NSString stringWithFormat:L(@"Jump to %@'s terminal"), CCBridgeSessionDisplayName(terminalIdentity)];
    }
}
@end
