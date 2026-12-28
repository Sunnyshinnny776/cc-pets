#import "CCPetsUsage+Internal.h"
#import "CCPetsPaths.h"
#import <sys/stat.h>

// MARK: - Claude Code 本地 Token 统计
//
// 数据源是 ~/.claude/projects/<编码后的 cwd>/<session-uuid>.jsonl，以及同级的
// <session-uuid>/subagents/agent-*.jsonl（子 agent 的转录，见 RecentClaudeTranscriptURLs）。
// 每条 type=assistant 的行带 timestamp 和 message.usage，是**单次请求的增量**，
// 与 Codex 的会话累计值不同，因此必须逐条落窗口累加，不能取末行。
//
// 关键差异：Claude 的 --resume / fork / compact 会把旧行原样复制进新文件，本机实测
// 5575 行里有 692 行重复（12%）。不去重的话 7 天用量会虚高一成以上，所以按
// message.id 和请求标识（requestId 优先，其次 requestRef）去重。一次请求可能拆成多行、
// 各带一份递增的 usage 快照，所以去重是**逐字段取最大值合并**而不是丢弃后续行，
// 详见 ClaudeTokenTotals。

// v3 改用 requestRef 合并缺少 requestId 的请求，旧缓存只存了行级散列，必须重读日志。
static const NSInteger ClaudeRecordCacheVersion = 3;
// 缓存里的保留键：模型名表。键不是路径，清理失效路径时要跳过它。
static NSString *const ClaudeModelTableKey = @"~models";
static const uint32_t ClaudeUnknownModel = UINT32_MAX;

// 模型名表只增不减，下标一旦发出去就不能变（记录里存的就是下标）。
NSArray<NSString *> *ClaudeModelNames(NSDictionary *cache) {
    NSDictionary *table = [cache[ClaudeModelTableKey] isKindOfClass:NSDictionary.class]
        ? cache[ClaudeModelTableKey] : nil;
    return [table[@"names"] isKindOfClass:NSArray.class] ? table[@"names"] : @[];
}

// 清掉已经不在扫描范围里的文件条目。模型名表不是路径，必须留着：删了它，已有记录里存的
// 下标就对不上名字了。
void PruneClaudeRecordCache(NSMutableDictionary *cache, NSSet<NSString *> *livePaths) {
    for (NSString *path in cache.allKeys) {
        if ([path isEqualToString:ClaudeModelTableKey]) continue;
        if (![livePaths containsObject:path]) [cache removeObjectForKey:path];
    }
}

static uint32_t ClaudeModelIndex(NSMutableDictionary *cache, NSString *model) {
    if (model.length == 0) return ClaudeUnknownModel;
    NSArray<NSString *> *names = ClaudeModelNames(cache);
    NSUInteger index = [names indexOfObject:model];
    if (index != NSNotFound) return (uint32_t)index;
    // 换成不可变副本再存：落盘读回的容器可变性不可靠（见 MakeCachedRecordsMutable 的注释）。
    cache[ClaudeModelTableKey] = @{@"names": [names arrayByAddingObject:model]};
    return (uint32_t)names.count;
}

// 去重键存 64 位散列而不是原字符串：近 7 天约 5.5k 条记录，散列后每条 64 字节（含模型下标）、
// 常驻约 344KB；64 位空间下这个量级的碰撞概率约 1e-12，可以忽略。用量页另有一份 90 天的
// 记录缓存（claude-models），大小随天数大致线性增长，同量级下是这份的十几倍。
static uint64_t ClaudeIdentityHash(NSString *first, NSString *second) {
    uint64_t hash = 1469598103934665603ULL;
    for (NSString *part in @[first ?: @"", @"\n", second ?: @""]) {
        const char *bytes = part.UTF8String;
        for (const char *cursor = bytes; cursor && *cursor; cursor++) {
            hash ^= (uint64_t)(unsigned char)*cursor;
            hash *= 1099511628211ULL;
        }
    }
    return hash;
}

static unsigned long long ClaudeCount(NSDictionary *usage, NSString *key) {
    NSNumber *number = [usage[key] isKindOfClass:NSNumber.class] ? usage[key] : nil;
    return number.unsignedLongLongValue;
}

// message.usage 的顶层就是该次请求的聚合值，内层 iterations 是明细，不能再加一遍。
static BOOL ClaudeRecordFromLine(NSData *lineData, ClaudeTokenRecord *record, NSString **outModel) {
    if (lineData.length == 0) return NO;
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        marker = [@"\"type\":\"assistant\"" dataUsingEncoding:NSUTF8StringEncoding];
    });
    if ([lineData rangeOfData:marker options:0 range:NSMakeRange(0, lineData.length)].location ==
        NSNotFound) return NO;
    id rootValue = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
    if (![rootValue isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *root = rootValue;
    if (![root[@"type"] isKindOfClass:NSString.class] ||
        ![root[@"type"] isEqualToString:@"assistant"]) return NO;
    NSDictionary *message = [root[@"message"] isKindOfClass:NSDictionary.class]
        ? root[@"message"] : nil;
    NSDictionary *usage = [message[@"usage"] isKindOfClass:NSDictionary.class]
        ? message[@"usage"] : nil;
    NSDate *date = ISO8601Timestamp(root[@"timestamp"]);
    if (!usage || !date) return NO;

    NSString *identifier = [message[@"id"] isKindOfClass:NSString.class] ? message[@"id"] : nil;
    NSString *requestIdentifier = [root[@"requestId"] isKindOfClass:NSString.class]
        ? root[@"requestId"] : nil;
    // 部分服务只写 requestRef。同一请求的不同内容块有各自的 uuid，不能用它们区分请求。
    NSString *uuid = [root[@"uuid"] isKindOfClass:NSString.class] ? root[@"uuid"] : nil;
    record->timestamp = date.timeIntervalSince1970;
    if (identifier.length && requestIdentifier.length) {
        record->identity = ClaudeIdentityHash(identifier, requestIdentifier);
    } else if (identifier.length && [root[@"requestRef"] isKindOfClass:NSString.class] &&
        [root[@"requestRef"] length]) {
        record->identity = ClaudeIdentityHash(identifier, root[@"requestRef"]);
        record->legacyIdentity = requestIdentifier
            ? ClaudeIdentityHash(identifier, requestIdentifier) : ClaudeIdentityHash(uuid, nil);
    } else {
        record->identity = ClaudeIdentityHash(uuid, nil);
    }
    record->input = ClaudeCount(usage, @"input_tokens");
    record->output = ClaudeCount(usage, @"output_tokens");
    record->cacheRead = ClaudeCount(usage, @"cache_read_input_tokens");
    record->cacheWrite = ClaudeCount(usage, @"cache_creation_input_tokens");
    if (outModel) *outModel = [message[@"model"] isKindOfClass:NSString.class] ? message[@"model"] : nil;
    return YES;
}

// 收集目录内 mtime 落在窗口内的 .jsonl；顺带把子目录交给调用方（传 nil 表示不关心），
// 省一次 readdir。
static void AppendRecentTranscriptsInDirectory(NSURL *directory, NSTimeInterval earliest,
    NSMutableArray<NSURL *> *urls, NSMutableArray<NSURL *> *outSubdirectories) {
    NSArray<NSURLResourceKey> *keys = @[NSURLContentModificationDateKey, NSURLIsRegularFileKey,
        NSURLIsDirectoryKey];
    NSArray<NSURL *> *contents = [NSFileManager.defaultManager contentsOfDirectoryAtURL:directory
        includingPropertiesForKeys:keys options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    for (NSURL *url in contents) {
        NSDictionary *values = [url resourceValuesForKeys:keys error:nil];
        if ([values[NSURLIsDirectoryKey] boolValue]) {
            [outSubdirectories addObject:url];
            continue;
        }
        if (![url.pathExtension.lowercaseString isEqualToString:@"jsonl"]) continue;
        if (![values[NSURLIsRegularFileKey] boolValue]) continue;
        NSDate *modified = values[NSURLContentModificationDateKey];
        if (modified && modified.timeIntervalSince1970 < earliest) continue;
        [urls addObject:url];
    }
}

// 只看 mtime 落在窗口内的转录文件。本机 76 个文件里近 7 天只有 44 个，目录遍历约 3ms。
//
// 子 agent（Task/Explore）的转录不写进主会话文件，而是单独落在
// <project>/<session-uuid>/subagents/agent-*.jsonl，只扫项目目录一层的话它们一条都进不来
// ——本机主会话文件里 isSidechain 的行数为 0，漏掉的就是全部子 agent 用量（历史上单个
// 文件到过 269 万 token）。
//
// 下钻哪些会话由主会话文件 <session-uuid>.jsonl 的 mtime 决定：Task 的调用和结果都会写进
// 主会话文件，主文件不在窗口内，它的子 agent 也不可能在。projects/ 目录只增不减（本机
// 99 个会话里近 8 天只有 27 个），无条件下钻等于给每个历史会话都白跑一次 readdir，而且
// 多数子目录压根不是 subagents（本机 13 个里 7 个是 tool-results/memory）。
// 不能改用 <session-uuid>/ 目录自身的 mtime 剪枝：目录 mtime 只在直接子项增删时更新，
// 往已有 agent-*.jsonl 追加写不会动它，正在跑的长任务会被剪掉。
// earliest 的口径与 RecentCodexSessionURLs 一致，由调用方按展示模式和归档状态算好。
NSArray<NSURL *> *RecentClaudeTranscriptURLs(NSURL *projectsURL,
    NSTimeInterval earliest) {
    NSArray<NSURL *> *projects = [NSFileManager.defaultManager contentsOfDirectoryAtURL:projectsURL
        includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSURL *project in projects) {
        NSNumber *isDirectory = nil;
        if (![project getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil]) continue;
        if (!isDirectory.boolValue) continue;
        NSMutableArray<NSURL *> *sessions = [NSMutableArray array];
        NSUInteger firstIndex = urls.count;
        AppendRecentTranscriptsInDirectory(project, earliest, urls, sessions);
        NSMutableSet<NSString *> *activeSessions = [NSMutableSet set];
        for (NSUInteger index = firstIndex; index < urls.count; index++) {
            [activeSessions addObject:urls[index].URLByDeletingPathExtension.lastPathComponent];
        }
        for (NSURL *session in sessions) {
            if (![activeSessions containsObject:session.lastPathComponent]) continue;
            AppendRecentTranscriptsInDirectory(
                [session URLByAppendingPathComponent:@"subagents" isDirectory:YES],
                earliest, urls, nil);
        }
    }
    return urls;
}

static NSNumber *ClaudeFileMTime(const struct stat *info) {
    return @(info->st_mtimespec.tv_sec * 1000000000LL + info->st_mtimespec.tv_nsec);
}

// 只解析打开时已有的字节，追加中的尾行留到下次从最后一个换行符续读。
static BOOL RefreshClaudeFile(NSURL *url, NSMutableDictionary *cache, NSDictionary *cached) {
    struct stat file;
    if (stat(url.fileSystemRepresentation, &file) || !S_ISREG(file.st_mode)) return NO;
    unsigned long long size = file.st_size;
    unsigned long long offset = [cached[@"offset"] unsignedLongLongValue];
    // 文件轮转或被截短时不沿用旧偏移。
    BOOL sameFile = !cached[@"inode"] || ([cached[@"inode"] isEqual:@(file.st_ino)] &&
        [cached[@"device"] isEqual:@(file.st_dev)]);
    NSNumber *modified = ClaudeFileMTime(&file);
    if (!sameFile || offset > size ||
        (offset == size && cached[@"mtime"] && ![cached[@"mtime"] isEqual:modified])) {
        cached = nil;
        offset = 0;
    }
    if (cached && offset == size) return YES;

    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if (!handle) return NO;
    struct stat opened;
    if (fstat(handle.fileDescriptor, &opened) || opened.st_ino != file.st_ino ||
        opened.st_dev != file.st_dev || opened.st_size < file.st_size ||
        (offset && ![handle seekToOffset:offset error:nil])) {
        [handle closeFile];
        return NO;
    }

    // 临时缓冲只保存新增的定长记录。读失败时不提交模型下标、记录或偏移。
    NSMutableData *delta = [NSMutableData data];
    NSMutableDictionary *models = [NSMutableDictionary dictionary];
    if (cache[ClaudeModelTableKey]) models[ClaudeModelTableKey] = cache[ClaudeModelTableKey];
    unsigned long long consumed = 0;
    BOOL complete = ReadUsageLines(handle, size - offset, NO, ^(NSData *line) {
        ClaudeTokenRecord record = {0};
        NSString *model = nil;
        if (ClaudeRecordFromLine(line, &record, &model) && !(model.length && IsPseudoModelName(model))) {
            record.model = ClaudeModelIndex(models, model);
            [delta appendBytes:&record length:sizeof(record)];
        }
    }, &consumed);
    [handle closeFile];
    struct stat after;
    if (!complete || stat(url.fileSystemRepresentation, &after) || after.st_ino != file.st_ino ||
        after.st_dev != file.st_dev || after.st_size < file.st_size ||
        (after.st_size == file.st_size && ![ClaudeFileMTime(&after) isEqual:modified])) return NO;

    // 从磁盘恢复的 records 由 MakeCachedRecordsMutable 转成可变副本。
    NSMutableData *records = cached[@"records"];
    if (!records) records = delta;
    else if (delta.length) [records appendData:delta];
    if (models[ClaudeModelTableKey]) cache[ClaudeModelTableKey] = models[ClaudeModelTableKey];
    cache[url.path] = @{@"offset": @(offset + consumed), @"records": records,
        @"v": @(ClaudeRecordCacheVersion), @"device": @(file.st_dev), @"inode": @(file.st_ino),
        @"mtime": modified};
    return YES;
}

NSData *ClaudeRecordsForFile(NSURL *url, NSMutableDictionary *cache, BOOL *incomplete) {
    NSDictionary *cached = cache[url.path];
    if (![cached[@"v"] isEqual:@(ClaudeRecordCacheVersion)] ||
        ![cached[@"records"] isKindOfClass:NSData.class] ||
        [cached[@"records"] length] % sizeof(ClaudeTokenRecord) ||
        ![cached[@"offset"] isKindOfClass:NSNumber.class]) cached = nil;
    if (!RefreshClaudeFile(url, cache, cached)) {
        *incomplete = YES;
        return cached[@"records"];
    }
    return cache[url.path][@"records"];
}

// 旧归档可能是唯一剩下的历史数据。只在能用现存日志复现旧值时才下调，
// 复算时仍按旧身份跨文件去重，避免把 fork 副本当成已经清理掉的请求。
NSArray<NSData *> *ClaudeLegacyRecordSets(NSArray<NSData *> *recordSets) {
    NSMutableArray *legacy = nil;
    for (NSUInteger i = 0; i < recordSets.count; i++) {
        NSData *data = recordSets[i];
        const ClaudeTokenRecord *records = data.bytes;
        NSMutableData *copy = nil;
        for (NSUInteger j = 0; j < data.length / sizeof(ClaudeTokenRecord); j++) {
            if (!records[j].legacyIdentity) continue;
            if (!copy) copy = [data mutableCopy];
            ((ClaudeTokenRecord *)copy.mutableBytes)[j].identity = records[j].legacyIdentity;
        }
        if (copy) {
            if (!legacy) legacy = [recordSets mutableCopy];
            legacy[i] = copy;
        }
    }
    return legacy;
}

// 同一次请求会被拆成多行写入（thinking / text / tool_use 各一行），每行都带一份 usage
// 快照，而这些快照是**递增的**：本机实测有 14 组末行的 output_tokens 远大于首行
// （6→235、3→1870），首行取到的是流式过程中的中间值。因此同 identity 的多行必须逐字段
// 取最大值合并，只保留第一条会少算——全量口径下少算 16060 个 output token。
// 取 max 而不是"取最后一行"：fork/resume 会把旧行复制进新文件，跨文件的行序没有保证。
NSData *ClaudeMergedRecords(NSArray<NSData *> *recordSets, NSTimeInterval start,
    NSTimeInterval end) {
    NSMutableDictionary<NSNumber *, NSNumber *> *slots = [NSMutableDictionary dictionary];
    NSMutableData *merged = [NSMutableData data];
    for (NSData *data in recordSets) {
        const ClaudeTokenRecord *records = data.bytes;
        NSUInteger count = data.length / sizeof(ClaudeTokenRecord);
        for (NSUInteger index = 0; index < count; index++) {
            const ClaudeTokenRecord *record = &records[index];
            if (record->timestamp < start || record->timestamp >= end) continue;
            NSNumber *identity = @(record->identity);
            NSNumber *slot = slots[identity];
            if (!slot) {
                slots[identity] = @(merged.length / sizeof(ClaudeTokenRecord));
                [merged appendBytes:record length:sizeof(*record)];
                continue;
            }
            // append 可能搬动缓冲区，基址每次重新取。
            ClaudeTokenRecord *target =
                (ClaudeTokenRecord *)merged.mutableBytes + slot.unsignedIntegerValue;
            target->input = MAX(target->input, record->input);
            target->output = MAX(target->output, record->output);
            target->cacheRead = MAX(target->cacheRead, record->cacheRead);
            target->cacheWrite = MAX(target->cacheWrite, record->cacheWrite);
            // 同一次请求只可能是一个模型；先出现的行没带 model（unknown）时，用后面带的补上。
            if (target->model == ClaudeUnknownModel) target->model = record->model;
        }
    }
    return merged;
}

static NSDictionary *ClaudeTokenTotals(NSArray<NSData *> *recordSets, NSTimeInterval start,
    NSTimeInterval end) {
    NSData *merged = ClaudeMergedRecords(recordSets, start, end);
    unsigned long long input = 0, output = 0, cacheRead = 0, cacheWrite = 0;
    const ClaudeTokenRecord *unique = merged.bytes;
    for (NSUInteger index = 0; index < merged.length / sizeof(ClaudeTokenRecord); index++) {
        input += unique[index].input;
        output += unique[index].output;
        cacheRead += unique[index].cacheRead;
        cacheWrite += unique[index].cacheWrite;
    }
    // 不输出 reasoning_output_tokens：Claude 的思考 token 已经计入 output_tokens，
    // 单列一个恒为 0 的字段会让人误以为没统计。
    return @{
        @"input_tokens": @(input),
        @"cached_input_tokens": @(cacheRead),
        @"cache_write_input_tokens": @(cacheWrite),
        @"output_tokens": @(output),
        @"total_tokens": @(input + output + cacheRead + cacheWrite),
        @"request_count": @(merged.length / sizeof(ClaudeTokenRecord))
    };
}

static NSArray<NSDictionary *> *ClaudeDailyTokenSeries(NSArray<NSData *> *recordSets,
    NSTimeInterval start, NSTimeInterval end) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableArray<NSDictionary *> *series = [NSMutableArray array];
    NSDate *cursor = [NSDate dateWithTimeIntervalSince1970:start];
    while (cursor.timeIntervalSince1970 < end) {
        NSDate *next = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:cursor options:0];
        if (!next) break;
        NSTimeInterval bucketEnd = fmin(end, next.timeIntervalSince1970);
        [series addObject:@{ @"timestamp": @(cursor.timeIntervalSince1970),
            @"totals": ClaudeTokenTotals(recordSets, cursor.timeIntervalSince1970, bucketEnd) }];
        cursor = next;
    }
    return series;
}

@interface ClaudeUsageReader ()
@property NSString *configDirectory;
@property NSMutableDictionary *recordCache;
@property NSString *recordCachePath;
@property NSTimeInterval recordCacheSavedAt;
@property NSMutableDictionary *monthlyArchive;
@property NSString *monthlyArchivePath;
@property NSDictionary *tokenUsage;
@property NSString *tokenWindowIdentity;
@property NSTimeInterval tokenComputedAt;
@property BOOL forcesTokenAggregation;
@end

@implementation ClaudeUsageReader
- (instancetype)init {
    return [self initWithConfigDirectory:DefaultClaudeConfigDirectory()];
}
- (instancetype)initWithConfigDirectory:(NSString *)configDirectory {
    if ((self = [super init])) {
        _configDirectory = configDirectory.stringByStandardizingPath;
        _projectsURL = [NSURL fileURLWithPath:[_configDirectory stringByAppendingPathComponent:@"projects"]];
        _recordCachePath = TokenSummaryCachePath(@"claude", _projectsURL.path);
        _recordCache = LoadTokenSummaryCache(_recordCachePath);
        MakeCachedRecordsMutable(_recordCache);
        _monthlyArchivePath = MonthlyUsageArchivePath(@"claude", _projectsURL.path);
        _monthlyArchive = LoadTokenSummaryCache(_monthlyArchivePath);
    }
    return self;
}
- (NSDictionary *)aggregateForLimits:(NSDictionary *)limits {
    NSDictionary *five = [limits[@"fiveHour"] isKindOfClass:NSDictionary.class]
        ? limits[@"fiveHour"] : nil;
    NSDictionary *week = [limits[@"week"] isKindOfClass:NSDictionary.class] ? limits[@"week"] : nil;
    NSTimeInterval fiveStart = 0, fiveEnd = 0, weekStart = 0, weekEnd = 0;
    // Claude 的 rate_limits 没有 window_minutes，窗长按官方订阅固定为 5 小时 / 7 天。
    // 窗口不可用时退化成滚动窗口，Token 是本机数据，不跟着官方额度一起变成 `--`。
    TokenWindowOrFallback(five, FiveHourWindowMinutes, &fiveStart, &fiveEnd);
    TokenWindowOrFallback(week, SevenDayWindowMinutes, &weekStart, &weekEnd);
    // 自然日窗口和额度无关，即使两个额度窗口都不可用也照样统计。
    BOOL apiMode = ProfileShowsAPIUsage(@"claude", self.configDirectory);
    NSDictionary *monthWindows = CalendarMonthWindows(0);
    NSTimeInterval monthStart = [monthWindows[@"monthStart"] doubleValue];
    NSTimeInterval monthCurveEnd = [monthWindows[@"monthCurveEnd"] doubleValue];
    NSTimeInterval monthComparableEnd = [monthWindows[@"monthComparableEnd"] doubleValue];
    NSTimeInterval previousMonthStart = [monthWindows[@"previousMonthStart"] doubleValue];
    NSTimeInterval previousMonthEnd = [monthWindows[@"previousMonthEnd"] doubleValue];
    NSString *previousMonthKey = MonthArchiveKey(previousMonthStart);
    NSDictionary *previousArchive = self.monthlyArchive[previousMonthKey];
    NSArray<NSDictionary *> *archivedDaily = apiMode &&
        [previousArchive[@"daily"] isKindOfClass:NSArray.class] ? previousArchive[@"daily"] : nil;
    // 上月归档缺失或去重规则升级时才回溯上月。
    BOOL buildsArchive = apiMode && (!archivedDaily ||
        [previousArchive[@"recordVersion"] integerValue] < ClaudeRecordCacheVersion);
    NSTimeInterval earliest = buildsArchive ? previousMonthStart
        : (apiMode ? fmin(monthStart, RollingTokenWindowFloor()) : RollingTokenWindowFloor());
    NSArray<NSURL *> *urls = RecentClaudeTranscriptURLs(self.projectsURL, earliest);
    NSMutableArray<NSData *> *recordSets = [NSMutableArray arrayWithCapacity:urls.count];
    NSMutableSet<NSString *> *livePaths = [NSMutableSet setWithCapacity:urls.count];
    BOOL incomplete = NO;
    for (NSURL *url in urls) @autoreleasepool {
        [livePaths addObject:url.path];
        NSData *records = ClaudeRecordsForFile(url, self.recordCache, &incomplete);
        if (records.length > 0) [recordSets addObject:records];
    }
    PruneClaudeRecordCache(self.recordCache, livePaths);
    NSTimeInterval savedAt = NSDate.date.timeIntervalSince1970;
    if (self.persistsCache && savedAt - self.recordCacheSavedAt >= TokenCacheSaveInterval) {
        self.recordCacheSavedAt = savedAt;
        SaveTokenSummaryCache(self.recordCache, self.recordCachePath);
    }
    NSTimeInterval todayStart = 0, rollingWeekStart = 0, rollingEnd = 0;
    RollingTokenWindows(&todayStart, &rollingWeekStart, &rollingEnd);
    // 与 Codex 侧同理：订阅视图下转录只回溯 8 天，月度口径既算不准也没人看。
    // 曲线同样铺满整个自然月，末尾没到的日子是 0。
    NSArray<NSDictionary *> *monthDaily = apiMode
        ? ClaudeDailyTokenSeries(recordSets, monthStart, monthCurveEnd) : @[];
    if (buildsArchive && !incomplete) {
        NSArray *previousDaily = ClaudeDailyTokenSeries(recordSets, previousMonthStart, monthStart);
        if (archivedDaily) {
            // 升级时逐日核对，日志已清理或不完整的日期保留原值。
            NSArray *legacy = ClaudeLegacyRecordSets(recordSets);
            NSArray *oldDaily = legacy ? ClaudeDailyTokenSeries(legacy, previousMonthStart, monthStart) : nil;
            NSMutableArray *repaired = [archivedDaily mutableCopy];
            for (NSUInteger i = 0; i < MIN(oldDaily.count, archivedDaily.count); i++) {
                if ([oldDaily[i] isEqual:archivedDaily[i]]) repaired[i] = previousDaily[i];
            }
            previousDaily = repaired;
        }
        self.monthlyArchive[previousMonthKey] = @{ @"daily": previousDaily,
            @"recordVersion": @(ClaudeRecordCacheVersion),
            @"totals": SummedDailyTokenSeries(previousDaily) };
        archivedDaily = previousDaily;
        PruneMonthlyArchive(self.monthlyArchive);
        if (self.persistsCache) {
            SaveTokenSummaryCache(self.monthlyArchive, self.monthlyArchivePath);
        }
    }
    NSDictionary *tokens = @{
        @"fiveHour": ClaudeTokenTotals(recordSets, fiveStart, fiveEnd),
        @"week": ClaudeTokenTotals(recordSets, weekStart, weekEnd),
        @"today": ClaudeTokenTotals(recordSets, todayStart, rollingEnd),
        @"recentWeek": ClaudeTokenTotals(recordSets, rollingWeekStart, rollingEnd),
        @"recentWeekStartsAt": @(rollingWeekStart),
        @"month": apiMode ? SummedDailyTokenSeries(monthDaily) : NSNull.null,
        @"monthComparable": apiMode
            ? SummedDailyTokenSeriesInRange(monthDaily, monthStart, monthComparableEnd)
            : NSNull.null,
        @"previousMonthToDate": archivedDaily
            ? SummedDailyTokenSeriesInRange(archivedDaily, previousMonthStart, previousMonthEnd)
            : NSNull.null,
        @"monthDaily": monthDaily,
        @"monthStartsAt": @(monthStart),
        @"monthComparableEndsAt": @(monthComparableEnd),
        @"previousMonthComparableEndsAt": @(previousMonthEnd),
        @"source": @"local"
    };
    if (!incomplete) return tokens;
    NSMutableDictionary *partial = tokens.mutableCopy;
    partial[@"incomplete"] = @YES;
    return partial;
}
- (NSDictionary *)refresh {
    // 额度快照是 statusline hook 写出来的（见 RecordClaudeUsage）：第三方 statusline 注入不
    // 进去、或者账号本身（API key / Bedrock / Vertex）就不带 rate_limits 时，这份文件永远
    // 不存在。而 Token 是本机从转录里数出来的，跟官方额度没有半点关系，不能被它一票否决
    // ——原先这里直接 return nil，面板上 Claude 整行（百分比、已用 Token、今日输入输出）
    // 全是 `--`，看起来像统计坏了。缺额度时百分比照样 `--`，用量正常显示。
    NSDictionary *limits = ClaudeRateLimitsForConfigDirectory(self.configDirectory) ?:
        @{@"fiveHour": NSNull.null, @"week": NSNull.null};
    NSString *identity = [NSString stringWithFormat:@"%@:%d", TokenWindowIdentity(limits),
        ProfileShowsAPIUsage(@"claude", self.configDirectory)];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    BOOL reusable = !self.forcesTokenAggregation && self.tokenUsage &&
        [identity isEqualToString:self.tokenWindowIdentity] &&
        now - self.tokenComputedAt < TokenAggregationInterval;
    if (!reusable) {
        self.tokenUsage = [self aggregateForLimits:limits];
        self.tokenWindowIdentity = identity;
        self.tokenComputedAt = now;
        self.forcesTokenAggregation = NO;
    }
    NSMutableDictionary *usage = [limits mutableCopy];
    usage[@"tokenUsage"] = self.tokenUsage;
    return usage;
}
- (NSDictionary *)refreshWithFullAggregation {
    self.forcesTokenAggregation = YES;
    return [self refresh];
}
@end
