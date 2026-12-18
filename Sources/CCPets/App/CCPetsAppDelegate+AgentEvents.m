// agent 事件流读取与客户端存活检测。
#import "CCPetsAppDelegate+Private.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsProcessIdentity.h"

// 客户端是否真的还在跑。只问 kill(pid, 0) 不够：关掉终端窗口只是销毁 pty，claude /
// codex（Node 进程）不一定跟着 SIGHUP 退出，会变成脱离控制终端的孤儿继续活着。那样
// pid 一直存在，会话就永久挂在"在线"上，最近会话列表里那条也永远不消失。
// 所以再看两件事：进程是否还有控制终端；以及它是不是仍然是 pid 文件里记的那个 TTY
// （pty 会被新开的窗口复用，光看"有 tty"挡不住换了主人的情况）。
// recordedTTY 为空是 1.0.2 及更早的老客户端，只能退回"有控制终端"这一条。
static BOOL ClientProcessAlive(pid_t pid, NSString *recordedTTY) {
    if (pid <= 1) return NO;
    struct kinfo_proc info;
    size_t length = sizeof(info);
    int name[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    if (sysctl(name, 4, &info, &length, NULL, 0) != 0 || length == 0) return NO;
    if (info.kp_proc.p_stat == SZOMB) return NO;
    dev_t device = info.kp_eproc.e_tdev;
    if (device == NODEV) return NO;
    if (recordedTTY.length == 0) return YES;
    // 包装器已经记录了设备名。反向查 devname 会为每个客户端遍历 /dev。
    if ([recordedTTY containsString:@"/"] || recordedTTY.length > NAME_MAX) return NO;
    struct stat terminal;
    NSString *path = [@"/dev/" stringByAppendingString:recordedTTY];
    return lstat(path.fileSystemRepresentation, &terminal) == 0 &&
        S_ISCHR(terminal.st_mode) && terminal.st_rdev == device;
}

// 目录写入表示包装器上线；exec 后不再有包装器清理文件，退出要直接监听进程。
// 所有回调在主队列串行执行，不跨线程传递会话快照。
@interface CCPetsClientMonitor : NSObject
@property(nonatomic, weak) AppDelegate *owner;
@property(nonatomic) dispatch_source_t directory;
@property(nonatomic) NSMutableDictionary<NSString *, dispatch_source_t> *exits;
@property(nonatomic) NSTimeInterval reconcileAt;
@property(nonatomic) BOOL scheduled;
@end

@implementation CCPetsClientMonitor
- (void)scheduleRefresh {
    if (self.scheduled) return;
    self.scheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        weakSelf.scheduled = NO;
        [weakSelf.owner refreshClientLifecycle:nil];
    });
}
- (void)watchDirectory:(NSString *)path {
    if (_directory) return;
    int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return;
    unsigned long invalid = DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE;
    _directory = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | invalid, dispatch_get_main_queue());
    if (!_directory) { close(fd); return; }
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_directory, ^{
        dispatch_source_t source = weakSelf.directory;
        if (!source) return;
        if (dispatch_source_get_data(source) & invalid) {
            dispatch_source_cancel(source);
            weakSelf.directory = nil;
        }
        [weakSelf scheduleRefresh];
    });
    dispatch_source_set_cancel_handler(_directory, ^{ close(fd); });
    dispatch_resume(_directory);
}
- (void)watchExits:(NSDictionary *)registrations {
    if (!_exits) _exits = [NSMutableDictionary dictionary];
    for (NSString *entry in _exits.allKeys) {
        if (registrations[entry]) continue;
        dispatch_source_cancel(_exits[entry]);
        [_exits removeObjectForKey:entry];
    }
    for (NSString *entry in registrations) {
        if (_exits[entry]) continue;
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC,
            entry.intValue, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
        if (!source) continue;
        _exits[entry] = source;
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(source, ^{
            dispatch_source_t ended = weakSelf.exits[entry];
            if (!ended) return;
            dispatch_source_cancel(ended);
            [weakSelf.exits removeObjectForKey:entry];
            [weakSelf scheduleRefresh];
        });
        dispatch_resume(source);
    }
}
- (void)dealloc {
    if (_directory) dispatch_source_cancel(_directory);
    for (dispatch_source_t source in _exits.allValues) dispatch_source_cancel(source);
}
@end

static NSString *ClientDirectory(void) {
    NSString *name = [NSString stringWithFormat:@"cc-pets-%u-clients", getuid()];
    return [PetStateDirectory() stringByAppendingPathComponent:name];
}

@implementation AppDelegate (AgentEvents)
- (void)prepareAgentEventReader {
    NSString *path = AgentEventPath();
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
    if (self.agentEventReaderInitialized) {
        if (size < self.agentEventOffset) {
            self.agentEventOffset = 0;
            [self.agentEventPartialLine setLength:0];
        }
        [self readNewAgentEvents];
        return;
    }
    self.agentEventReaderInitialized = YES;
    self.agentEventOffset = size;
    if (size > 0) {
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
        unsigned long long start = size > 65536 ? size - 65536 : 0;
        [handle seekToFileOffset:start];
        NSData *recent = [handle readDataToEndOfFile];
        [handle closeFile];
        [self processAgentEventData:recent ignoreFirstPartial:start > 0 recentOnly:YES];
    }
}
- (void)consumeAgentEventData:(NSData *)data {
    if (data.length == 0) return;
    [self.agentEventPartialLine appendData:data];
    const uint8_t *bytes = self.agentEventPartialLine.bytes;
    NSUInteger lineStart = 0;
    for (NSUInteger index = 0; index < self.agentEventPartialLine.length; index++) {
        if (bytes[index] != '\n') continue;
        NSData *lineData = [self.agentEventPartialLine subdataWithRange:NSMakeRange(lineStart, index - lineStart)];
        [self processAgentEventData:lineData ignoreFirstPartial:NO recentOnly:NO];
        lineStart = index + 1;
    }
    if (lineStart > 0) {
        NSData *remainder = [self.agentEventPartialLine subdataWithRange:
            NSMakeRange(lineStart, self.agentEventPartialLine.length - lineStart)];
        self.agentEventPartialLine = [remainder mutableCopy];
    }
    if (self.agentEventPartialLine.length > 1024 * 1024) [self.agentEventPartialLine setLength:0];
}
- (void)processAgentEventData:(NSData *)data ignoreFirstPartial:(BOOL)ignoreFirstPartial recentOnly:(BOOL)recentOnly {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) return;
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    NSTimeInterval cutoff = [NSDate.date timeIntervalSince1970] - 5;
    for (NSUInteger index = 0; index < lines.count; index++) {
        if (ignoreFirstPartial && index == 0) continue;
        NSData *lineData = [lines[index] dataUsingEncoding:NSUTF8StringEncoding];
        if (lineData.length == 0) continue;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
        if (![record isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *normalized = [record mutableCopy];
        NSString *profileID = NormalizedAgentProfileID(record[@"profileId"]);
        if (profileID.length > 0) normalized[@"profileId"] = profileID;
        else [normalized removeObjectForKey:@"profileId"];
        record = normalized;
        BOOL ended = [record[@"event"] isEqual:@"SessionEnd"];
        BOOL desktop = [record[@"provider"] isEqual:@"Codex"] && IsCodexDesktopFocusTarget(record[@"terminal"]);
        NSNumber *persistent = desktop && !ended ? [self desktopSessionPersistenceForRecord:record] : nil;
        if (desktop && !ended && persistent && !persistent.boolValue) continue;
        if (persistent) normalized[@"desktopPersistent"] = persistent;
        BOOL replay = recentOnly && (desktop || [record[@"timestamp"] doubleValue] < cutoff);
        BOOL liveAntigravity = replay && !ended && IsAntigravitySessionRecord(record) &&
            CCBridgeEnabled() && CCBridgeSessionLive(CCBridgeReadSession(record[@"session"]));
        // 只有确认的持久化聊天可以恢复在线列表。应用存活不证明某轮任务仍在运行。
        if (replay && !ended && !liveAntigravity && !(desktop && persistent.boolValue && CodexDesktopFocusTargetIsLive(record[@"terminal"],
            [record[@"timestamp"] doubleValue]))) continue;
        NSString *sessionKey = [self agentSessionKeyForRecord:record];
        // 同一会话恢复到另一终端后，列表、气泡、审批三个入口必须同时换主。
        // 同一 TTY 的启动占位记录仍由 trackAgentSessionRecord 原地替换。
        BOOL stale = NO;
        NSMutableArray *superseded = [NSMutableArray array];
        if (SanitizedShortString(record[@"session"], 128).length && sessionKey) {
            for (NSString *key in self.agentSessionRecords) {
                NSDictionary *old = self.agentSessionRecords[key];
                if (![old[@"session"] isEqual:record[@"session"]] ||
                    ![old[@"provider"] isEqual:record[@"provider"]] ||
                    ![(old[@"profileId"] ?: @"") isEqual:(record[@"profileId"] ?: @"")]) continue;
                double owner = [old[@"clientStartedAt"] doubleValue];
                double incoming = [record[@"clientStartedAt"] doubleValue];
                BOOL claim = [record[@"event"] isEqual:@"UserPromptSubmit"] || [record[@"event"] isEqual:@"SessionStart"];
                if ([record[@"provider"] isEqual:CCBridgeAntigravityProvider] && [record[@"event"] isEqual:@"UserPromptSubmit"] && incoming < owner) claim = NO;
                if (incoming > 0 && owner > 0 && ![old[@"clientPid"] isEqual:record[@"clientPid"]] &&
                    !claim && CCPetsProcessStartedAt([old[@"clientPid"] intValue]) == owner) {
                    stale = YES;
                    break;
                }
                if (![sessionKey isEqual:key] && record[@"terminal"]) [superseded addObject:key];
            }
        }
        if (stale) continue;
        [self.agentSessionRecords removeObjectsForKeys:superseded];
        NSDictionary *previous = sessionKey ? self.agentSessionRecords[sessionKey] : nil;
        // 在记录、审批、动画等所有消费者之前挡住完成后的尾随事件。
        if (!ended && previous && [[self statusIdentityForRecord:previous] isEqual:[self statusIdentityForRecord:record]] &&
            [self isTrailingRecord:record afterState:previous[@"state"]]) continue;
        if (replay && (desktop || liveAntigravity) && !ended &&
            ![@[@"completed", @"failed"] containsObject:record[@"state"] ?: @""]) {
            normalized[@"state"] = @"idle";
            normalized[@"event"] = @"Snapshot";
            normalized[@"tool"] = @"";
        }
        [self trackAgentSessionRecord:record];
        NSString *event = record[@"event"];
        NSString *state = [record[@"state"] isKindOfClass:NSString.class] ? record[@"state"] : @"";
        if (ended) {
            [self.pendingApprovalRecords removeObjectForKey:[self approvalKeyForRecord:record]];
            if (!recentOnly) [self finishAgentSessionPresentation:record];
            continue;
        }
        if ([event isKindOfClass:NSString.class]) {
            if (!self.pendingApprovalRecords) {
                self.pendingApprovalRecords = [NSMutableDictionary dictionary];
            }
            [self prunePendingApprovalRecords];
            NSString *approvalKey = [self approvalKeyForRecord:record];
            BOOL manualApproval = [state isEqualToString:@"approval"];
            if (manualApproval) {
                self.pendingApprovalRecords[approvalKey] = record;
            } else {
                [self.pendingApprovalRecords removeObjectForKey:approvalKey];
            }
            [self prunePendingApprovalRecords];
            if (replay || (desktop && [event isEqual:@"SessionStart"])) continue;
            // 多会话下不能让一个未处理的审批全局挡住其他 Agent 的所有 Hook。每条事件
            // 都正常驱动气泡和动画；仍在等待的审批保留在多会话记录中供用户回跳。
            [self displayAgentRecord:record notify:YES];
        }
    }
    [self updateQuotaLiveState];
    [self refreshApprovalBadge];
}
- (void)readNewAgentEvents {
    NSString *path = AgentEventPath();
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
    if (size < self.agentEventOffset) self.agentEventOffset = 0;
    if (size == self.agentEventOffset) return;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return;
    unsigned long long start = self.agentEventOffset;
    [handle seekToFileOffset:start];
    NSData *data = [handle readDataToEndOfFile];
    [handle closeFile];
    self.agentEventOffset = start + data.length;
    [self consumeAgentEventData:data];
}
- (void)startAgentEventReader {
    if (self.agentEventSource) return;
    NSString *path = AgentEventPath();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    int creator = open(path.fileSystemRepresentation, O_CREAT | O_WRONLY | O_CLOEXEC, S_IRUSR | S_IWUSR);
    if (creator >= 0) close(creator);
    int descriptor = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (descriptor < 0) return;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, descriptor,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_DELETE |
        DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE,
        dispatch_get_main_queue());
    if (!source) {
        close(descriptor);
        return;
    }
    self.agentEventSource = source;
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_source_t currentSource = strongSelf.agentEventSource;
        if (!currentSource) return;
        unsigned long flags = dispatch_source_get_data(currentSource);
        [strongSelf readNewAgentEvents];
        if (flags & (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE)) {
            strongSelf.agentEventSource = nil;
            dispatch_source_cancel(currentSource);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                dispatch_get_main_queue(), ^{ [weakSelf startAgentEventReader]; });
        }
    });
    dispatch_source_set_cancel_handler(source, ^{ close(descriptor); });
    dispatch_resume(source);
    [self prepareAgentEventReader];
}
- (void)ensureAgentEventReader:(id)sender {
    if (!self.agentEventSource) [self startAgentEventReader];
}
static NSDictionary *ClientRegistration(NSString *path, NSDictionary *cached) {
    NSArray *revision = CCPetsFileRevision(path);
    if (revision.count && [revision isEqual:cached[@"revision"]]) return cached;
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSArray<NSString *> *lines = [contents componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    return @{@"revision": contents ? (revision ?: @[]) : @[],
        @"label": [lines.firstObject stringByTrimmingCharactersInSet:spaces] ?: @"",
        @"tty": lines.count > 1 ? [lines[1] stringByTrimmingCharactersInSet:spaces] : @"",
        @"profile": lines.count > 2 ? NormalizedAgentProfileID(lines[2]) : @""};
}
- (BOOL)clientSnapshotNeedsRefresh {
    if (NSProcessInfo.processInfo.systemUptime >= self.clientMonitor.reconcileAt) return YES;
    NSString *directory = ClientDirectory();
    if (!self.clientMonitor.directory && [NSFileManager.defaultManager fileExistsAtPath:directory]) return YES;
    // 关闭终端未必退出进程，原地改写也未必改变目录。保留廉价的断开和版本检查。
    for (NSString *entry in self.clientRegistrations) {
        NSDictionary *registration = self.clientRegistrations[entry];
        if (!ClientProcessAlive(entry.intValue, registration[@"tty"]) ||
            ![CCPetsFileRevision([directory stringByAppendingPathComponent:entry])
                isEqual:registration[@"revision"]]) return YES;
    }
    return NO;
}
- (void)maintainClientLifecycle:(NSTimer *)timer {
    [self refreshBridgeState:timer];
    if ([self clientSnapshotNeedsRefresh]) [self refreshClientLifecycle:timer];
    else [self maintainSessionState];
}
- (void)refreshClientLifecycle:(id)sender {
    NSString *clientDirectory = ClientDirectory();
    if (!self.clientMonitor) {
        self.clientMonitor = [CCPetsClientMonitor new];
        self.clientMonitor.owner = self;
    }
    [self.clientMonitor watchDirectory:clientDirectory];
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:clientDirectory error:nil] ?: @[];
    NSInteger liveClients = 0;
    NSMutableSet<NSString *> *providers = [NSMutableSet set];
    NSMutableSet<NSString *> *profileIDs = [NSMutableSet set];
    NSMutableSet<NSString *> *unscopedProviders = [NSMutableSet set];
    NSMutableSet<NSString *> *sessionKeys = [NSMutableSet set];
    NSMutableDictionary *registrations = [NSMutableDictionary dictionaryWithCapacity:entries.count];
    BOOL unlabeled = NO;
    for (NSString *entry in entries) {
        pid_t pid = (pid_t)entry.intValue;
        NSString *path = [clientDirectory stringByAppendingPathComponent:entry];
        // 包装脚本依次写 provider、TTY、profileId。旧版只有前两行，1.0.2 及更早
        // 只 touch 出空文件；升级后仍在运行的老客户端按缺失层级逐级回退，避免
        // “身份不明”，只要还有一个就不清场，避免把仍然活着的会话误判成已退出。
        NSDictionary *registration = ClientRegistration(path, self.clientRegistrations[entry]);
        NSString *label = registration[@"label"], *tty = registration[@"tty"];
        NSString *profileID = registration[@"profile"];
        if (!ClientProcessAlive(pid, tty)) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            continue;
        }
        registrations[entry] = registration;
        liveClients += 1;
        if (label.length > 0 && label.length <= 32) {
            [providers addObject:label];
            if (profileID.length > 0 && profileID.length <= 128) [profileIDs addObject:profileID];
            else [unscopedProviders addObject:label];
        } else unlabeled = YES;
        NSString *sessionKey = OnlineAgentSessionKey(label,
            profileID.length <= 128 ? profileID : nil, tty);
        if (sessionKey.length > 0) [sessionKeys addObject:sessionKey];
    }
    // 包装脚本启动的客户端有精确的退出信号：pid 文件被回收。这一段不该被为"直接跑
    // claude / codex"准备的 60 秒活跃度宽限盖住，否则退出后还要挂满一分钟才转离线。
    // 因此某一家的 pid 文件一旦从有变无，立刻丢掉它的活跃度记录；从来没有过 pid 文件
    // 的（直接启动）不受影响，继续走宽限。
    NSSet<NSString *> *previousProviders = self.liveClientProviders;
    if (![registrations isEqual:self.clientRegistrations]) self.bridgeReconcileAt = 0;
    self.clientRegistrations = registrations;
    [self.clientMonitor watchExits:registrations];
    self.clientMonitor.reconcileAt = NSProcessInfo.processInfo.systemUptime + StateReconcileInterval;
    self.liveClientCount = liveClients;
    self.liveClientProviders = providers;
    self.liveClientProfileIDs = profileIDs;
    self.liveUnscopedClientProviders = unscopedProviders;
    if (!self.managedAgentSessionKeys) self.managedAgentSessionKeys = [NSMutableSet set];
    // 先用本轮与上一轮的 pid 快照标记对应会话，再替换快照，保留精确退出信号。
    NSMutableSet<NSString *> *observedKeys = [sessionKeys mutableCopy];
    [observedKeys unionSet:self.liveAgentSessionKeys ?: [NSSet set]];
    for (NSDictionary *record in self.agentSessionRecords.allValues) {
        NSString *key = [self onlineAgentSessionKeyForRecord:record];
        NSDictionary *terminal = [record[@"terminal"] isKindOfClass:NSDictionary.class] ? record[@"terminal"] : nil;
        NSString *legacyKey = OnlineAgentSessionKey(record[@"provider"], nil, terminal[@"tty"]);
        if ((key && [observedKeys containsObject:key]) || (legacyKey && [observedKeys containsObject:legacyKey])) {
            [self.managedAgentSessionKeys addObject:[self statusIdentityForRecord:record]];
        }
    }
    self.liveAgentSessionKeys = sessionKeys;
    self.hasUnlabeledClient = unlabeled;
    for (NSString *provider in previousProviders) {
        if (![providers containsObject:provider]) {
            [self.providerActivityAt removeObjectForKey:provider];
        }
    }
    [self maintainSessionState];
}
- (void)maintainSessionState {
    [self considerIdleSpeech];
    [self prunePendingApprovalRecords];
    // 即使没有文件事件，审批、离线宽限和卡住提醒也要按原时限判断。
    if (self.agentSessionRecords.count) {
        self.lifecycleLiveRecords = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
        [self pruneOfflineAgentSessionRecords];
    }
    [self updateQuotaLiveState];
    [self refreshDetectedProviders];
    [self hideAgentStatusIfClientGone];
    [self checkStalledAgentSessions];
    [self refreshApprovalBadgeIfChanged];
    self.lifecycleLiveRecords = nil;
    // 启动模式在应用生命周期内保持不变。手动启动的桌宠即使后来检测到
    // Codex/Claude 客户端，也不应被转成 CLI 托管模式并随客户端退出。
    // 桌面端不创建 CLI pid 文件；只要桌面应用仍运行，就不能随最后一个终端退出。
    if (self.liveClientCount == 0 && self.managedByCLI && !CodexDesktopApplicationIsRunning() &&
        !AntigravityDesktopApplicationIsRunning()) [NSApp terminate:nil];
}
@end
