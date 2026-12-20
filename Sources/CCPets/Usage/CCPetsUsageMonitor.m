#import "CCPetsUsageMonitor.h"
#import "CCPetsUsage.h"
#import "CCPetsCodexRateLimits.h"
#import "CCPetsPaths.h"
#import "CCPetsProfiles.h"
#import "CCPetsUsageMode.h"
#import <CoreServices/CoreServices.h>
#import <fcntl.h>
#import <unistd.h>
#import <sys/stat.h>

// 读取与聚合全部跑在这条串行队列上，主线程只收结果。两个 reader 都不加锁，线程安全完全
// 依赖“只有这条队列碰它们”这一条约束：FSEvents 流、Claude 的 vnode source、定时刷新、
// 手动刷新，四个入口都要派到这里，任何一个漏掉都会变成数据竞争。
//
// 改成异步的直接原因：首次聚合要把一整个月的会话解析一遍（本机实测 7 秒），同步跑在主线程上
// 会让桌宠窗口迟迟不出现、切换展示模式时整个界面卡死。
@interface CCPetsUsageMonitor ()
@property dispatch_queue_t queue;
@property dispatch_queue_t antigravityQueue;
@property CodexUsageReader *codexReader;
@property CCPetsCodexRateLimitsReader *codexRateLimitsReader;
@property ClaudeUsageReader *claudeReader;
@property(readwrite, copy) NSDictionary<NSString *, NSDictionary *> *usageByProvider;
// Reader 内部仍使用具名入口，外部统一读取 usageByProvider。
@property NSDictionary *codexUsage;
@property NSDictionary *claudeUsage;
@property(readwrite) NSDictionary<NSString *, NSDictionary *> *profileUsages;
@property(readwrite) NSArray<NSDictionary *> *profiles;
@property NSMutableDictionary<NSString *, ClaudeUsageReader *> *claudeProfileReaders;
@property NSMutableDictionary<NSString *, CodexUsageReader *> *codexProfileReaders;
@property NSMutableDictionary<NSString *, CCPetsCodexRateLimitsReader *> *codexProfileRateReaders;
@property NSMutableDictionary<NSString *, NSDictionary *> *codexProfileLiveUsages;
@property NSMutableDictionary<NSString *, NSDictionary *> *antigravityProfileUsages;
@property NSMutableDictionary<NSString *, NSObject *> *antigravityPendingRequests;
@property NSMutableDictionary<NSString *, NSString *> *profileReaderHomes;
@property NSDictionary *codexLiveUsage;
@property FSEventStreamRef codexStream;
@property dispatch_source_t claudeSource;
@property unsigned long long claudeSize;
@property NSTimeInterval claudeModifiedAt;
@property BOOL started;
@property NSMutableDictionary<NSString *, NSNumber *> *lastActivityRefresh;
@property NSArray *publishedSnapshot;
- (void)publishChange;
- (void)startClaudeSource;
- (NSDictionary *)usageByApplyingLiveCodexUsage:(NSDictionary *)sessionUsage;
@end

// App Server 是服务端当前额度的权威源；会话日志只在成功响应落盘时才更新。实时值的窗口
// 百分比不设寿命：它和会话快照按 sampledAt 比新旧（见 CodexUsageByApplyingLiveUsage），
// 窗口翻篇由 resets_at 兜底。只有"额度受限"标记有寿命——它没有窗口归属，实时查询连续
// 失败时不能让一次旧的受限结论一直挂着。
static const NSTimeInterval CodexLiveUsageTTL = 5 * 60.0;
static const NSTimeInterval AntigravityQuotaUsageTTL = 5 * 60.0;

static BOOL AntigravityHomeMatches(NSString *home, NSString *other) {
    return [home.stringByStandardizingPath.stringByResolvingSymlinksInPath isEqualToString:
        other.stringByStandardizingPath.stringByResolvingSymlinksInPath];
}

// 默认账号、自定义 Home、缓存恢复和实时回调共用同一条合并路径。
// 用采样时间计龄，轮询旧缓存不会延长受限标记的寿命；窗口百分比仍按新旧快照择优。
static NSDictionary *ApplyLiveCodexUsage(NSDictionary *sessionUsage, NSDictionary *live) {
    if (live[@"exhaustedAt"] && NSDate.date.timeIntervalSince1970 -
        [live[@"sampledAt"] doubleValue] > CodexLiveUsageTTL) {
        NSMutableDictionary *withoutExhaustion = [live mutableCopy];
        [withoutExhaustion removeObjectForKey:@"exhaustedAt"];
        live = withoutExhaustion;
    }
    return UsageByRemovingExpiredQuotaWindows(CodexUsageByApplyingLiveUsage(sessionUsage, live));
}

static BOOL HasRegisteredDefaultProfile(NSString *provider) {
    NSString *target = ([provider isEqualToString:CCPetsProfileProviderClaude]
        ? DefaultClaudeConfigDirectory() : DefaultCodexHomeDirectory()).stringByStandardizingPath;
    for (NSDictionary *profile in CCPetsProfilesForProvider(provider)) {
        if ([[profile[@"home"] stringByStandardizingPath] isEqualToString:target]) return YES;
    }
    return NO;
}

static NSDictionary *LoadCodexLiveUsage(void) {
    NSData *data = [NSData dataWithContentsOfFile:CodexLiveUsagePath()];
    id value = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *usage = value;
    if (![usage[@"sampledAt"] isKindOfClass:NSNumber.class]) return nil;
    for (NSString *key in @[@"fiveHour", @"week"]) {
        id quota = usage[key];
        if (quota && quota != NSNull.null && ![quota isKindOfClass:NSDictionary.class]) return nil;
    }
    return usage;
}

static void SaveCodexLiveUsage(NSDictionary *usage) {
    NSData *json = [NSJSONSerialization isValidJSONObject:usage]
        ? [NSJSONSerialization dataWithJSONObject:usage options:0 error:nil] : nil;
    if (!json) return;
    NSString *path = CodexLiveUsagePath();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    if ([json writeToFile:path options:NSDataWritingAtomic error:nil]) {
        chmod(path.fileSystemRepresentation, S_IRUSR | S_IWUSR);
    }
}

static void CodexEventsCallback(ConstFSEventStreamRef streamRef,
    void *clientCallBackInfo, size_t numEvents, void *eventPaths,
    const FSEventStreamEventFlags eventFlags[],
    const FSEventStreamEventId eventIds[]) {
    CCPetsUsageMonitor *monitor = (__bridge CCPetsUsageMonitor *)clientCallBackInfo;
    NSArray<NSString *> *paths = (__bridge NSArray<NSString *> *)eventPaths;
    BOOL requiresFullDiscovery = NO;
    // 一批里同一个文件可能出现多次；并发会话时则是多个不同文件。全都收下来交给 reader
    // 按额度采样时刻挑，这里不做"最后一个胜出"的判断——文件写入顺序不代表采样顺序。
    NSMutableOrderedSet<NSString *> *changedSessions = [NSMutableOrderedSet orderedSet];
    for (size_t index = 0; index < numEvents; index++) {
        FSEventStreamEventFlags flags = eventFlags[index];
        if (flags & (kFSEventStreamEventFlagMustScanSubDirs |
                     kFSEventStreamEventFlagUserDropped |
                     kFSEventStreamEventFlagKernelDropped |
                     kFSEventStreamEventFlagRootChanged)) {
            requiresFullDiscovery = YES;
            continue;
        }
        NSString *path = paths[index];
        if ([path.pathExtension.lowercaseString isEqualToString:@"jsonl"] &&
            [path.stringByResolvingSymlinksInPath hasPrefix:
                [monitor.codexReader.sessionsURL.path.stringByResolvingSymlinksInPath
                    stringByAppendingString:@"/"]]) {
            [changedSessions addObject:path];
        }
    }
    if (requiresFullDiscovery) {
        monitor.codexUsage = [monitor usageByApplyingLiveCodexUsage:
            [monitor.codexReader refreshWithFullDiscovery]];
    } else if (changedSessions.count > 0) {
        NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithCapacity:changedSessions.count];
        for (NSString *path in changedSessions) [urls addObject:[NSURL fileURLWithPath:path]];
        monitor.codexUsage = [monitor usageByApplyingLiveCodexUsage:
            [monitor.codexReader refreshForSessionURLs:urls]];
    }
    if (requiresFullDiscovery || changedSessions.count > 0) [monitor publishChange];
}

@implementation CCPetsUsageMonitor
- (NSDictionary *)codexUsage { return self.usageByProvider[@"Codex"]; }
- (NSDictionary *)claudeUsage { return self.usageByProvider[@"Claude"]; }
- (void)setCodexUsage:(NSDictionary *)usage { [self setUsage:usage forProvider:@"Codex"]; }
- (void)setClaudeUsage:(NSDictionary *)usage { [self setUsage:usage forProvider:@"Claude"]; }
- (void)setUsage:(NSDictionary *)usage forProvider:(NSString *)name {
    NSMutableDictionary *updated = [self.usageByProvider mutableCopy] ?: [NSMutableDictionary dictionary];
    updated[name] = usage;
    self.usageByProvider = updated;
}
- (instancetype)init {
    if ((self = [super init])) {
        _usageByProvider = @{};
        _lastActivityRefresh = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.universewang.cc-pets.usage",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                QOS_CLASS_UTILITY, 0));
        _antigravityQueue = dispatch_queue_create("com.universewang.cc-pets.usage.antigravity",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        _codexReader = [CodexUsageReader new];
        _codexRateLimitsReader = [CCPetsCodexRateLimitsReader new];
        _claudeReader = [ClaudeUsageReader new];
        _claudeProfileReaders = [NSMutableDictionary dictionary];
        _codexProfileReaders = [NSMutableDictionary dictionary];
        _codexProfileRateReaders = [NSMutableDictionary dictionary];
        _codexProfileLiveUsages = [NSMutableDictionary dictionary];
        _antigravityProfileUsages = [NSMutableDictionary dictionary];
        _antigravityPendingRequests = [NSMutableDictionary dictionary];
        _profileReaderHomes = [NSMutableDictionary dictionary];
        // 桌宠是唯一的常驻读取者，摘要缓存由它维护并落盘。
        _codexReader.persistsCache = YES;
        _claudeReader.persistsCache = YES;
        // 桌宠随最后一个客户端退出，下次启动时 App Server 要几秒才回话。这段时间先用上次
        // 存下的实时值，否则面板会先显示会话日志里可能已经过时十几个小时的快照。
        _codexLiveUsage = LoadCodexLiveUsage();
        __weak typeof(self) weakSelf = self;
        _codexRateLimitsReader.liveUsageHandler = ^(NSDictionary *liveUsage) {
            dispatch_async(weakSelf.queue, ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.started) return;
                strongSelf.codexLiveUsage = liveUsage;
                SaveCodexLiveUsage(liveUsage);
                strongSelf.codexUsage = [strongSelf usageByApplyingLiveCodexUsage:
                    strongSelf.codexReader.usage ?: strongSelf.codexUsage];
                [strongSelf publishChange];
            });
        };
    }
    return self;
}

- (NSDictionary *)usageByApplyingLiveCodexUsage:(NSDictionary *)sessionUsage {
    return ApplyLiveCodexUsage(sessionUsage, self.codexLiveUsage);
}
// 回调交给主线程：下游全是 UI（面板重排、气泡定位、系统通知）。
- (void)publishChange {
    [self syncDefaultProfileUsages];
    void (^handler)(NSDictionary<NSString *, NSDictionary *> *) = self.changeHandler;
    if (!handler) return;
    NSDictionary<NSString *, NSDictionary *> *usages = self.usageByProvider;
    // 日志里大部分新行都没有用量变化。完整刷新仍然更新采样时间及历史。
    NSArray *snapshot = @[usages, self.profiles ?: @[], self.profileUsages ?: @{}];
    if ([self.publishedSnapshot isEqual:snapshot]) return;
    self.publishedSnapshot = snapshot;
    dispatch_async(dispatch_get_main_queue(), ^{ handler(usages); });
}

// 默认账号的卡片读的是 profileUsages，但 FSEvents、statusline 监听和 App Server 回调
// 只更新 codexUsage / claudeUsage。每次发布前把默认账号那一格对齐到最新值，
// 否则卡片要等下一轮全量刷新（最长 120 秒）才动。
- (void)syncDefaultProfileUsages {
    if (self.profiles.count == 0) return;
    NSString *defaultClaude = DefaultClaudeConfigDirectory().stringByStandardizingPath;
    NSString *defaultCodex = DefaultCodexHomeDirectory().stringByStandardizingPath;
    NSMutableDictionary<NSString *, NSDictionary *> *usages =
        [self.profileUsages mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (NSDictionary *profile in self.profiles) {
        NSString *profileID = profile[@"id"], *provider = profile[@"provider"];
        NSString *home = [profile[@"home"] stringByStandardizingPath];
        if (profileID.length == 0 || home.length == 0) continue;
        NSDictionary *usage = nil;
        if ([provider isEqualToString:CCPetsProfileProviderClaude] && [home isEqualToString:defaultClaude]) {
            usage = self.claudeUsage;
        } else if ([provider isEqualToString:CCPetsProfileProviderCodex] && [home isEqualToString:defaultCodex]) {
            usage = self.codexUsage;
        } else continue;
        if (usages[profileID] == usage || [usages[profileID] isEqual:usage]) continue;
        usages[profileID] = usage;
        changed = YES;
    }
    if (changed) self.profileUsages = usages;
}

- (void)requestAntigravityUsageForProfile:(NSString *)profileID home:(NSString *)home {
    if (self.antigravityPendingRequests[profileID]) return;
    NSObject *request = [NSObject new];
    self.antigravityPendingRequests[profileID] = request;
    dispatch_queue_t destination = self.queue;
    BOOL defaultCLI = AntigravityHomeMatches(home, DefaultAntigravityConfigDirectory());
    BOOL includesApp = AntigravityHomeMatches(home, DefaultAntigravityAppConfigDirectory());
    __weak typeof(self) weakSelf = self;
    NSDictionary *previous = self.antigravityProfileUsages[profileID];
    dispatch_async(self.antigravityQueue, ^{
        NSDictionary *quota = AntigravityRateLimitsForConfigDirectory(home);
        NSDictionary *effectiveQuota = quota;
        if (!quota && !CCPetsAntigravityUsesGeminiAPI(home) && [previous[@"sampledAt"] isKindOfClass:NSNumber.class] &&
            NSDate.date.timeIntervalSince1970 - [previous[@"sampledAt"] doubleValue] < AntigravityQuotaUsageTTL) {
            effectiveQuota = UsageByRemovingExpiredQuotaWindows(previous);
        }
        NSDictionary *tokens = AntigravityTokenUsageForConfigDirectory(home, effectiveQuota);
        NSDictionary *appTokens = includesApp && CCPetsAntigravityAppUsageAvailable()
            ? AntigravityAppTokenUsageForConfigDirectory(home, effectiveQuota) : nil;
        dispatch_async(destination, ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.started ||
                strongSelf.antigravityPendingRequests[profileID] != request) return;
            [strongSelf.antigravityPendingRequests removeObjectForKey:profileID];
            if (![strongSelf.profileReaderHomes[profileID] isEqualToString:home]) return;

            NSMutableDictionary *snapshot = [effectiveQuota mutableCopy] ?: [NSMutableDictionary dictionary];
            // 订阅卡展示账号合计，上方的 CLI 和 App 汇总仍分别读取各自的来源。
            NSMutableDictionary *accountTokens = [tokens mutableCopy] ?: [NSMutableDictionary dictionary];
            if ([appTokens[@"incomplete"] boolValue]) accountTokens[@"incomplete"] = @YES;
            for (NSString *key in @[@"fiveHour", @"week"]) {
                NSNumber *cliTotal = tokens[key][@"total_tokens"];
                NSNumber *appTotal = appTokens[key][@"total_tokens"];
                if (cliTotal || appTotal) {
                    accountTokens[key] = @{@"total_tokens": @(cliTotal.unsignedLongLongValue + appTotal.unsignedLongLongValue)};
                }
            }
            snapshot[@"tokenUsage"] = accountTokens.count ? accountTokens : nil;
            snapshot[@"appTokenUsage"] = appTokens;
            NSDictionary *usage = snapshot.count > 0 ? [snapshot copy] : nil;
            strongSelf.antigravityProfileUsages[profileID] = usage;
            NSMutableDictionary *updated = [strongSelf.profileUsages mutableCopy];
            updated[profileID] = usage;
            strongSelf.profileUsages = updated;
            if (defaultCLI) [strongSelf setUsage:usage forProvider:@"Antigravity"];
            if (includesApp) {
                [strongSelf setUsage:appTokens ? @{@"tokenUsage": appTokens} : nil forProvider:@"Antigravity App"];
            }
            [strongSelf publishChange];
        });
    });
}

- (void)refreshProfileUsages {
    NSArray<NSDictionary *> *profiles = CCPetsProfiles();
    NSMutableDictionary<NSString *, NSDictionary *> *usages = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *liveIDs = [NSMutableSet set];
    NSString *defaultClaude = DefaultClaudeConfigDirectory().stringByStandardizingPath;
    NSString *defaultCodex = DefaultCodexHomeDirectory().stringByStandardizingPath;
    NSDictionary *defaultAntigravityUsage = nil;
    NSDictionary *appTokens = nil;
    for (NSDictionary *profile in profiles) {
        NSString *profileID = profile[@"id"], *provider = profile[@"provider"];
        NSString *home = [profile[@"home"] stringByStandardizingPath];
        if (profileID.length == 0 || home.length == 0) continue;
        [liveIDs addObject:profileID];
        NSString *readerHome = self.profileReaderHomes[profileID];
        if (readerHome.length > 0 && ![readerHome isEqualToString:home]) {
            [self.claudeProfileReaders removeObjectForKey:profileID];
            [self.codexProfileReaders removeObjectForKey:profileID];
            [self.codexProfileRateReaders[profileID] stop];
            [self.codexProfileRateReaders removeObjectForKey:profileID];
            [self.codexProfileLiveUsages removeObjectForKey:profileID];
            [self.antigravityProfileUsages removeObjectForKey:profileID];
            [self.antigravityPendingRequests removeObjectForKey:profileID];
        }
        self.profileReaderHomes[profileID] = home;
        NSDictionary *usage = nil;
        if ([provider isEqualToString:CCPetsProfileProviderClaude]) {
            if ([home isEqualToString:defaultClaude]) usage = self.claudeUsage;
            else {
                ClaudeUsageReader *reader = self.claudeProfileReaders[profileID];
                if (!reader) {
                    reader = [[ClaudeUsageReader alloc] initWithConfigDirectory:home];
                    reader.persistsCache = YES;
                    self.claudeProfileReaders[profileID] = reader;
                }
                usage = [reader refreshWithFullAggregation];
            }
        } else if ([provider isEqualToString:CCPetsProfileProviderCodex]) {
            if ([home isEqualToString:defaultCodex]) usage = self.codexUsage;
            else {
                CodexUsageReader *reader = self.codexProfileReaders[profileID];
                if (!reader) {
                    reader = [[CodexUsageReader alloc] initWithCodexHome:home];
                    reader.persistsCache = YES;
                    self.codexProfileReaders[profileID] = reader;
                }
                usage = [reader refreshWithFullDiscovery];
                NSDictionary *live = self.codexProfileLiveUsages[profileID];
                usage = ApplyLiveCodexUsage(usage, live);
                CCPetsCodexRateLimitsReader *rateReader = self.codexProfileRateReaders[profileID];
                if (!rateReader) {
                    rateReader = [[CCPetsCodexRateLimitsReader alloc] initWithCodexHome:home];
                    __weak typeof(self) weakSelf = self;
                    NSString *capturedID = [profileID copy];
                    rateReader.liveUsageHandler = ^(NSDictionary *liveUsage) {
                        dispatch_async(weakSelf.queue, ^{
                            typeof(self) strongSelf = weakSelf;
                            if (!strongSelf || !strongSelf.started) return;
                            strongSelf.codexProfileLiveUsages[capturedID] = liveUsage;
                            NSMutableDictionary *updated = [strongSelf.profileUsages mutableCopy] ?: [NSMutableDictionary dictionary];
                            NSDictionary *session = strongSelf.codexProfileReaders[capturedID].usage;
                            updated[capturedID] = ApplyLiveCodexUsage(session, liveUsage);
                            strongSelf.profileUsages = updated;
                            [strongSelf publishChange];
                        });
                    };
                    self.codexProfileRateReaders[profileID] = rateReader;
                }
                [rateReader refresh];
            }
        } else if ([provider isEqualToString:CCPetsProfileProviderAntigravity]) {
            usage = self.antigravityProfileUsages[profileID];
            if (AntigravityHomeMatches(home, DefaultAntigravityConfigDirectory())) defaultAntigravityUsage = usage;
            if (AntigravityHomeMatches(home, DefaultAntigravityAppConfigDirectory())) appTokens = usage[@"appTokenUsage"];
            [self requestAntigravityUsageForProfile:profileID home:home];
        }
        if (usage) usages[profileID] = usage;
    }
    for (NSString *profileID in self.claudeProfileReaders.allKeys.copy) {
        if (![liveIDs containsObject:profileID]) [self.claudeProfileReaders removeObjectForKey:profileID];
    }
    for (NSString *profileID in self.codexProfileReaders.allKeys.copy) {
        if (![liveIDs containsObject:profileID]) {
            [self.codexProfileReaders removeObjectForKey:profileID];
            [self.codexProfileRateReaders[profileID] stop];
            [self.codexProfileRateReaders removeObjectForKey:profileID];
            [self.codexProfileLiveUsages removeObjectForKey:profileID];
            [self.profileReaderHomes removeObjectForKey:profileID];
        }
    }
    for (NSString *profileID in self.profileReaderHomes.allKeys.copy) {
        if ([liveIDs containsObject:profileID]) continue;
        [self.profileReaderHomes removeObjectForKey:profileID];
        [self.antigravityProfileUsages removeObjectForKey:profileID];
        [self.antigravityPendingRequests removeObjectForKey:profileID];
    }
    [self setUsage:defaultAntigravityUsage forProvider:@"Antigravity"];
    [self setUsage:appTokens ? @{@"tokenUsage": appTokens} : nil forProvider:@"Antigravity App"];
    self.profiles = profiles;
    self.profileUsages = usages;
}
// changed=YES 表示额度文件确实变了（VNODE 事件），跳过 stat 比较；
// aggregate=YES 表示这是手动刷新/面板打开/兜底轮询，Token 聚合要绕过节流立即重算。
- (NSDictionary *)readClaudeUsageChanged:(BOOL)changed forcingAggregation:(BOOL)aggregate {
    NSString *path = ClaudeUsagePathForConfigDirectory(DefaultClaudeConfigDirectory());
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
    NSTimeInterval modifiedAt = [attributes[NSFileModificationDate] timeIntervalSince1970];
    BOOL unchanged = size == self.claudeSize && modifiedAt == self.claudeModifiedAt;
    self.claudeSize = size;
    self.claudeModifiedAt = modifiedAt;
    if (!changed && !aggregate && unchanged && self.claudeUsage) return self.claudeUsage;
    return aggregate ? [self.claudeReader refreshWithFullAggregation] : [self.claudeReader refresh];
}
- (void)startCodexStream {
    if (self.codexStream) return;
    NSString *sessionsPath = self.codexReader.sessionsURL.path;
    BOOL isDirectory = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:sessionsPath isDirectory:&isDirectory] ||
        !isDirectory) return;
    FSEventStreamContext context = {0, (__bridge void *)self, NULL, NULL, NULL};
    NSArray *paths = @[sessionsPath];
    FSEventStreamCreateFlags flags =
        kFSEventStreamCreateFlagFileEvents |
        kFSEventStreamCreateFlagNoDefer |
        kFSEventStreamCreateFlagUseCFTypes;
    self.codexStream = FSEventStreamCreate(NULL, CodexEventsCallback, &context,
        (__bridge CFArrayRef)paths, kFSEventStreamEventIdSinceNow, 0.5, flags);
    if (!self.codexStream) return;
    // 回调直接落在读取队列上，省掉一次跳转，也保证 reader 只被这条队列访问。
    FSEventStreamSetDispatchQueue(self.codexStream, self.queue);
    if (!FSEventStreamStart(self.codexStream)) {
        FSEventStreamInvalidate(self.codexStream);
        FSEventStreamRelease(self.codexStream);
        self.codexStream = NULL;
    }
}
- (void)startClaudeSource {
    if (self.claudeSource || !self.started) return;
    // 只监听主账号那一份；其他配置目录写的是各自的文件。
    NSString *path = ClaudeUsagePathForConfigDirectory(DefaultClaudeConfigDirectory());
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
    }
    int descriptor = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (descriptor < 0) return;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, descriptor,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_DELETE |
        DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE, self.queue);
    if (!source) {
        close(descriptor);
        return;
    }
    self.claudeSource = source;
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_source_t current = strongSelf.claudeSource;
        if (!current) return;
        unsigned long flags = dispatch_source_get_data(current);
        strongSelf.claudeUsage = [strongSelf readClaudeUsageChanged:YES forcingAggregation:NO];
        [strongSelf publishChange];
        if (flags & (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE)) {
            strongSelf.claudeSource = nil;
            dispatch_source_cancel(current);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                strongSelf.queue, ^{ [weakSelf startClaudeSource]; });
        }
    });
    dispatch_source_set_cancel_handler(source, ^{ close(descriptor); });
    dispatch_resume(source);
}
// 立即返回：首次聚合可能要几秒，桌宠窗口不该等它。
- (void)start {
    if (self.started) return;
    self.started = YES;
    dispatch_async(self.queue, ^{ [self refreshOnQueue]; });
}
- (void)refreshNow {
    dispatch_async(self.queue, ^{ [self refreshOnQueue]; });
}
// Hook 只证明发出事件的账号有活动。沿用 15 秒合并间隔，但不要连带启动
// 其他账号的命令行查询或重扫它们的转录。手动刷新和定时兜底仍覆盖所有账号。
- (void)refreshAfterActivityForProfile:(NSString *)profileID {
    if (!profileID.length) return;
    dispatch_async(self.queue, ^{
        if (!self.started) return;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSNumber *previous = self.lastActivityRefresh[profileID];
        if (previous && now - previous.doubleValue < 15) return;
        for (NSDictionary *profile in self.profiles) {
            if (![profile[@"id"] isEqual:profileID]) continue;
            self.lastActivityRefresh[profileID] = @(now);
            NSString *provider = profile[@"provider"];
            NSString *home = self.profileReaderHomes[profileID];
            if ([provider isEqual:CCPetsProfileProviderAntigravity]) {
                if (home.length) [self requestAntigravityUsageForProfile:profileID home:home];
                return;
            }
            NSMutableDictionary *updated = self.profileUsages.mutableCopy;
            if ([provider isEqual:CCPetsProfileProviderCodex]) {
                CodexUsageReader *reader = self.codexProfileReaders[profileID];
                if (reader) {
                    updated[profileID] = ApplyLiveCodexUsage([reader refreshWithFullDiscovery],
                        self.codexProfileLiveUsages[profileID]);
                    [self.codexProfileRateReaders[profileID] refresh];
                } else {
                    self.codexUsage = [self usageByApplyingLiveCodexUsage:[self.codexReader refreshWithFullDiscovery]];
                    [self.codexRateLimitsReader refresh];
                }
            } else if ([provider isEqual:CCPetsProfileProviderClaude]) {
                ClaudeUsageReader *reader = self.claudeProfileReaders[profileID];
                if (reader) updated[profileID] = [reader refreshWithFullAggregation];
                else self.claudeUsage = [self readClaudeUsageChanged:NO forcingAggregation:YES];
            }
            self.profileUsages = updated;
            [self publishChange];
            return;
        }
    });
}
- (void)refreshOnQueue {
    if (!self.started) return;
    CCPetsRefreshProfileAuthenticationModes(CCPetsProfiles());
    // 手动刷新、面板打开和 120 秒兜底都走全量路径，Token 聚合的节流只约束 FSEvents 热路径。
    BOOL hasDefaultCodex = HasRegisteredDefaultProfile(CCPetsProfileProviderCodex);
    BOOL hasDefaultClaude = HasRegisteredDefaultProfile(CCPetsProfileProviderClaude);
    self.codexUsage = hasDefaultCodex ? [self usageByApplyingLiveCodexUsage:
        [self.codexReader refreshWithFullDiscovery]] : nil;
    if (hasDefaultCodex) [self.codexRateLimitsReader refresh];
    self.claudeUsage = hasDefaultClaude
        ? [self readClaudeUsageChanged:NO forcingAggregation:YES] : nil;
    [self refreshProfileUsages];
    [self.lastActivityRefresh removeAllObjects];
    NSNumber *now = @(NSProcessInfo.processInfo.systemUptime);
    for (NSString *profileID in self.profileReaderHomes) self.lastActivityRefresh[profileID] = now;
    if (hasDefaultCodex && !self.codexStream) [self startCodexStream];
    if (hasDefaultClaude && !self.claudeSource) [self startClaudeSource];
    if (!hasDefaultCodex && self.codexStream) {
        FSEventStreamStop(self.codexStream);
        FSEventStreamInvalidate(self.codexStream);
        FSEventStreamRelease(self.codexStream);
        self.codexStream = NULL;
    }
    if (!hasDefaultClaude && self.claudeSource) {
        dispatch_source_cancel(self.claudeSource);
        self.claudeSource = nil;
    }
    self.publishedSnapshot = nil;
    [self publishChange];
}
// 同步收尾：退出时要保证事件源在进程消失之前真的停掉，而它们只能在读取队列上安全拆除。
- (void)stop {
    if (!self.started) return;
    self.started = NO;
    // dealloc 也会走到这里，block 里不能强引用 self——那会在析构途中把它再 retain 一次。
    __unsafe_unretained typeof(self) unsafeSelf = self;
    dispatch_sync(self.queue, ^{ [unsafeSelf teardownSources]; });
}
- (void)teardownSources {
    [self.codexRateLimitsReader stop];
    for (CCPetsCodexRateLimitsReader *reader in self.codexProfileRateReaders.allValues) {
        [reader stop];
    }
    if (self.codexStream) {
        FSEventStreamStop(self.codexStream);
        FSEventStreamInvalidate(self.codexStream);
        FSEventStreamRelease(self.codexStream);
        self.codexStream = NULL;
    }
    if (self.claudeSource) {
        dispatch_source_cancel(self.claudeSource);
        self.claudeSource = nil;
    }
    [self.antigravityPendingRequests removeAllObjects];
}
- (void)dealloc {
    [self stop];
}
@end
