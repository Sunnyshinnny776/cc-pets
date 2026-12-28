#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>
#import "CCPetsUsage+Internal.h"

static NSTimeInterval LineTimestamp(NSData *line) {
    if (line.length == 0) return 0;
    id root = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class]) return 0;
    NSDate *date = ISO8601Timestamp(((NSDictionary *)root)[@"timestamp"]);
    return date ? date.timeIntervalSince1970 : 0;
}

// pending 只保存跨块的未完行。换行查找永远只在新字节上进行，不能每读一块就从头扫。
NSMutableData *ConsumeUsageChunk(NSData *chunk, NSMutableData *pending, void (^consume)(NSData *)) {
    if (!chunk.length) return pending;
    const uint8_t *bytes = chunk.bytes;
    const uint8_t *end = bytes + chunk.length;
    const uint8_t *cursor = bytes;
    while (cursor < end) {
        const uint8_t *newline = memchr(cursor, '\n', end - cursor);
        if (!newline) {
            if (!pending) pending = [NSMutableData data];
            [pending appendBytes:cursor length:end - cursor];
            break;
        }
        @autoreleasepool {
            if (pending.length) {
                [pending appendBytes:cursor length:newline - cursor];
                consume(pending);
                pending = nil;
            } else if (newline != cursor) {
                consume([chunk subdataWithRange:NSMakeRange(cursor - bytes, newline - cursor)]);
            }
        }
        cursor = newline + 1;
    }
    return pending;
}

// 固定本轮可读字节数。写入端并发追加的部分留到下一轮，短读或失败不提交半份摘要。
BOOL ReadUsageLinesWithTail(NSFileHandle *handle, unsigned long long limit,
    void (^consume)(NSData *), unsigned long long *consumed, NSData **tail) {
    NSMutableData *pending = nil;
    unsigned long long read = 0;
    while (read < limit) {
        @autoreleasepool {
            NSError *error = nil;
            NSData *chunk = [handle readDataUpToLength:MIN(limit - read, UsageChunkSize) error:&error];
            if (error) return NO;
            if (!chunk.length) {
                if (limit != ULLONG_MAX) return NO;
                break;
            }
            read += chunk.length;
            pending = ConsumeUsageChunk(chunk, pending, consume);
        }
    }
    if (tail) *tail = pending;
    *consumed = read - pending.length;
    return YES;
}

BOOL ReadUsageLines(NSFileHandle *handle, unsigned long long limit, BOOL includeTail,
    void (^consume)(NSData *), unsigned long long *consumed) {
    NSData *tail = nil;
    if (!ReadUsageLinesWithTail(handle, limit, consume, consumed, &tail)) return NO;
    if (includeTail && tail.length) consume(tail);
    return YES;
}

static void AddTokenCounts(NSMutableDictionary *target, NSDictionary *counts) {
    for (NSString *key in TokenKeys()) {
        unsigned long long current = [target[key] unsignedLongLongValue];
        unsigned long long addition = [counts[key] unsignedLongLongValue];
        if (counts[key]) target[key] = @(current + addition);
    }
}

// total_token_usage 是会话内累计值，但同一个 rollout 文件里它会中途归零重来：resume 或
// 上下文压缩之后进程从头开始计数。本机近 14 天 106 个会话里 3 个如此，最狠的一个从
// 1098 万掉回 11 万——只认末行 total 的话，归零之前那一整段全被吞掉（该会话真实用量
// 约 1146 万，末行只有 47 万，漏掉 96%）。因此把会话按归零点切成若干段：段内仍然用
// 累计值（对重复写入的 token_count 幂等），段与段之间相加。
static BOOL TokenTotalsDidReset(NSDictionary *totals, NSDictionary *previous) {
    for (NSString *key in TokenKeys()) {
        if (!totals[key] || !previous[key]) continue;
        if ([totals[key] unsignedLongLongValue] < [previous[key] unsignedLongLongValue]) return YES;
    }
    return NO;
}

// 日桶除 Token 字段外还带 request_count，合并时要一起累加。
static void AddDailyTokenCounts(NSMutableDictionary *target, NSDictionary *counts) {
    AddTokenCounts(target, counts);
    if (!counts[@"request_count"]) return;
    target[@"request_count"] = @([target[@"request_count"] unsignedLongLongValue] +
        [counts[@"request_count"] unsignedLongLongValue]);
}

static NSString *DayBucketKey(NSTimeInterval dayStart) {
    return [NSString stringWithFormat:@"%.0f", dayStart];
}

// 每条实际请求只保留时间和六项增量，缓存里没有会话正文。字段顺序与 TokenKeys 一致。
// 只要调整记录布局或统计口径就要升级版本。旧缓存没有增量，必须从原始文件重建。
static const NSInteger TokenSummaryVersion = 3;
typedef struct {
    double time;
    uint64_t present;
    uint64_t counts[6];
} TokenDelta;

static void AppendDelta(NSMutableData *timeline, double time, NSDictionary *increment) {
    TokenDelta point = {.time = time};
    const NSArray<NSString *> *keys = TokenKeys();
    NSCAssert(keys.count == sizeof(point.counts) / sizeof(point.counts[0]), @"TokenDelta schema");
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSNumber *value = increment[keys[i]];
        if (!value) continue;
        point.present |= 1ULL << i;
        point.counts[i] = value.unsignedLongLongValue;
    }
    [timeline appendBytes:&point length:sizeof point];
}

// 同名文件可能已轮转，原地截断后重写也可能增长到旧偏移之后。
// 仅在续读时核对首尾各 4 KiB 的摘要，不保存日志原文。
NSData *UsageSessionAnchor(int fd, off_t size) {
    uint8_t bytes[8192];
    size_t head = MIN((off_t)4096, size);
    size_t tail = MIN((off_t)4096, size - (off_t)head);
    if (head && pread(fd, bytes, head, 0) != (ssize_t)head) return nil;
    if (tail && pread(fd, bytes + head, tail, size - tail) != (ssize_t)tail) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, (CC_LONG)(head + tail), hash);
    return [NSData dataWithBytes:hash length:sizeof hash];
}

NSData *UsageRecordDigest(NSData *timeline) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(timeline.bytes, (CC_LONG)timeline.length, hash);
    return [NSData dataWithBytes:hash length:sizeof hash];
}

static BOOL ValidCounts(NSDictionary *counts) {
    if (![counts isKindOfClass:NSDictionary.class]) return NO;
    for (id key in counts)
        if (![key isKindOfClass:NSString.class] || ![counts[key] isKindOfClass:NSNumber.class]) return NO;
    return YES;
}

static BOOL ValidBuckets(NSDictionary *days, BOOL byModel) {
    if (![days isKindOfClass:NSDictionary.class]) return NO;
    for (id key in days) {
        if (![key isKindOfClass:NSString.class]) return NO;
        if (byModel ? !ValidBuckets(days[key], NO) : !ValidCounts(days[key])) return NO;
    }
    return YES;
}

// 只标记当前进程里校验过的不可变快照。标记不会进入 plist，替换条目后必须重新校验。
static char VerifiedSummary;
static BOOL ValidSummary(NSDictionary *entry, BOOL trackModels) {
    if (objc_getAssociatedObject(entry, &VerifiedSummary))
        return !trackModels || [entry[@"tracksModels"] isEqual:@YES];
    if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"v"] isEqual:@(TokenSummaryVersion)] ||
        (trackModels && ![entry[@"tracksModels"] isEqual:@YES]) ||
        ![entry[@"size"] isKindOfClass:NSNumber.class] ||
        ![entry[@"offset"] isKindOfClass:NSNumber.class] ||
        [entry[@"offset"] unsignedLongLongValue] > [entry[@"size"] unsignedLongLongValue] ||
        ![entry[@"anchor"] isKindOfClass:NSData.class] ||
        (entry[@"model"] && ![entry[@"model"] isKindOfClass:NSString.class])) return NO;
    NSData *timeline = entry[@"timeline"];
    if (![timeline isKindOfClass:NSData.class] || timeline.length % sizeof(TokenDelta) ||
        ![entry[@"timelineHash"] isEqual:UsageRecordDigest(timeline)]) return NO;
    if (!timeline.length) return !entry[@"total"] && !entry[@"lastRequestTotal"];
    return ValidCounts(entry[@"total"]) && ValidCounts(entry[@"lastRequestTotal"]) &&
        [entry[@"end"] isKindOfClass:NSNumber.class] && ValidBuckets(entry[@"days"], NO) &&
        (![entry[@"tracksModels"] isEqual:@YES] || ValidBuckets(entry[@"modelDays"], YES));
}

static NSDictionary *VerifiedSnapshot(NSDictionary *entry) {
    NSDictionary *snapshot = [entry copy];
    objc_setAssociatedObject(snapshot, &VerifiedSummary, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return snapshot;
}

static NSDictionary *UsableSummary(NSDictionary *summary) {
    return summary[@"total"] ? summary : nil;
}

static NSNumber *ModificationTime(const struct stat *info) {
    return @(info->st_mtimespec.tv_sec * 1000000000LL + info->st_mtimespec.tv_nsec);
}

// 不是真实模型：Claude Code 给本地注入的消息打的占位名，没有对应的用量。
BOOL IsPseudoModelName(NSString *model) {
    return model.length == 0 || [model hasPrefix:@"<"];
}

// 每个回合开头 Codex 会写一行 turn_context，model 在它的 payload 里，和 token_count 不在同一行。
// 这行很大（带着整份沙箱 / 权限配置），先用标记过滤，只有命中的才值得做 JSON 解析。
static NSString *ModelFromTurnContextLine(NSData *lineData) {
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        marker = [@"\"turn_context\"" dataUsingEncoding:NSUTF8StringEncoding];
    });
    if ([lineData rangeOfData:marker options:0 range:NSMakeRange(0, lineData.length)].location ==
        NSNotFound) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    if (![root[@"type"] isEqual:@"turn_context"]) return nil;
    NSDictionary *payload = [root[@"payload"] isKindOfClass:NSDictionary.class] ? root[@"payload"] : nil;
    NSString *model = [payload[@"model"] isKindOfClass:NSString.class] ? payload[@"model"] : nil;
    return IsPseudoModelName(model) ? nil : model;
}

static NSDictionary *TokenCountsBySubtracting(NSDictionary *totals, NSDictionary *baseline);

// 同一批窗口只取一次快照。增量构建使用私有副本，读取失败时保留上一次完整结果。
NSDictionary *ReadCodexSessionSummary(NSURL *url, NSMutableDictionary *cache,
    BOOL trackModels, BOOL *failed) {
    NSDictionary *prior = cache[url.path];
    if (!ValidSummary(prior, trackModels)) prior = nil;
    else if (!objc_getAssociatedObject(prior, &VerifiedSummary)) {
        prior = VerifiedSnapshot(prior);
        cache[url.path] = prior;
    }
    struct stat info;
    if (stat(url.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode))
        return UsableSummary(prior);
    unsigned long long size = info.st_size;
    // prior 仅用于同一路径暂不可读时展示上次值。轮转或重写后绝不沿用旧偏移。
    NSDictionary *cached = prior;
    if (![cached[@"inode"] isEqual:@(info.st_ino)] || ![cached[@"device"] isEqual:@(info.st_dev)] ||
        [cached[@"size"] unsignedLongLongValue] > size) cached = nil;
    if (cached && [cached[@"size"] unsignedLongLongValue] == size) {
        if ([cached[@"mtime"] isEqual:ModificationTime(&info)]) {
            if (failed) *failed = NO;
            return UsableSummary(cached);
        }
        cached = nil;
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if (!handle) return UsableSummary(prior);
    int fd = handle.fileDescriptor;
    struct stat opened;
    if (fstat(fd, &opened) || opened.st_ino != info.st_ino || opened.st_dev != info.st_dev ||
        opened.st_size < info.st_size) {
        [handle closeFile];
        return UsableSummary(prior);
    }
    if (cached && ![cached[@"anchor"] isEqual:UsageSessionAnchor(fd, [cached[@"size"] longLongValue])])
        cached = nil;
    NSData *anchor = UsageSessionAnchor(fd, info.st_size);
    unsigned long long offset = [cached[@"offset"] unsignedLongLongValue];
    if (!anchor || (offset && ![handle seekToOffset:offset error:nil])) {
        [handle closeFile];
        return UsableSummary(prior);
    }
    NSMutableData *timeline = [cached[@"timeline"] mutableCopy] ?: [NSMutableData data];
    NSMutableDictionary *totalCounts = [cached[@"total"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *days = [cached[@"days"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *modelDays = trackModels ? [cached[@"modelDays"] mutableCopy] : nil;
    if (trackModels && !modelDays) modelDays = [NSMutableDictionary dictionary];
    for (NSString *key in days.allKeys) days[key] = [days[key] mutableCopy];
    for (NSString *key in modelDays.allKeys) {
        NSMutableDictionary *models = [modelDays[key] mutableCopy];
        for (NSString *name in models.allKeys) models[name] = [models[name] mutableCopy];
        modelDays[key] = models;
    }
    __block NSString *currentModel = cached[@"model"];
    __block NSNumber *start = cached[@"start"];
    __block NSTimeInterval last = [cached[@"end"] doubleValue];
    __block NSDictionary *lastRequestTotal = cached[@"lastRequestTotal"];

    NSCalendar *calendar = NSCalendar.currentCalendar;
    __block NSTimeInterval bucketStart = 0;
    __block NSTimeInterval bucketEnd = 0;
    unsigned long long consumed = 0;
    // 末行若已是完整 JSON 就可以计入。偏移仍停在最后一个换行，补换行时累计快照去重。
    BOOL complete = ReadUsageLines(handle, size - offset, YES, ^(NSData *line) {
        // 会话起点取文件第一条带 timestamp 的行，不限于 token_count。
        if (!start) {
            NSTimeInterval timestamp = LineTimestamp(line);
            if (timestamp > 0) start = @(timestamp);
        }
        NSString *turnModel = trackModels ? ModelFromTurnContextLine(line) : nil;
        if (turnModel) {
            currentModel = turnModel;
            return;
        }
        NSDictionary *record = TokenRecordFromLine(line);
        NSDictionary *total = record[@"total"];
        if (!total) return;
        last = [record[@"timestamp"] doubleValue];
        // Codex 会重复写同一份累计快照，事件行数不能直接当调用次数。累计值发生变化才代表
        // 一次新的模型响应；上下文压缩导致累计值归零时同样会被识别为新响应。
        BOOL newRequest = !lastRequestTotal || ![total isEqualToDictionary:lastRequestTotal];
        // 归零开始新段，先前的基线对整段失效。日桶、模型、窗口共用同一条增量。
        NSDictionary *increment = TokenTotalsDidReset(total, lastRequestTotal)
            ? total : TokenCountsBySubtracting(total, lastRequestTotal);
        if (newRequest) {
            AppendDelta(timeline, last, increment);
            AddTokenCounts(totalCounts, increment);
        }
        if (last < bucketStart || last >= bucketEnd) {
            NSDate *dayStart = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:last]];
            NSDate *next = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:dayStart
                options:0];
            bucketStart = dayStart.timeIntervalSince1970;
            bucketEnd = (next ?: [dayStart dateByAddingTimeInterval:86400]).timeIntervalSince1970;
        }
        NSString *dayKey = DayBucketKey(bucketStart);
        NSMutableDictionary *bucket = days[dayKey];
        if (!bucket) {
            bucket = [NSMutableDictionary dictionary];
            days[dayKey] = bucket;
        }
        AddTokenCounts(bucket, increment);
        if (newRequest) {
            bucket[@"request_count"] = @([bucket[@"request_count"] unsignedLongLongValue] + 1);
        }
        // 同一份增量再按模型记一遍。没见过 turn_context 就记在 unknown 名下，总量对得上。
        if (trackModels) {
            NSMutableDictionary<NSString *, NSMutableDictionary *> *perModel = modelDays[dayKey];
            if (!perModel) {
                perModel = [NSMutableDictionary dictionary];
                modelDays[dayKey] = perModel;
            }
            NSString *modelName = currentModel ?: @"unknown";
            NSMutableDictionary *modelBucket = perModel[modelName];
            if (!modelBucket) {
                modelBucket = [NSMutableDictionary dictionary];
                perModel[modelName] = modelBucket;
            }
            AddTokenCounts(modelBucket, increment);
            if (newRequest) {
                modelBucket[@"request_count"] = @([modelBucket[@"request_count"] unsignedLongLongValue] + 1);
            }
        }
        lastRequestTotal = total;
    }, &consumed);
    struct stat after;
    BOOL stable = complete && !fstat(fd, &after) && after.st_size >= info.st_size &&
        (after.st_size > info.st_size || [ModificationTime(&after) isEqual:ModificationTime(&info)]) &&
        [anchor isEqual:UsageSessionAnchor(fd, info.st_size)];
    [handle closeFile];
    if (!stable) return UsableSummary(prior);

    NSMutableDictionary *summary = [@{
        @"v": @(TokenSummaryVersion), @"tracksModels": @(trackModels),
        @"size": @(size), @"offset": @(offset + consumed), @"anchor": anchor,
        @"device": @(info.st_dev), @"inode": @(info.st_ino), @"mtime": ModificationTime(&info),
        @"timeline": [timeline copy], @"timelineHash": UsageRecordDigest(timeline)
    } mutableCopy];
    if (currentModel) summary[@"model"] = currentModel;
    if (start) summary[@"start"] = start;
    if (lastRequestTotal) {
        summary[@"end"] = @(last);
        summary[@"total"] = [totalCounts copy];
        summary[@"lastRequestTotal"] = lastRequestTotal;
        summary[@"days"] = [days copy];
        if (trackModels) summary[@"modelDays"] = [modelDays copy];
    }
    cache[url.path] = VerifiedSnapshot(summary);
    if (failed) *failed = NO;
    return UsableSummary(cache[url.path]);
}

NSDictionary *TokenSessionSummaryTracking(NSURL *url, NSMutableDictionary *cache, BOOL trackModels) {
    return ReadCodexSessionSummary(url, cache, trackModels, NULL);
}

// 累计值相减，而不是累加窗口内的 last_token_usage：Codex 会把同一份 token_count
// 重复写进会话（本机近期 68 个会话里 14 个如此，sum(last) 整体比末行 total 高 1.1%，
// 最差的单个会话高 7.7%），累加就把重复的那次算了两遍。累计值对重复事件是幂等的。
// total_token_usage 罕见地回退（会话内重置）时，窗口前的基线已经失效，直接取窗口内的值。
static NSDictionary *TokenCountsBySubtracting(NSDictionary *totals, NSDictionary *baseline) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in TokenKeys()) {
        if (!totals[key]) continue;
        unsigned long long current = [totals[key] unsignedLongLongValue];
        unsigned long long previous = [baseline[key] unsignedLongLongValue];
        result[key] = @(current >= previous ? current - previous : current);
    }
    return result;
}

// 聚合区间对齐官方重置时间：[resets_at - 窗长, resets_at)。
// Codex 的 rate_limits 自带 window_minutes；Claude 没有这个字段，由调用方给出订阅
// 固定的 300 / 10080 分钟作为兜底。返回 NO 表示窗口当前不可用（缺 resets_at 或已过期），
// 此时不做任何 Token 统计，避免拿过期窗口冒充当前值。
static BOOL TokenWindowForQuota(NSDictionary *quota, double fallbackMinutes,
    NSTimeInterval *outStart, NSTimeInterval *outEnd) {
    NSNumber *minutes = [quota[@"window_minutes"] isKindOfClass:NSNumber.class]
        ? quota[@"window_minutes"] : nil;
    double windowMinutes = minutes ? minutes.doubleValue : fallbackMinutes;
    NSNumber *reset = [quota[@"resets_at"] isKindOfClass:NSNumber.class] ? quota[@"resets_at"] : nil;
    if (windowMinutes <= 0 || !reset) return NO;
    NSTimeInterval end = reset.doubleValue;
    if (NSDate.date.timeIntervalSince1970 >= end) return NO;
    if (outStart) *outStart = end - windowMinutes * 60.0;
    if (outEnd) *outEnd = end;
    return YES;
}

// 官方窗口拿不到时（账号根本没有这个窗口、缺 resets_at、或窗口已过期），Token 依然是
// 本机自己数出来的，没有理由跟着变成 `--`。退化成按本机时钟往回推的滚动窗口。
// 沿用向上对齐到 10 分钟的窗口边界。
static const NSTimeInterval TokenFallbackGranularity = 600;
static void RollingWindowForMinutes(double minutes, NSTimeInterval *outStart, NSTimeInterval *outEnd) {
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval end = (floor(now / TokenFallbackGranularity) + 1) * TokenFallbackGranularity;
    if (outStart) *outStart = end - minutes * 60.0;
    if (outEnd) *outEnd = end;
}
BOOL TokenWindowOrFallback(NSDictionary *quota, double fallbackMinutes,
    NSTimeInterval *outStart, NSTimeInterval *outEnd) {
    if (TokenWindowForQuota(quota, fallbackMinutes, outStart, outEnd)) return YES;
    if (fallbackMinutes <= 0) return NO;
    RollingWindowForMinutes(fallbackMinutes, outStart, outEnd);
    return YES;
}

// 面板要并列展示两家数据，而两家的 resets_at 并不一致（实测能差 2 天以上），
// 所以汇总另用一组与订阅完全脱钩的自然日窗口，保证两家的时间口径一致。
void RollingTokenWindows(NSTimeInterval *todayStart, NSTimeInterval *weekStart,
    NSTimeInterval *end) {
    NSDate *now = NSDate.date;
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *midnight = [calendar startOfDayForDate:now];
    if (todayStart) *todayStart = midnight.timeIntervalSince1970;
    if (weekStart) {
        NSDate *start = [calendar dateByAddingUnit:NSCalendarUnitDay value:-6 toDate:midnight
            options:0];
        *weekStart = (start ?: midnight).timeIntervalSince1970;
    }
    // 时钟轻微前后跳动时，不要把刚落盘的记录挡在窗口外，因此终点先留出 60 秒余量。
    if (end) {
        *end = ceil((now.timeIntervalSince1970 + 60) / TokenFallbackGranularity) *
            TokenFallbackGranularity;
    }
}

// 自然月窗口。本月是 1 日 00:00 起算，展示区间到"此刻"，曲线区间到月底。
//
// 同比区间两边都只数到"最后一个完整的自然日"：本月 1 日至今日 00:00，对比上月 1 日至上月
// 第 N 日 00:00（N = 本月已过完的整日数）。刻意不做到同一时刻——上月的数据来自日粒度的
// 归档，切不出"14 日 15:30"这种半天；而月度同比本来就是趋势判断，差半天换来"上月的会话
// 文件一次都不用再打开"，这笔账是划算的。上月天数不够时（3 月 31 日对比 2 月）封顶到上月末。
NSDictionary *CalendarMonthWindows(NSTimeInterval alignedEnd) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *now = NSDate.date;
    NSDate *monthStart = CurrentMonthStartDate();
    NSDate *nextMonthStart = [calendar dateByAddingUnit:NSCalendarUnitMonth value:1
        toDate:monthStart options:0] ?: now;
    NSDate *previousMonthStart = [calendar dateByAddingUnit:NSCalendarUnitMonth value:-1
        toDate:monthStart options:0] ?: monthStart;
    NSDate *todayStart = [calendar startOfDayForDate:now];
    NSInteger elapsedDays = [calendar components:NSCalendarUnitDay fromDate:monthStart
        toDate:todayStart options:0].day;
    if (elapsedDays < 0) elapsedDays = 0;
    NSDate *previousComparableEnd = [calendar dateByAddingUnit:NSCalendarUnitDay
        value:(int)elapsedDays toDate:previousMonthStart options:0] ?: previousMonthStart;
    NSTimeInterval currentStart = monthStart.timeIntervalSince1970;
    return @{ @"monthStart": @(currentStart),
        @"monthEnd": @(fmin(alignedEnd, nextMonthStart.timeIntervalSince1970)),
        @"monthCurveEnd": @(nextMonthStart.timeIntervalSince1970),
        // 每月 1 号这一天 todayStart == monthStart，同比区间两边都是空的，比出来是"持平"。
        @"monthComparableEnd": @(todayStart.timeIntervalSince1970),
        @"previousMonthStart": @(previousMonthStart.timeIntervalSince1970),
        @"previousMonthEnd": @(fmin(currentStart,
            previousComparableEnd.timeIntervalSince1970)) };
}

NSArray<NSDictionary *> *CodexTokenSummaries(NSArray<NSURL *> *urls, NSMutableDictionary *cache,
    BOOL *incomplete) {
    NSMutableArray *summaries = [NSMutableArray arrayWithCapacity:urls.count];
    *incomplete = NO;
    for (NSURL *url in urls) @autoreleasepool {
        BOOL failed = YES;
        NSDictionary *summary = ReadCodexSessionSummary(url, cache, NO, &failed);
        if (failed) *incomplete = YES;
        if (summary) [summaries addObject:summary];
    }
    return summaries;
}

// 只遍历紧凑的增量记录，所有窗口共享同一批摘要。按事件时间过滤，不要求日志时间有序。
NSDictionary *TokenTotalsInWindow(NSTimeInterval start, NSTimeInterval end,
    NSArray<NSDictionary *> *summaries) {
    if (!summaries.count) return nil;
    TokenDelta sum = {0};
    uint64_t requests = 0;
    for (NSDictionary *summary in summaries) {
        NSData *timeline = summary[@"timeline"];
        const uint8_t *bytes = timeline.bytes;
        NSUInteger length = timeline.length;
        for (NSUInteger offset = 0; offset < length; offset += sizeof(TokenDelta)) {
            TokenDelta point;
            memcpy(&point, bytes + offset, sizeof point);
            if (point.time < start || point.time >= end) continue;
            requests++;
            sum.present |= point.present;
            for (NSUInteger i = 0; i < sizeof(sum.counts) / sizeof(sum.counts[0]); i++)
                sum.counts[i] += point.counts[i];
        }
    }
    NSMutableDictionary *totals = [NSMutableDictionary dictionary];
    const NSArray<NSString *> *keys = TokenKeys();
    for (NSUInteger i = 0; i < keys.count; i++) {
        if (!requests || (sum.present & (1ULL << i))) totals[keys[i]] = @(sum.counts[i]);
    }
    totals[@"request_count"] = @(requests);
    return totals;
}

NSDictionary *TokenTotalsForQuota(NSDictionary *quota, double fallbackMinutes,
    NSArray<NSDictionary *> *summaries) {
    NSTimeInterval start = 0;
    NSTimeInterval end = 0;
    if (!TokenWindowOrFallback(quota, fallbackMinutes, &start, &end)) return nil;
    return TokenTotalsInWindow(start, end, summaries);
}

// 日曲线直接汇总各会话解析时就分好的日桶：一天一次窗口聚合会让跨天会话被整篇重读，
// 而日桶只是遍历一遍缓存里的小字典。
NSArray<NSDictionary *> *CodexDailyTokenSeries(NSTimeInterval start, NSTimeInterval end,
    NSArray<NSDictionary *> *summaries, BOOL *outHasTokenSchema) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableArray<NSNumber *> *dayStarts = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *buckets = [NSMutableDictionary dictionary];
    NSDate *cursor = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:start]];
    while (cursor.timeIntervalSince1970 < end) {
        NSTimeInterval dayStart = cursor.timeIntervalSince1970;
        if (dayStart >= start) {
            [dayStarts addObject:@(dayStart)];
            buckets[DayBucketKey(dayStart)] = [NSMutableDictionary dictionary];
        }
        NSDate *next = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:cursor options:0];
        if (!next) break;
        cursor = next;
    }
    for (NSDictionary *summary in summaries) {
        NSDictionary *days = [summary[@"days"] isKindOfClass:NSDictionary.class]
            ? summary[@"days"] : nil;
        if (days && outHasTokenSchema) *outHasTokenSchema = YES;
        for (NSString *key in days) {
            NSMutableDictionary *bucket = buckets[key];
            if (bucket) AddDailyTokenCounts(bucket, days[key]);
        }
    }
    NSMutableArray<NSDictionary *> *series = [NSMutableArray arrayWithCapacity:dayStarts.count];
    for (NSNumber *dayStart in dayStarts) {
        NSMutableDictionary *bucket = buckets[DayBucketKey(dayStart.doubleValue)];
        // 没有任何记录的那天是真实的 0，不能留成空字典让调用方当"无数据"。
        for (NSString *key in TokenKeys()) if (!bucket[key]) bucket[key] = @0;
        if (!bucket[@"request_count"]) bucket[@"request_count"] = @0;
        [series addObject:@{ @"timestamp": dayStart, @"totals": [bucket copy] }];
    }
    return series;
}

// 本月至今的窗口起点是自然日零点、终点在未来（对齐到 10 分钟的"现在"），窗口内不可能有
// 半天，所以日桶之和与按窗口聚合逐字节等价——省掉一遍对全部会话的窗口扫描。
// 上月同期的终点落在某天中间，仍然要走 TokenTotalsInWindow。
NSDictionary *SummedDailyTokenSeries(NSArray<NSDictionary *> *series) {
    NSMutableDictionary *totals = [NSMutableDictionary dictionary];
    for (NSDictionary *day in series) AddDailyTokenCounts(totals, day[@"totals"]);
    for (NSString *key in TokenKeys()) if (!totals[key]) totals[key] = @0;
    if (!totals[@"request_count"]) totals[@"request_count"] = @0;
    return totals;
}

// 日序列里 [start, end) 之间那几天的合计。同比两侧都靠它切出"到最后一个完整自然日为止"。
NSDictionary *SummedDailyTokenSeriesInRange(NSArray<NSDictionary *> *series,
    NSTimeInterval start, NSTimeInterval end) {
    NSMutableArray<NSDictionary *> *slice = [NSMutableArray array];
    for (NSDictionary *day in series) {
        NSTimeInterval timestamp = [day[@"timestamp"] doubleValue];
        if (timestamp >= start && timestamp < end) [slice addObject:day];
    }
    return SummedDailyTokenSeries(slice);
}

// 已离开统计范围的会话不再保留。
void PruneTokenCache(NSMutableDictionary *cache, NSArray<NSURL *> *urls) {
    NSMutableSet<NSString *> *livePaths = [NSMutableSet setWithCapacity:urls.count];
    for (NSURL *url in urls) [livePaths addObject:url.path];
    for (NSString *path in cache.allKeys)
        if (![livePaths containsObject:path]) [cache removeObjectForKey:path];
}

// 摘要缓存落盘/读回。二进制 plist：内容全是 NSNumber / NSString / NSData / 容器，
// 写入走临时文件 + 替换，中途崩溃不会留下半个文件。缓存丢失或格式不对只意味着重新解析一遍，
// 因此所有失败路径都是静默降级。
NSMutableDictionary *LoadTokenSummaryCache(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return [NSMutableDictionary dictionary];
    id root = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListMutableContainers format:NULL error:NULL];
    if (![root isKindOfClass:NSMutableDictionary.class]) return [NSMutableDictionary dictionary];
    // 条目形如 路径 -> 摘要字典。别的形状一律丢掉，后面的代码不必再防一遍。
    NSMutableDictionary *cache = root;
    for (NSString *key in cache.allKeys) {
        if (![key isKindOfClass:NSString.class] ||
            ![cache[key] isKindOfClass:NSDictionary.class]) {
            [cache removeObjectForKey:key];
        }
    }
    return cache;
}

// Codex 归档是"上月已经算完"的物化结果，一旦落盘就再也不重算（见 UsageByAddingTokenTotals
// 里的 buildsArchive）。旧版本按日期目录名剪枝，长期续写旧会话的机器归出来的档本身就是缺数的，
// 光换扫描口径不会自愈。版本号对不上就整份丢掉，让下一轮重新归一次。
static NSString *const MonthlyArchiveSchemaKey = @"schema";
static const NSInteger MonthlyArchiveSchemaVersion = 2;

NSMutableDictionary *LoadMonthlyUsageArchive(NSString *path) {
    NSMutableDictionary *archive = LoadTokenSummaryCache(path);
    NSDictionary *schema = [archive[MonthlyArchiveSchemaKey] isKindOfClass:NSDictionary.class]
        ? archive[MonthlyArchiveSchemaKey] : nil;
    if ([schema[@"version"] integerValue] != MonthlyArchiveSchemaVersion) [archive removeAllObjects];
    // PruneMonthlyArchive 按 YYYY-MM 的字典序裁剪，"schema" 排在所有月份键之后，不会被裁掉。
    archive[MonthlyArchiveSchemaKey] = @{@"version": @(MonthlyArchiveSchemaVersion)};
    return archive;
}

// NSData 是类簇，可变性判断不能靠 isKindOfClass：二进制 plist 解析出来的**不可变**
// __NSCFData 对 isKindOfClass:NSMutableData 同样返回 YES。据此把只读缓冲区当成可变的
// 原地 appendBytes，就会写到它末尾之外——ASan 抓到的正是这一下：
//   heap-buffer-overflow, WRITE of size 48, 0 bytes after 6640-byte region
//   分配点 __CFBinaryPlistCreateObjectFiltered <- LoadTokenSummaryCache
// 越界写破坏堆之后进程不会当场死，而是在之后任意一次内存操作上倒下，因此崩溃点看起来
// 和这里毫无关系（实际报告里落在 EnumerateUsageLines 和 SaveTokenSummaryCache 上）。
//
// 可靠的做法只有一条：落盘缓存一读回来就把 records 换成本进程创建的可变副本，
// 之后 ClaudeRecordsForFile 的原地追加才成立。只替换 records，其余字段原样保留——
// Codex 侧的条目形状不同（start/total/timeline/days…），整条重建会把它们抹掉。
void MakeCachedRecordsMutable(NSMutableDictionary *cache) {
    for (NSString *path in cache.allKeys) {
        NSDictionary *entry = cache[path];
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSData *records = [entry[@"records"] isKindOfClass:NSData.class] ? entry[@"records"] : nil;
        if (!records) continue;
        NSMutableDictionary *updated = [entry mutableCopy];
        updated[@"records"] = [records mutableCopy];
        cache[path] = updated;
    }
}

void SaveTokenSummaryCache(NSDictionary *cache, NSString *path) {
    if (!path.length) return;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:cache
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!data) return;
    NSString *temporary = [path stringByAppendingPathExtension:@"tmp"];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    if (![data writeToFile:temporary atomically:NO]) return;
    NSURL *destination = [NSURL fileURLWithPath:path];
    if (![NSFileManager.defaultManager replaceItemAtURL:destination
            withItemAtURL:[NSURL fileURLWithPath:temporary] backupItemName:nil options:0
            resultingItemURL:NULL error:NULL]) {
        // 目标还不存在时 replaceItemAtURL 会失败，这时直接搬过去。
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        if (![NSFileManager.defaultManager moveItemAtPath:temporary toPath:path error:nil]) {
            [NSFileManager.defaultManager removeItemAtPath:temporary error:nil];
        }
    }
}

// 归档只用来做"上月同期"对比，留着更早的月份没有意义。保留 3 个月是给跨月那一下留余量，
// 顺带在时区/系统时间被改回去时还能命中。
void PruneMonthlyArchive(NSMutableDictionary *archive) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *monthStart = CurrentMonthStartDate();
    NSDate *oldest = [calendar dateByAddingUnit:NSCalendarUnitMonth value:-3 toDate:monthStart
        options:0] ?: monthStart;
    NSString *oldestKey = MonthArchiveKey(oldest.timeIntervalSince1970);
    for (NSString *key in archive.allKeys) {
        if ([key compare:oldestKey] == NSOrderedAscending) [archive removeObjectForKey:key];
    }
}
