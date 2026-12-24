#import <Foundation/Foundation.h>
#import "CCPetsUsage+Internal.h"
#import <assert.h>
#import <libproc.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import <unistd.h>
#import "CCPetsPaths.h"

static NSString *Timestamp(NSTimeInterval value) {
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime |
        NSISO8601DateFormatWithFractionalSeconds;
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:value]];
}

static NSData *TokenEvent(NSTimeInterval timestamp, unsigned long long input,
    unsigned long long cached, unsigned long long output, BOOL includeLimits,
    NSTimeInterval fiveReset, NSTimeInterval weekReset, unsigned long long totalMultiplier) {
    unsigned long long total = input + cached + output;
    NSDictionary *lastCounts = @{
        @"input_tokens": @(input), @"cached_input_tokens": @(cached),
        @"cache_write_input_tokens": @0, @"output_tokens": @(output),
        @"reasoning_output_tokens": @0, @"total_tokens": @(total)
    };
    NSDictionary *totalCounts = @{
        @"input_tokens": @(input * totalMultiplier),
        @"cached_input_tokens": @(cached * totalMultiplier),
        @"cache_write_input_tokens": @0,
        @"output_tokens": @(output * totalMultiplier),
        @"reasoning_output_tokens": @0,
        @"total_tokens": @(total * totalMultiplier)
    };
    NSMutableDictionary *payload = [@{
        @"type": @"token_count",
        @"info": @{@"last_token_usage": lastCounts, @"total_token_usage": totalCounts}
    } mutableCopy];
    if (includeLimits) {
        payload[@"rate_limits"] = @{
            @"primary": @{@"window_minutes": @300, @"used_percent": @12,
                @"resets_at": @(fiveReset)},
            @"secondary": @{@"window_minutes": @10080, @"used_percent": @34,
                @"resets_at": @(weekReset)}
        };
    }
    NSDictionary *event = @{@"timestamp": Timestamp(timestamp), @"type": @"event_msg",
        @"payload": payload};
    NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:event options:0 error:nil] mutableCopy];
    [data appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    return data;
}

// 账号额度被（别人）用完之后 Codex 写的两种行：rate_limits 里窗口全是 null，
// 以及 task_complete 带 error.codex_error_info = usage_limit_exceeded。
static NSData *EventLine(NSDictionary *event) {
    NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:event options:0
        error:nil] mutableCopy];
    [data appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    return data;
}

static NSData *NullLimitsEvent(NSTimeInterval timestamp) {
    return EventLine(@{@"timestamp": Timestamp(timestamp), @"type": @"event_msg",
        @"payload": @{@"type": @"token_count", @"info": NSNull.null,
            @"rate_limits": @{@"limit_id": @"premium", @"primary": NSNull.null,
                @"secondary": NSNull.null,
                @"credits": @{@"has_credits": @NO, @"unlimited": @NO, @"balance": @"0"}}}});
}

static NSData *UsageLimitErrorEvent(NSTimeInterval timestamp) {
    return EventLine(@{@"timestamp": Timestamp(timestamp), @"type": @"event_msg",
        @"payload": @{@"type": @"task_complete", @"last_agent_message": NSNull.null,
            @"error": @{@"message": @"You've hit your usage limit.",
                @"codex_error_info": @"usage_limit_exceeded"}}});
}

static void AppendBytes(NSString *path, NSData *data) {
    NSFileHandle *writer = [NSFileHandle fileHandleForWritingAtPath:path];
    assert(writer);
    [writer seekToEndOfFile];
    [writer writeData:data];
    [writer closeFile];
}

static uint64_t PeakFootprint(void) {
    struct rusage_info_v4 info = {0};
    assert(proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info) == 0);
    return info.ri_lifetime_max_phys_footprint;
}

static void CheckClaudeStreaming(NSString *home) {
    NSString *dir = [home stringByAppendingPathComponent:@"claude-stream-test"];
    assert([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
        attributes:nil error:NULL]);
    NSString *path = [dir stringByAppendingPathComponent:@"large.jsonl"];
    NSURL *url = [NSURL fileURLWithPath:path];
    NSString *plist = [dir stringByAppendingPathComponent:@"records.plist"];
    NSData *(^event)(NSString *, NSUInteger, NSUInteger) = ^NSData *(NSString *identifier,
        NSUInteger input, NSUInteger padding) {
        return EventLine(@{@"type": @"assistant", @"timestamp": @"2026-01-01T00:00:00Z",
            @"requestId": identifier, @"message": @{@"id": identifier, @"model": @"claude-test",
                @"usage": @{@"input_tokens": @(input)}},
            @"text": [@"" stringByPaddingToLength:padding withString:@"a" startingAtIndex:0]});
    };
    // 写入 64 MiB 的非用量行，避免测试自身先把整份日志放进内存。
    assert(UsageChunkSize == 256 * 1024);
    NSMutableData *block = [NSMutableData dataWithLength:UsageChunkSize];
    memset(block.mutableBytes, ' ', block.length);
    memcpy(block.mutableBytes, "{}", 2);
    ((char *)block.mutableBytes)[block.length - 1] = '\n';
    assert([block writeToFile:path atomically:YES]);
    NSFileHandle *writer = [NSFileHandle fileHandleForWritingAtPath:path];
    assert(writer);
    [writer seekToEndOfFile];
    for (int i = 1; i < 256; i++) [writer writeData:block];
    NSData *first = event(@"first", 17, UsageChunkSize * 2 + 1);
    NSData *last = event(@"last", 23, UsageChunkSize + 5);
    [writer writeData:first];
    unsigned long long boundary = writer.offsetInFile;
    [writer writeData:[last subdataWithRange:NSMakeRange(0, last.length - 2)]];
    [writer closeFile];

    NSMutableDictionary *cache = [NSMutableDictionary dictionary];
    BOOL incomplete = NO;
    uint64_t before = PeakFootprint();
    NSData *records = ClaudeRecordsForFile(url, cache, &incomplete);
    uint64_t growth = PeakFootprint() - before;
    printf("Claude 64 MiB transcript peak footprint growth %.2f MiB\n", growth / 1048576.);
    assert(growth < 32 * 1024 * 1024);
    assert(!incomplete && records.length == sizeof(ClaudeTokenRecord));
    assert([cache[path][@"offset"] unsignedLongLongValue] == boundary);
    assert(((const ClaudeTokenRecord *)records.bytes)->input == 17);
    SaveTokenSummaryCache(cache, plist);
    cache = LoadTokenSummaryCache(plist);
    MakeCachedRecordsMutable(cache);
    AppendBytes(path, [last subdataWithRange:NSMakeRange(last.length - 2, 1)]);
    assert(ClaudeRecordsForFile(url, cache, &incomplete).length == sizeof(ClaudeTokenRecord));
    assert([cache[path][@"offset"] unsignedLongLongValue] == boundary);
    AppendBytes(path, [@"\n" dataUsingEncoding:NSUTF8StringEncoding]);
    if (geteuid() != 0) {
        assert(chmod(path.fileSystemRepresentation, 0000) == 0);
        assert(ClaudeRecordsForFile(url, cache, &incomplete).length == sizeof(ClaudeTokenRecord));
        assert(incomplete && [cache[path][@"offset"] unsignedLongLongValue] == boundary);
        assert(chmod(path.fileSystemRepresentation, 0600) == 0);
        incomplete = NO;
    }
    records = ClaudeRecordsForFile(url, cache, &incomplete);
    assert(!incomplete && records.length == 2 * sizeof(ClaudeTokenRecord));
    assert(((const ClaudeTokenRecord *)records.bytes)[1].input == 23);
    assert([cache[path][@"offset"] unsignedLongLongValue] == boundary + last.length);
    assert(ClaudeRecordsForFile(url, cache, &incomplete).length == records.length);
    assert([ClaudeModelNames(cache) isEqual:@[@"claude-test"]]);

    // 同名文件被替换、截断后不能从旧位置续读。
    assert([event(@"new", 31, 0) writeToFile:path atomically:YES]);
    records = ClaudeRecordsForFile(url, cache, &incomplete);
    assert(records.length == sizeof(ClaudeTokenRecord) && ((const ClaudeTokenRecord *)records.bytes)->input == 31);
    assert([event(@"new", 42, 0) writeToFile:path atomically:YES]);
    records = ClaudeRecordsForFile(url, cache, &incomplete);
    assert(((const ClaudeTokenRecord *)records.bytes)->input == 42);
    NSFileHandle *reader = [NSFileHandle fileHandleForReadingFromURL:url error:NULL];
    unsigned long long consumed = 0;
    assert(!ReadUsageLines(reader, [cache[path][@"offset"] unsignedLongLongValue] + 1, NO,
        ^(NSData *line) { assert(line.length); }, &consumed));
    assert(!consumed);
    [reader closeFile];
    assert([[NSData data] writeToFile:path atomically:NO]);
    assert(!ClaudeRecordsForFile(url, cache, &incomplete).length && !incomplete);
    assert([cache[path][@"offset"] unsignedLongLongValue] == 0);
    puts("Claude streaming, partial lines, cache reload, recovery and rotation passed");
}

// 以累计快照构造一个跨日长会话，窗口期望值直接来自手算的增量，与实现独立。
static void CheckCodexTimeline(NSString *home) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [home stringByAppendingPathComponent:@"timeline-test"];
    assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *path = [dir stringByAppendingPathComponent:@"large.jsonl"];
    NSURL *url = [NSURL fileURLWithPath:path];
    NSString *cachePath = [dir stringByAppendingPathComponent:@"summary.plist"];
    NSTimeInterval t = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date].timeIntervalSince1970;
    NSMutableDictionary *cache = [NSMutableDictionary dictionary];
    NSData *(^sample)(NSInteger, int) = ^NSData *(NSInteger step, int multiplier) {
        NSMutableDictionary *total = [NSMutableDictionary dictionary];
        int factor = 1;
        for (NSString *key in TokenKeys()) total[key] = @(factor++ * multiplier);
        return EventLine(@{@"timestamp": Timestamp(t + step), @"type": @"event_msg",
            @"payload": @{@"type": @"token_count", @"info": @{@"total_token_usage": total}}});
    };
    NSData *first = sample(-1, 100);
    assert([first writeToFile:path atomically:YES]);
    // 一条大于 2 MiB 的合法 token_count，换行正好在下一块第一个字节。
    NSMutableData *longLine = [NSMutableData dataWithData:[@"{\"padding\":\"" dataUsingEncoding:NSUTF8StringEncoding]];
    NSData *suffix = sample(0, 300);
    NSUInteger prefixLength = longLine.length;
    [longLine increaseLengthBy:UsageChunkSize * 12 - longLine.length - suffix.length];
    memset((uint8_t *)longLine.mutableBytes + prefixLength, 'x', longLine.length - prefixLength);
    [longLine appendData:[@"\"," dataUsingEncoding:NSUTF8StringEncoding]];
    [longLine appendData:[suffix subdataWithRange:NSMakeRange(1, suffix.length - 1)]];
    assert(longLine.length == UsageChunkSize * 12 + 1);
    NSData *fragment = [longLine subdataWithRange:NSMakeRange(0, longLine.length - 12)];
    AppendBytes(path, fragment);
    NSDictionary *firstSummary = TokenSessionSummaryTracking(url, cache, YES);
    assert([firstSummary[@"offset"] unsignedLongLongValue] == first.length);
    assert([firstSummary[@"total"][@"total_tokens"] intValue] == 600);
    SaveTokenSummaryCache(cache, cachePath);
    cache = LoadTokenSummaryCache(cachePath);
    AppendBytes(path, [longLine subdataWithRange:NSMakeRange(fragment.length, 11)]);
    NSDictionary *complete = TokenSessionSummaryTracking(url, cache, YES);
    assert([complete[@"total"][@"total_tokens"] intValue] == 1800);
    AppendBytes(path, [@"\n\n" dataUsingEncoding:NSUTF8StringEncoding]);
    AppendBytes(path, sample(1, 300));
    AppendBytes(path, sample(2, 10));
    AppendBytes(path, sample(3, 50));
    AppendBytes(path, sample(4, 50));
    NSDictionary *summary = TokenSessionSummaryTracking(url, cache, YES);
    assert([summary[@"offset"] unsignedLongLongValue] == [fm attributesOfItemAtPath:path error:nil].fileSize);
    assert([firstSummary[@"total"][@"total_tokens"] intValue] == 600);
    assert([summary isEqual:TokenSessionSummaryTracking(url, [NSMutableDictionary dictionary], YES)]);
    const int increments[] = {100, 200, 0, 10, 40, 0};
    for (int lo = 0; lo <= 6; lo++) {
        for (int hi = lo; hi <= 6; hi++) {
            int sum = 0, requests = 0;
            for (int i = lo; i < hi; i++) { sum += increments[i]; requests += increments[i] > 0; }
            NSDictionary *counts = TokenTotalsInWindow(t - 1 + lo, t - 1 + hi, @[summary]);
            int factor = 1;
            for (NSString *key in TokenKeys()) assert([counts[key] intValue] == sum * factor++);
            assert([counts[@"request_count"] intValue] == requests);
        }
    }
    // 损坏和旧版索引一律从日志重建，不能把错的增量带进下一次续读。
    NSMutableDictionary *bad = summary.mutableCopy;
    bad[@"timeline"] = [NSMutableData dataWithLength:[bad[@"timeline"] length]];
    cache[path] = bad;
    assert([summary isEqual:TokenSessionSummaryTracking(url, cache, YES)]);
    SaveTokenSummaryCache(cache, cachePath);
    cache = LoadTokenSummaryCache(cachePath);
    assert([summary isEqual:TokenSessionSummaryTracking(url, cache, YES)]);
    // 追加的记录可以迟到。按写入顺序算差，按事件时间入窗。
    AppendBytes(path, sample(1, 55));
    NSDictionary *late = TokenSessionSummaryTracking(url, cache, YES);
    assert([TokenTotalsInWindow(t+1, t+2, @[late])[@"total_tokens"] intValue] == 30);
    // 截断后重写、等长替换、同一 inode 上截断后增长。
    assert([sample(1, 20) writeToFile:path atomically:NO]);
    assert([TokenSessionSummaryTracking(url, cache, YES)[@"total"][@"total_tokens"] intValue] == 120);
    assert([sample(1, 30) writeToFile:path atomically:YES]);
    assert([TokenSessionSummaryTracking(url, cache, YES)[@"total"][@"total_tokens"] intValue] == 180);
    assert([sample(1, 10) writeToFile:path atomically:NO]);
    AppendBytes(path, sample(2, 11));
    assert([TokenSessionSummaryTracking(url, cache, YES)[@"total"][@"total_tokens"] intValue] == 66);
    assert([fm moveItemAtPath:path toPath:[dir stringByAppendingPathComponent:@"moved"] error:nil]);
    BOOL incomplete = NO;
    NSArray *stale = CodexTokenSummaries(@[url], cache, &incomplete);
    assert(incomplete && [TokenTotalsInWindow(t, t + 3, stale)[@"total_tokens"] intValue] == 66);
    assert([sample(1, 40) writeToFile:path atomically:YES]);
    NSArray *recovered = CodexTokenSummaries(@[url], cache, &incomplete);
    assert(!incomplete && [TokenTotalsInWindow(t, t + 3, recovered)[@"total_tokens"] intValue] == 240);

    // 流式分块和实时跟读共享这一条路径。大行中间没有换行，不能丢掉任何前缀。
    __block NSUInteger callbacks = 0;
    NSMutableData *pending = nil;
    for (NSUInteger pos = 0; pos < longLine.length; pos += UsageChunkSize) {
        NSData *chunk = [longLine subdataWithRange:NSMakeRange(pos, MIN(UsageChunkSize, longLine.length-pos))];
        pending = ConsumeUsageChunk(chunk, pending, ^(NSData *line) {
            callbacks++;
            assert(line.length == longLine.length-1);
            assert([TokenRecordFromLine(line)[@"total"][@"total_tokens"] intValue] == 1800);
        });
    }
    assert(callbacks == 1 && !pending.length);
    puts("Codex 跨块、断点续读、窗口边界、归零、乱序、缓存校验与轮转测试通过");
}

static NSData *AgyLine(NSInteger step, NSString *model, double at, NSUInteger input) {
    return EventLine(@{@"source": @"MODEL", @"status": @"DONE", @"step_index": @(step),
        @"created_at": Timestamp(at), @"model": model, @"input_tokens": @(input),
        @"cache_read_tokens": @3, @"cache_write_tokens": @4, @"output_tokens": @5, @"thinking_tokens": @9});
}

static void CheckAntigravityStreaming(NSString *root, BOOL app) {
    NSString *home = root.stringByResolvingSymlinksInPath;
    NSString *provider = app ? @"antigravity-app" : @"antigravity";
    NSString *brain = [home stringByAppendingPathComponent:app ? @"antigravity/brain" : @"antigravity-cli/brain"];
    NSString *logs = [brain stringByAppendingPathComponent:@"example/.system_generated/logs"];
    NSFileManager *fm = NSFileManager.defaultManager;
    assert([fm createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:NULL]);
    // macOS 的目录枚举会将测试目录 /tmp 解析为 /private/tmp，缓存键与之保持一致。
    char *resolved = realpath(logs.fileSystemRepresentation, NULL);
    assert(resolved);
    NSString *path = [@(resolved) stringByAppendingPathComponent:@"transcript.jsonl"];
    free(resolved);
    NSString *cache = TokenSummaryCachePath([provider stringByAppendingString:@"-models"], brain);
    NSString *archive = TokenSummaryCachePath([provider stringByAppendingString:@"-model-days"], brain);
    NSDate *today = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date];
    double cutoff = MAX(today.timeIntervalSince1970 + 2, floor(NSDate.date.timeIntervalSince1970) - 1800);
    NSDictionary *quota = @{@"fiveHour": @{@"resets_at": @(cutoff + 5 * 3600)},
        @"week": @{@"resets_at": @(cutoff - 2 + 7 * 86400)}};
    NSDictionary *(^read)(void) = ^NSDictionary *{
        return app ? AntigravityAppTokenUsageForConfigDirectory(home, quota)
                   : AntigravityTokenUsageForConfigDirectory(home, quota);
    };
    NSDictionary *(^entry)(void) = ^NSDictionary *{ return LoadTokenSummaryCache(cache)[path]; };
    // 第一条在 5 小时窗口外，第二条正好卡在起点。重复 step 只能计一次。
    assert([AgyLine(1, @"gemini-demo-low", cutoff-1, 10) writeToFile:path atomically:YES]);
    NSData *second = AgyLine(2, @"gemini-demo-high", cutoff, 20);
    AppendBytes(path, second);
    AppendBytes(path, second);
    AppendBytes(path, AgyLine(3, @"other", cutoff+1, 30));
    AppendBytes(path, EventLine(@{@"source": @"MODEL", @"status": @"RUNNING", @"step_index": @3}));
    // 64 MiB 非用量行，追加时只应读取新增部分。
    NSFileHandle *writer = [NSFileHandle fileHandleForWritingAtPath:path];
    assert(writer);
    [writer seekToEndOfFile];
    NSMutableData *block = [NSMutableData dataWithLength:UsageChunkSize];
    memset(block.mutableBytes, ' ', block.length);
    memcpy(block.mutableBytes, "{}", 2);
    ((char *)block.mutableBytes)[block.length - 1] = '\n';
    for (int i = 0; i < 256; i++) [writer writeData:block];
    unsigned long long boundary = writer.offsetInFile;
    [writer closeFile];
    uint64_t peak = PeakFootprint();
    NSDictionary *tokens = read();
    uint64_t growth = PeakFootprint() - peak;
    assert(growth < 32 * 1024 * 1024);
    assert([tokens[@"today"][@"total_tokens"] integerValue] == 96);
    assert([tokens[@"today"][@"request_count"] integerValue] == 3);
    assert([tokens[@"fiveHour"][@"total_tokens"] integerValue] == 32);
    assert([tokens[@"week"][@"total_tokens"] integerValue] == 54);
    assert([entry()[@"offset"] unsignedLongLongValue] == boundary);
    assert([entry()[@"records"] length] < 1024);
    assert([read() isEqual:tokens]);
    NSDictionary *models = CCPetsModelUsageAtHome(provider, home, today.timeIntervalSince1970,
        today.timeIntervalSince1970 + 86400)[@"models"];
    assert([models[@"gemini-demo"][@"requests"] integerValue] == 2);
    assert([models[@"gemini-demo"][@"reasoning"] integerValue] == 10);

    // 跨块尾行尚未完成时不能推进断点，完整但尚未换行时可展示，补换行不重复。
    NSMutableData *line = [NSMutableData dataWithLength:UsageChunkSize + 7];
    memset(line.mutableBytes, ' ', line.length);
    [line appendData:AgyLine(2, @"other", cutoff+1, 40)];
    AppendBytes(path, [line subdataWithRange:NSMakeRange(0, line.length-2)]);
    assert([read() isEqual:tokens] && [entry()[@"offset"] unsignedLongLongValue] == boundary);
    AppendBytes(path, [line subdataWithRange:NSMakeRange(line.length-2, 1)]);
    tokens = read();
    assert([tokens[@"today"][@"total_tokens"] integerValue] == 116);
    assert([tokens[@"fiveHour"][@"total_tokens"] integerValue] == 0);
    assert([entry()[@"offset"] unsignedLongLongValue] == boundary);
    AppendBytes(path, [@"\n" dataUsingEncoding:NSUTF8StringEncoding]);
    assert([read() isEqual:tokens] && [entry()[@"offset"] unsignedLongLongValue] == boundary + line.length);
    assert([tokens[@"week"][@"total_tokens"] integerValue] == 22);
    // 失败文件保留可信值，另一个会话即使 step 相同也应独立增长。
    NSString *otherDir = [brain stringByAppendingPathComponent:@"second/.system_generated/logs"];
    assert([fm createDirectoryAtPath:otherDir withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *other = [otherDir stringByAppendingPathComponent:@"transcript.jsonl"];
    assert([AgyLine(1, @"gemini-demo", cutoff, 1) writeToFile:other atomically:YES]);
    AppendBytes(path, AgyLine(4, @"gemini-demo", cutoff, 2));
    if (geteuid() != 0) {
        NSData *priorArchive = [NSData dataWithContentsOfFile:archive];
        AppendBytes(other, AgyLine(2, @"other", today.timeIntervalSince1970 - 60, 9));
        assert(chmod(path.fileSystemRepresentation, 0000) == 0);
        NSDictionary *partial = read();
        assert([partial[@"incomplete"] boolValue] && [partial[@"today"][@"total_tokens"] integerValue] == 129);
        assert([entry()[@"offset"] unsignedLongLongValue] == boundary + line.length);
        NSData *partialArchive = [NSData dataWithContentsOfFile:archive];
        assert(priorArchive == partialArchive || [priorArchive isEqual:partialArchive]);
        assert(chmod(path.fileSystemRepresentation, 0600) == 0);
    }
    tokens = read();
    assert(!tokens[@"incomplete"] && [tokens[@"today"][@"total_tokens"] integerValue] == 143);
    if (geteuid() != 0) {
        assert([LoadTokenSummaryCache(archive)[@"days"] count] == 1);
        assert(chmod(brain.fileSystemRepresentation, 0000) == 0);
        NSDictionary *partial = read();
        assert([partial[@"incomplete"] boolValue] && [partial[@"today"] isEqual:tokens[@"today"]]);
        assert(chmod(brain.fileSystemRepresentation, 0700) == 0);
        assert([read() isEqual:tokens]);
    }
    // 同名文件轮转、原地截断后增长到旧偏移之外，不能复用被覆盖的步骤。
    assert([AgyLine(5, @"other", cutoff, 4) writeToFile:path atomically:YES]);
    assert([read()[@"today"][@"total_tokens"] integerValue] == 29);
    NSMutableData *replacement = [AgyLine(6, @"other", cutoff, 7) mutableCopy];
    [replacement appendData:AgyLine(7, @"other", cutoff, 8)];
    assert([replacement writeToFile:path atomically:NO]);
    tokens = read();
    assert([tokens[@"today"][@"total_tokens"] integerValue] == 52);
    NSMutableDictionary *legacy = LoadTokenSummaryCache(cache);
    legacy[path] = @{@"days": @{}, @"size": @(replacement.length)};
    SaveTokenSummaryCache(legacy, cache);
    assert([read() isEqual:tokens] && entry()[@"offset"]);
    NSMutableDictionary *damaged = LoadTokenSummaryCache(cache);
    damaged[path][@"records"] = [NSData data];
    SaveTokenSummaryCache(damaged, cache);
    assert([read() isEqual:tokens] && [entry()[@"records"] length] > 0);
    printf("%s 64 MiB streaming, step replacement, windows and recovery passed (+%.2f MiB)\n",
        provider.UTF8String, growth / 1048576.);
}

static void CheckUnreadableSession(NSString *home) {
    // root 不受测试文件的 POSIX 读取权限限制。
    if (geteuid() == 0) return;
    NSDateFormatter *date = [NSDateFormatter new];
    date.dateFormat = @"yyyy/MM/dd";
    NSString *sessions = [home stringByAppendingPathComponent:@"sessions"];
    NSString *directory = [sessions stringByAppendingPathComponent:[date stringFromDate:NSDate.date]];
    assert([NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
        attributes:nil error:NULL]);
    NSString *active = [directory stringByAppendingPathComponent:@"rollout-active.jsonl"];
    NSString *other = [directory stringByAppendingPathComponent:@"rollout-other.jsonl"];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    assert([TokenEvent(now-12, 10, 0, 0, NO, now+3000, now+5000, 1) writeToFile:other atomically:YES]);
    assert([TokenEvent(now-10, 100, 0, 0, YES, now+3000, now+5000, 1) writeToFile:active atomically:YES]);
    CodexUsageReader *reader = [[CodexUsageReader alloc] initWithCodexHome:home];
    NSDictionary *tokens = [reader refreshWithFullDiscovery][@"tokenUsage"];
    assert([tokens[@"recentWeek"][@"total_tokens"] intValue] == 110);
    AppendBytes(other, TokenEvent(now-7, 10, 0, 0, NO, now+3000, now+5000, 2));
    assert(chmod(other.fileSystemRepresentation, 0000) == 0);
    AppendBytes(active, TokenEvent(now-5, 100, 0, 0, YES, now+3000, now+5000, 2));
    for (int round = 0; round < 4; round++) {
        tokens = [reader refreshWithFullDiscovery][@"tokenUsage"];
        assert([tokens[@"incomplete"] boolValue] && [tokens[@"recentWeek"][@"total_tokens"] intValue] == 210);
    }
    assert(chmod(other.fileSystemRepresentation, 0600) == 0);
    tokens = [reader refreshWithFullDiscovery][@"tokenUsage"];
    assert(!tokens[@"incomplete"] && [tokens[@"recentWeek"][@"total_tokens"] intValue] == 220);
    puts("Codex unreadable session isolation and recovery passed");
}

int main(void) {
    @autoreleasepool {
        NSString *home = NSProcessInfo.processInfo.environment[@"CC_PETS_CODEX_HOME"];
        @autoreleasepool { CheckClaudeStreaming(home); }
        NSString *agy = [home stringByAppendingPathComponent:@"agy-stream-test"];
        @autoreleasepool { CheckAntigravityStreaming(agy, NO); }
        @autoreleasepool { CheckAntigravityStreaming(agy, YES); }
        CheckCodexTimeline(home);
        CheckUnreadableSession([home stringByAppendingPathComponent:@"partial-fixture"]);
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        // 日期目录名参与窗口剪枝，写死日期的话这个测试会在 8 天后自己过期。
        NSDateFormatter *dayFormatter = [NSDateFormatter new];
        dayFormatter.dateFormat = @"yyyy/MM/dd";
        NSString *(^sessionDirectory)(NSTimeInterval) = ^(NSTimeInterval when) {
            NSString *path = [home stringByAppendingPathComponent:[NSString stringWithFormat:
                @"sessions/%@", [dayFormatter stringFromDate:
                    [NSDate dateWithTimeIntervalSince1970:when]]]];
            [NSFileManager.defaultManager createDirectoryAtPath:path
                withIntermediateDirectories:YES attributes:nil error:nil];
            return path;
        };
        NSString *directory = sessionDirectory(now);
        NSTimeInterval fiveReset = now + 1800;
        NSTimeInterval weekReset = now + 3600;
        NSArray<NSDictionary *> *fixtures = @[
            @{@"name": @"stale.jsonl", @"time": @(now - 700000), @"input": @300,
                @"cached": @40, @"output": @60, @"mtime": @(now - 30)},
            @{@"name": @"week.jsonl", @"time": @(now - 20000), @"input": @120,
                @"cached": @20, @"output": @60, @"mtime": @(now - 20)},
            @{@"name": @"latest.jsonl", @"time": @(now - 1000), @"input": @60,
                @"cached": @10, @"output": @30, @"mtime": @(now - 10), @"limits": @YES}
        ];
        for (NSDictionary *fixture in fixtures) {
            NSString *path = [directory stringByAppendingPathComponent:fixture[@"name"]];
            NSData *data = TokenEvent([fixture[@"time"] doubleValue],
                [fixture[@"input"] unsignedLongLongValue],
                [fixture[@"cached"] unsignedLongLongValue],
                [fixture[@"output"] unsignedLongLongValue],
                [fixture[@"limits"] boolValue], fiveReset, weekReset, 1);
            [data writeToFile:path atomically:YES];
            [NSFileManager.defaultManager setAttributes:@{
                NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:[fixture[@"mtime"] doubleValue]]
            } ofItemAtPath:path error:nil];
        }
        // 会话横跨 5 小时窗口起点：5 小时只应计入后一条，7 天使用会话累计值。
        NSString *crossingPath = [directory stringByAppendingPathComponent:@"crossing.jsonl"];
        NSMutableData *crossing = [TokenEvent(now - 17000, 24, 4, 12, NO,
            fiveReset, weekReset, 1) mutableCopy];
        [crossing appendData:TokenEvent(now - 15000, 24, 4, 12, NO,
            fiveReset, weekReset, 2)];
        [crossing writeToFile:crossingPath atomically:YES];
        [NSFileManager.defaultManager setAttributes:@{
            NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:now - 15]
        } ofItemAtPath:crossingPath error:nil];

        NSDictionary *tokens = LatestUsage()[@"tokenUsage"];
        NSDictionary *five = tokens[@"fiveHour"];
        NSDictionary *week = tokens[@"week"];
        if ([five[@"total_tokens"] unsignedLongLongValue] != 140 ||
            [week[@"total_tokens"] unsignedLongLongValue] != 380 ||
            [week[@"input_tokens"] unsignedLongLongValue] != 228 ||
            [week[@"cached_input_tokens"] unsignedLongLongValue] != 38 ||
            [week[@"output_tokens"] unsignedLongLongValue] != 114) {
            NSLog(@"Token 聚合不正确: %@", tokens);
            return EXIT_FAILURE;
        }
        puts("Codex 5 小时/7 天 Token 聚合测试通过");

        // Codex 会把同一份 token_count 重复写进会话。跨窗口那一段若按 last_token_usage
        // 累加就会把重复的算两遍，因此改成 total_token_usage 求差——累计值对重复是幂等的。
        NSString *duplicateHome = [home stringByAppendingPathComponent:@"duplicate-events"];
        NSString *duplicateDirectory = [duplicateHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:duplicateDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableData *duplicated = [TokenEvent(now - 17000, 24, 4, 12, YES,
            fiveReset, weekReset, 1) mutableCopy];
        [duplicated appendData:TokenEvent(now - 15000, 24, 4, 12, NO, fiveReset, weekReset, 2)];
        [duplicated appendData:TokenEvent(now - 15000, 24, 4, 12, NO, fiveReset, weekReset, 2)];
        [duplicated writeToFile:[duplicateDirectory
            stringByAppendingPathComponent:@"duplicate.jsonl"] atomically:YES];
        setenv("CC_PETS_CODEX_HOME", duplicateHome.fileSystemRepresentation, 1);
        NSDictionary *duplicateFive = LatestUsage()[@"tokenUsage"][@"fiveHour"];
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        if ([duplicateFive[@"total_tokens"] unsignedLongLongValue] != 40) {
            NSLog(@"重复 token_count 被重复计入: %@", duplicateFive);
            return EXIT_FAILURE;
        }
        puts("Codex 重复 token_count 不重复计入测试通过");

        // resume / 上下文压缩之后 total_token_usage 会在同一个会话文件里归零重来。只认末行
        // 累计值的话，归零之前那一整段全被吞掉（实测最狠的会话漏掉 96%）。因此会话要按
        // 归零点切段：段内仍用累计值求差，段与段相加。两条取数路径都要覆盖——
        // reset.jsonl 整段落在 5 小时窗口内（走末行累计值），crossing-reset.jsonl 跨窗口
        // 起点（走窗口内求差，且归零把窗口前取到的基线一并作废）。
        NSString *resetHome = [home stringByAppendingPathComponent:@"reset-events"];
        NSString *resetDirectory = [resetHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:resetDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        // 段一 100 → 300，归零后段二 10 → 50，合计 350。
        NSMutableData *reset = [TokenEvent(now - 1000, 100, 0, 0, NO,
            fiveReset, weekReset, 1) mutableCopy];
        [reset appendData:TokenEvent(now - 800, 100, 0, 0, NO, fiveReset, weekReset, 3)];
        [reset appendData:TokenEvent(now - 600, 10, 0, 0, NO, fiveReset, weekReset, 1)];
        [reset appendData:TokenEvent(now - 400, 10, 0, 0, NO, fiveReset, weekReset, 5)];
        [reset writeToFile:[resetDirectory stringByAppendingPathComponent:@"reset.jsonl"]
            atomically:YES];
        // 5 小时窗口起点是 now - 16200：窗口前基线 100，段一窗口内到 400（计 300），
        // 归零后段二从 0 起算到 60（计 60），合计 360。
        NSMutableData *crossingReset = [TokenEvent(now - 17000, 100, 0, 0, YES,
            fiveReset, weekReset, 1) mutableCopy];
        [crossingReset appendData:TokenEvent(now - 15000, 100, 0, 0, NO, fiveReset, weekReset, 4)];
        [crossingReset appendData:TokenEvent(now - 14000, 10, 0, 0, NO, fiveReset, weekReset, 1)];
        [crossingReset appendData:TokenEvent(now - 13000, 10, 0, 0, NO, fiveReset, weekReset, 6)];
        [crossingReset writeToFile:[resetDirectory
            stringByAppendingPathComponent:@"crossing-reset.jsonl"] atomically:YES];
        setenv("CC_PETS_CODEX_HOME", resetHome.fileSystemRepresentation, 1);
        NSDictionary *resetFive = LatestUsage()[@"tokenUsage"][@"fiveHour"];
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        if ([resetFive[@"total_tokens"] unsignedLongLongValue] != 710 ||
            [resetFive[@"input_tokens"] unsignedLongLongValue] != 710) {
            NSLog(@"会话内累计值归零后漏算: %@", resetFive);
            return EXIT_FAILURE;
        }
        puts("Codex 会话内累计值归零仍全额计入测试通过");

        // 过期日期目录必须按目录名剪掉：文件内时间戳再新也不该被计入。
        // 扫描窗口要覆盖"上月同期"对比，已经回溯到上月月初（最多约两个自然月），因此这里
        // 取 120 天前——它同时落在天数上限和最早时间点之外，才是无歧义的"过期目录"。
        const NSTimeInterval ancientAge = 120 * 86400;
        NSString *ancientDirectory = sessionDirectory(now - ancientAge);
        NSString *ancientPath = [ancientDirectory stringByAppendingPathComponent:@"ancient.jsonl"];
        [TokenEvent(now - 60, 900, 60, 39, NO, fiveReset, weekReset, 1)
            writeToFile:ancientPath atomically:YES];
        [NSFileManager.defaultManager setAttributes:@{
            NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:now - ancientAge]
        } ofItemAtPath:ancientPath error:nil];
        if ([LatestUsage()[@"tokenUsage"][@"week"][@"total_tokens"] unsignedLongLongValue] != 380) {
            NSLog(@"过期日期目录未被剪枝");
            return EXIT_FAILURE;
        }
        puts("Codex 过期日期目录剪枝测试通过");

        // 反过来：目录早就过期、但文件今天仍在被追加（`codex resume` 续写旧会话，目录名
        // 停在建会话那天）。这类会话必须照常参与聚合——实测有用户近 8 天的全部 token_count
        // 都写在 15 天前的目录里，按目录名一刀切会让"今日 / 最近 7 天"恒为 0。
        // 与上面那条 ancient.jsonl 正好互为对照：判据是 mtime，不是文件里的时间戳。
        NSString *resumedHome = [home stringByAppendingPathComponent:@"resumed-old-session"];
        NSString *resumedDirectory = [resumedHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:
                [NSDate dateWithTimeIntervalSince1970:now - 15 * 86400]]]];
        [NSFileManager.defaultManager createDirectoryAtPath:resumedDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *resumedPath = [resumedDirectory
            stringByAppendingPathComponent:@"resumed.jsonl"];
        NSMutableData *resumed = [TokenEvent(now - 16 * 86400, 1000, 0, 0, YES,
            fiveReset, weekReset, 1) mutableCopy];
        [resumed appendData:TokenEvent(now - 120, 1000, 0, 0, YES, fiveReset, weekReset, 2)];
        [resumed writeToFile:resumedPath atomically:YES];
        [NSFileManager.defaultManager setAttributes:@{
            NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:now - 60]
        } ofItemAtPath:resumedPath error:nil];
        setenv("CC_PETS_CODEX_HOME", resumedHome.fileSystemRepresentation, 1);
        NSDictionary *resumedTokens = LatestUsage()[@"tokenUsage"];
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        // 窗口前的基线是第一条累计值 1000，今天这条累计到 2000，窗口内计 1000。
        if ([resumedTokens[@"today"][@"total_tokens"] unsignedLongLongValue] != 1000 ||
            [resumedTokens[@"recentWeek"][@"total_tokens"] unsignedLongLongValue] != 1000) {
            NSLog(@"续写旧日期目录的会话未参与聚合: %@", resumedTokens);
            return EXIT_FAILURE;
        }
        puts("Codex 续写旧日期目录会话仍计入测试通过");

        // 有会话但没有一条落在窗口内时应为 0，不能退化成"无数据"。
        NSString *emptyHome = [home stringByAppendingPathComponent:@"empty-window"];
        NSString *emptyDirectory = [emptyHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:emptyDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        [TokenEvent(now - 20000, 100, 0, 0, YES, fiveReset, weekReset, 1)
            writeToFile:[emptyDirectory stringByAppendingPathComponent:@"old.jsonl"] atomically:YES];
        setenv("CC_PETS_CODEX_HOME", emptyHome.fileSystemRepresentation, 1);
        NSDictionary *emptyFive = LatestUsage()[@"tokenUsage"][@"fiveHour"];
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        if (![emptyFive isKindOfClass:NSDictionary.class] ||
            [emptyFive[@"total_tokens"] unsignedLongLongValue] != 0) {
            NSLog(@"窗口内无会话应聚合为 0，实际: %@", emptyFive);
            return EXIT_FAILURE;
        }
        puts("Codex 空窗口 Token 归零测试通过");

        // 账号是共享的，别人把额度用完时本机这份百分比不会动：官方从此只回 primary/
        // secondary 全 null，旧值被原样挂着，还正好指向"我还有额度"的相反结论。
        // 认 usage_limit_exceeded 事件，把这一刻之后的额度按耗尽处理；等新的额度快照
        // 落盘（窗口重置或别人释放），标记要自动消失。
        NSString *exhaustedHome = [home stringByAppendingPathComponent:@"exhausted"];
        NSString *exhaustedDirectory = [exhaustedHome stringByAppendingPathComponent:
            [NSString stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:exhaustedDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *exhaustedPath = [exhaustedDirectory
            stringByAppendingPathComponent:@"rollout.jsonl"];
        NSMutableData *exhaustedLines = [NSMutableData data];
        [exhaustedLines appendData:TokenEvent(now - 3000, 60, 10, 30, YES, fiveReset, weekReset, 1)];
        [exhaustedLines appendData:NullLimitsEvent(now - 100)];
        [exhaustedLines appendData:UsageLimitErrorEvent(now - 90)];
        [exhaustedLines writeToFile:exhaustedPath atomically:YES];
        setenv("CC_PETS_CODEX_HOME", exhaustedHome.fileSystemRepresentation, 1);
        NSDictionary *exhausted = LatestUsage();
        if (![exhausted[@"exhaustedAt"] isKindOfClass:NSNumber.class]) {
            NSLog(@"额度被拒后应标记为已用尽: %@", exhausted);
            setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
            return EXIT_FAILURE;
        }
        // 全 null 的 rate_limits 不能把上一份仍然有效的窗口抹掉。
        if ([exhausted[@"week"][@"used_percent"] doubleValue] != 34) {
            NSLog(@"全 null 的 rate_limits 不应覆盖上一份额度: %@", exhausted);
            setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
            return EXIT_FAILURE;
        }
        NSFileHandle *recovery = [NSFileHandle fileHandleForWritingAtPath:exhaustedPath];
        [recovery seekToEndOfFile];
        [recovery writeData:TokenEvent(now - 10, 60, 10, 30, YES, fiveReset, weekReset, 1)];
        [recovery closeFile];
        NSDictionary *recovered = LatestUsage();
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        if (recovered[@"exhaustedAt"]) {
            NSLog(@"更新的额度快照应清掉耗尽标记: %@", recovered);
            return EXIT_FAILURE;
        }
        puts("Codex 额度耗尽标记与恢复测试通过");

        // 受限之后官方常年只回全 null 的 rate_limits，"等一份更新的快照"可能永远等不到。
        // 快照里最短窗口的 resets_at 一过，那个窗口必然已经重置，标记必须自己失效——
        // 否则一次限流会让卡片永久挂着"额度受限"，趋势曲线也跟着永久停更。
        NSString *staleHome = [home stringByAppendingPathComponent:@"exhausted-stale"];
        NSString *staleDirectory = [staleHome stringByAppendingPathComponent:
            [NSString stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:staleDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableData *staleLines = [NSMutableData data];
        // 快照的 5 小时窗口在 60 秒前就该重置了，之后再撞上限流也只说明"那一刻被拒"。
        [staleLines appendData:TokenEvent(now - 3000, 60, 10, 30, YES, now - 60, now + 3600, 1)];
        [staleLines appendData:NullLimitsEvent(now - 100)];
        [staleLines appendData:UsageLimitErrorEvent(now - 90)];
        [staleLines writeToFile:[staleDirectory stringByAppendingPathComponent:@"rollout.jsonl"]
            atomically:YES];
        setenv("CC_PETS_CODEX_HOME", staleHome.fileSystemRepresentation, 1);
        NSDictionary *stale = LatestUsage();
        setenv("CC_PETS_CODEX_HOME", home.fileSystemRepresentation, 1);
        if (stale[@"exhaustedAt"]) {
            NSLog(@"窗口重置时刻已过时不应再判为额度受限: %@", stale);
            return EXIT_FAILURE;
        }
        // 失效的只是受限标记，官方百分比仍是上一份快照，不能被一起清掉。
        if ([stale[@"week"][@"used_percent"] doubleValue] != 34) {
            NSLog(@"受限标记失效不应带走官方百分比: %@", stale);
            return EXIT_FAILURE;
        }
        puts("Codex 受限标记过期失效测试通过");

        // Token 聚合按窗口节流：额度百分比要实时跟进，Token 沿用缓存；
        // 全量刷新必须绕过节流立即重算。
        CodexUsageReader *reader = [CodexUsageReader new];
        NSString *latestPath = [directory stringByAppendingPathComponent:@"latest.jsonl"];
        if ([[reader refresh][@"tokenUsage"][@"week"][@"total_tokens"] unsignedLongLongValue] != 380) {
            NSLog(@"首次 refresh 的 Token 聚合不正确");
            return EXIT_FAILURE;
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:latestPath];
        [handle seekToEndOfFile];
        // 会话累计值翻倍：latest.jsonl 的贡献从 100 变成 200，7 天合计 380 → 480。
        [handle writeData:TokenEvent(now - 500, 60, 10, 30, YES, fiveReset, weekReset, 2)];
        [handle closeFile];
        NSDictionary *throttled = [reader refresh];
        if (![throttled[@"fiveHour"] isKindOfClass:NSDictionary.class]) {
            NSLog(@"节流不应影响额度本身的增量跟读");
            return EXIT_FAILURE;
        }
        if (![throttled[@"tokenUsage"][@"week"] isKindOfClass:NSDictionary.class] ||
            [throttled[@"tokenUsage"][@"week"][@"total_tokens"] unsignedLongLongValue] != 380) {
            NSLog(@"节流期内不应重算 Token，且不能丢失 tokenUsage: %@", throttled[@"tokenUsage"]);
            return EXIT_FAILURE;
        }
        if ([[reader refreshWithFullDiscovery][@"tokenUsage"][@"week"][@"total_tokens"]
                unsignedLongLongValue] != 480) {
            NSLog(@"全量刷新未绕过节流重算 Token");
            return EXIT_FAILURE;
        }
        puts("Codex Token 聚合节流与强制刷新测试通过");

        // 桌宠是被某个客户端 open 起来的常驻进程，会一直带着当时的 CODEX_HOME。
        // 用它选目录就等于永久绑定到第一个拉起桌宠的那份配置，和 CLAUDE_CONFIG_DIR 同理。
        NSString *decoyHome = [home stringByAppendingPathComponent:@"decoy-codex"];
        NSString *decoyDirectory = [decoyHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:NSDate.date]]];
        [NSFileManager.defaultManager createDirectoryAtPath:decoyDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        [TokenEvent(now - 100, 90000, 0, 0, YES, fiveReset, weekReset, 1)
            writeToFile:[decoyDirectory stringByAppendingPathComponent:@"decoy.jsonl"]
            atomically:YES];
        setenv("CODEX_HOME", decoyHome.fileSystemRepresentation, 1);
        unsigned long long ignored = [LatestUsage()[@"tokenUsage"][@"week"][@"total_tokens"]
            unsignedLongLongValue];
        unsetenv("CODEX_HOME");
        if (ignored != 480) {
            NSLog(@"桌宠端不该跟随继承来的 CODEX_HOME，实际: %llu", ignored);
            return EXIT_FAILURE;
        }
        puts("Codex 桌宠忽略继承的 CODEX_HOME 测试通过");

        // Claude Code：转录行是单次请求的增量，且 --resume/fork/compact 会把旧行原样
        // 复制进新文件，因此必须逐条落窗口累加并全局去重。
        NSString *root = home.stringByDeletingLastPathComponent;
        NSString *claudeHome = [root stringByAppendingPathComponent:@"claude"];
        NSString *stateDirectory = [root stringByAppendingPathComponent:@"claude-state"];
        [NSFileManager.defaultManager createDirectoryAtPath:stateDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        // 桌宠端认的是 CC_PETS_CLAUDE_CONFIG_DIR，不是会话级的 CLAUDE_CONFIG_DIR。
        setenv("CC_PETS_CLAUDE_CONFIG_DIR", claudeHome.fileSystemRepresentation, 1);
        setenv("CC_PETS_STATE_DIR", stateDirectory.fileSystemRepresentation, 1);

        NSString *(^project)(NSString *) = ^(NSString *name) {
            NSString *path = [claudeHome stringByAppendingPathComponent:
                [@"projects" stringByAppendingPathComponent:name]];
            [NSFileManager.defaultManager createDirectoryAtPath:path
                withIntermediateDirectories:YES attributes:nil error:nil];
            return path;
        };
        // 每条记录固定 1/2/3/4，合计 10，方便按条数反推期望值。
        NSData *(^assistantLine)(NSTimeInterval, NSString *, NSString *, NSString *) =
            ^(NSTimeInterval at, NSString *identifier, NSString *request, NSString *uuid) {
            NSMutableDictionary *message = [@{@"usage": @{
                @"input_tokens": @1, @"output_tokens": @2,
                @"cache_read_input_tokens": @3, @"cache_creation_input_tokens": @4
            }} mutableCopy];
            if (identifier) message[@"id"] = identifier;
            NSMutableDictionary *line = [@{@"type": @"assistant", @"timestamp": Timestamp(at),
                @"message": message} mutableCopy];
            if (request) line[@"requestId"] = request;
            if (uuid) line[@"uuid"] = uuid;
            NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:line options:0
                error:nil] mutableCopy];
            [data appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
            return (NSData *)data;
        };

        NSTimeInterval claudeFiveReset = now + 1800;
        NSTimeInterval claudeWeekReset = now + 3600;
        NSTimeInterval claudeFiveStart = claudeFiveReset - 300 * 60;
        void (^writeLimits)(NSDictionary *) = ^(NSDictionary *limits) {
            [[NSJSONSerialization dataWithJSONObject:limits options:0 error:nil]
                writeToFile:ClaudeUsagePath() atomically:YES];
        };
        writeLimits(@{@"five_hour": @{@"used_percentage": @23, @"resets_at": @(claudeFiveReset)},
                      @"seven_day": @{@"used_percentage": @41, @"resets_at": @(claudeWeekReset)}});

        NSMutableData *first = [NSMutableData data];
        [first appendData:assistantLine(now - 100, @"m1", @"r1", @"u1")];   // 5 小时 + 7 天
        [first appendData:assistantLine(now - 200, @"m2", @"r2", @"u2")];   // 5 小时 + 7 天
        // 夹住 5 小时窗口的起点：内侧计入，外侧只进 7 天。不取端点本身，因为时间戳只
        // 保留到毫秒，端点会被取整挤出窗口，断言会随运行时刻抖动。
        [first appendData:assistantLine(claudeFiveStart + 1, @"m7", @"r7", @"u7")];
        [first appendData:assistantLine(claudeFiveStart - 1, @"m8", @"r8", @"u8")];
        [first appendData:assistantLine(now - 20000, @"m4", @"r4", @"u4")]; // 只在 7 天内
        [first appendData:assistantLine(now - 700000, @"m5", @"r5", @"u5")]; // 两个窗口都在外
        [first appendData:assistantLine(now - 300, nil, nil, @"u6")];       // 缺 id/requestId
        [first writeToFile:[project(@"-Users-a") stringByAppendingPathComponent:@"a.jsonl"]
            atomically:YES];

        NSMutableData *forked = [NSMutableData data];
        [forked appendData:assistantLine(now - 100, @"m1", @"r1", @"u1")];  // fork 复制，必须去重
        [forked appendData:assistantLine(now - 300, nil, nil, @"u6")];      // uuid 回退去重
        [forked writeToFile:[project(@"-Users-b") stringByAppendingPathComponent:@"b.jsonl"]
            atomically:YES];

        NSDictionary *claude = LatestClaudeUsage()[@"tokenUsage"];
        if ([claude[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 40 ||
            [claude[@"week"][@"total_tokens"] unsignedLongLongValue] != 60 ||
            [claude[@"week"][@"input_tokens"] unsignedLongLongValue] != 6 ||
            [claude[@"week"][@"output_tokens"] unsignedLongLongValue] != 12 ||
            [claude[@"week"][@"cached_input_tokens"] unsignedLongLongValue] != 18 ||
            [claude[@"week"][@"cache_write_input_tokens"] unsignedLongLongValue] != 24) {
            NSLog(@"Claude Token 聚合不正确: %@", claude);
            return EXIT_FAILURE;
        }
        if (![claude[@"source"] isEqualToString:@"local"]) {
            NSLog(@"Claude Token 来源标记不正确: %@", claude[@"source"]);
            return EXIT_FAILURE;
        }
        puts("Claude Code 5 小时/7 天 Token 聚合与跨文件去重测试通过");

        // 缺 resets_at 或窗口已过期时，官方口径没了，但 Token 一直是本机数出来的：降级成
        // 按本机时钟往回推的滚动窗口继续统计，而不是整列退化成 `--`。
        // 滚动 5 小时窗口把 claudeFiveStart±1 两条和 now-100/-200/-300 都圈进来（5 条 50），
        // now-20000 落在窗外；滚动 7 天只把 now-700000 排除在外（6 条 60）。
        writeLimits(@{@"five_hour": @{@"used_percentage": @23},
                      @"seven_day": @{@"used_percentage": @41, @"resets_at": @(now - 60)}});
        NSDictionary *degraded = LatestClaudeUsage()[@"tokenUsage"];
        if ([degraded[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 50 ||
            [degraded[@"week"][@"total_tokens"] unsignedLongLongValue] != 60) {
            NSLog(@"缺失或过期的额度窗口应降级为滚动窗口统计: %@", degraded);
            return EXIT_FAILURE;
        }
        // 窗口到期后没人再上报，旧百分比不能继续挂着（实测 5 小时窗口重置后仍显示剩余 0%）。
        // 缺 resets_at 的旧记录无从判断，照旧保留。
        NSDictionary *expiredLimits = LatestClaudeUsage();
        if (expiredLimits[@"week"] != NSNull.null ||
            [expiredLimits[@"fiveHour"][@"used_percentage"] integerValue] != 23) {
            NSLog(@"已过期的额度窗口应清掉，缺 resets_at 的应保留: %@", expiredLimits);
            return EXIT_FAILURE;
        }
        puts("Claude Code 额度窗口缺失与过期降级测试通过");

        // 额度快照文件压根不存在（第三方 statusline 注入不进去、或账号本身不带 rate_limits）
        // 时，Token 也必须照常统计：本机数出来的用量不该被官方额度一票否决，否则面板上
        // Claude 整行都是 `--`，看起来像统计坏了。窗口口径与上面的降级用例一致。
        [NSFileManager.defaultManager removeItemAtPath:ClaudeUsagePath() error:nil];
        NSDictionary *withoutLimits = LatestClaudeUsage();
        NSDictionary *withoutLimitsTokens = withoutLimits[@"tokenUsage"];
        if ([withoutLimitsTokens[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 50 ||
            [withoutLimitsTokens[@"week"][@"total_tokens"] unsignedLongLongValue] != 60 ||
            [withoutLimitsTokens[@"today"][@"total_tokens"] unsignedLongLongValue] == 0) {
            NSLog(@"缺少额度快照时 Token 被一并吞掉: %@", withoutLimits);
            return EXIT_FAILURE;
        }
        // 百分比该缺就缺：没有额度数据时两个窗口都是 null，不能凭空造一个。
        if (withoutLimits[@"fiveHour"] != NSNull.null || withoutLimits[@"week"] != NSNull.null) {
            NSLog(@"缺少额度快照时不应有额度窗口: %@", withoutLimits);
            return EXIT_FAILURE;
        }
        writeLimits(@{@"five_hour": @{@"used_percentage": @23, @"resets_at": @(claudeFiveReset)},
                      @"seven_day": @{@"used_percentage": @41, @"resets_at": @(claudeWeekReset)}});
        puts("Claude Code 缺少额度快照仍统计 Token 测试通过");

        // 汇总条要并列展示两家，而两家的 resets_at 并不一致，按各自订阅窗口算出来的数不在
        // 同一区间上。自然日窗口与额度完全脱钩：这里把额度窗口整个抽掉，today /
        // recentWeek 仍须照常统计。
        writeLimits(@{@"five_hour": @{@"used_percentage": @23},
                      @"seven_day": @{@"used_percentage": @41}});
        NSDictionary *rolling = LatestClaudeUsage()[@"tokenUsage"];
        if ([rolling[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 50 ||
            [rolling[@"week"][@"total_tokens"] unsignedLongLongValue] != 60) {
            NSLog(@"额度窗口整个抽掉时仍应有滚动窗口的统计: %@", rolling);
            return EXIT_FAILURE;
        }
        // today 是本地自然日窗口，夹具却是按"距 now 多少秒"铺的，两者的相对位置随运行时刻
        // 变化：跨过午夜之后，claudeFiveStart±1 和 now-20000 这三条会落到昨天去。写死 60
        // 只在本地时间晚于约 05:34 时成立，凌晨跑必挂，所以按同一口径现算期望值。
        // 去重后的 6 条各 10，m1/u6 被 fork 复制的那两条不重复计入。
        NSTimeInterval fixtureAt[] = {
            now - 100, now - 200, claudeFiveStart + 1, claudeFiveStart - 1, now - 20000, now - 300
        };
        NSTimeInterval midnight = [NSCalendar.currentCalendar
            startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:now]].timeIntervalSince1970;
        NSDate *expectedWeekStartDate = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay
            value:-6 toDate:[NSDate dateWithTimeIntervalSince1970:midnight] options:0];
        NSTimeInterval expectedWeekStart = expectedWeekStartDate.timeIntervalSince1970;
        unsigned long long expectedToday = 0;
        for (NSUInteger index = 0; index < sizeof(fixtureAt) / sizeof(fixtureAt[0]); index++) {
            // 与 ClaudeTokenTotals 的窗口边界一致：[start, end)。
            if (fixtureAt[index] >= midnight) expectedToday += 10;
        }
        if ([rolling[@"today"][@"total_tokens"] unsignedLongLongValue] != expectedToday ||
            [rolling[@"recentWeek"][@"total_tokens"] unsignedLongLongValue] != 60 ||
            fabs([rolling[@"recentWeekStartsAt"] doubleValue] - expectedWeekStart) > 0.5) {
            NSLog(@"自然日窗口应与额度窗口无关地照常统计（today 期望 %llu）: %@",
                expectedToday, rolling);
            return EXIT_FAILURE;
        }
        puts("Claude Code 汇总口径与订阅窗口解耦测试通过");

        // Codex 侧同样要给出自然日口径，否则汇总条里的两家数据不可比。
        NSDictionary *codexRolling = LatestUsage()[@"tokenUsage"];
        if (![codexRolling[@"today"] isKindOfClass:NSDictionary.class] ||
            ![codexRolling[@"recentWeek"] isKindOfClass:NSDictionary.class] ||
            fabs([codexRolling[@"recentWeekStartsAt"] doubleValue] - expectedWeekStart) > 0.5) {
            NSLog(@"Codex 缺少自然日口径的 Token 统计: %@", codexRolling);
            return EXIT_FAILURE;
        }
        puts("Codex 汇总口径与订阅窗口解耦测试通过");

        // 一台机器上可以有多个 Claude 配置目录（~/.claude 与 ~/.claude-example），各自是不同
        // 账号、不同额度。桌宠是被某个客户端 open 起来的常驻进程，会把当时的
        // CLAUDE_CONFIG_DIR 一直带着——用它选目录，桌宠就会永久只统计"第一个拉起它的
        // 账号"，主账号一条都进不来（实测差 26 倍）。所以桌宠端必须无视这个变量。
        NSString *foreign = [root stringByAppendingPathComponent:@"claude-example"];
        [NSFileManager.defaultManager createDirectoryAtPath:
            [foreign stringByAppendingPathComponent:@"projects/-Users-x"]
            withIntermediateDirectories:YES attributes:nil error:nil];
        [assistantLine(now - 100, @"n1", @"nr1", @"nu1")
            writeToFile:[foreign stringByAppendingPathComponent:@"projects/-Users-x/n.jsonl"]
            atomically:YES];
        writeLimits(@{@"five_hour": @{@"used_percentage": @23, @"resets_at": @(claudeFiveReset)},
                      @"seven_day": @{@"used_percentage": @41, @"resets_at": @(claudeWeekReset)}});

        setenv("CLAUDE_CONFIG_DIR", foreign.fileSystemRepresentation, 1);
        NSDictionary *inherited = LatestClaudeUsage()[@"tokenUsage"];
        unsigned long long inheritedWeek =
            [inherited[@"recentWeek"][@"total_tokens"] unsignedLongLongValue];
        unsigned long long inheritedFive =
            [inherited[@"fiveHour"][@"total_tokens"] unsignedLongLongValue];
        unsetenv("CLAUDE_CONFIG_DIR");
        // 另一个目录里只有 1 条记录（10）；主账号有 6 条（60）。读错目录会立刻露馅。
        if (inheritedWeek != 60 || inheritedFive != 40) {
            NSLog(@"桌宠受继承的 CLAUDE_CONFIG_DIR 影响了: 7天=%llu 5小时=%llu",
                inheritedWeek, inheritedFive);
            return EXIT_FAILURE;
        }
        puts("Claude Code 桌宠忽略继承的 CLAUDE_CONFIG_DIR 测试通过");

        // 额度是按账号的：两个配置目录必须写到不同文件，否则各自的 statusline 会互相
        // 覆盖，面板就会把 A 账号的剩余百分比配上 B 账号的用量。
        NSString *mine = ClaudeUsagePathForConfigDirectory(DefaultClaudeConfigDirectory());
        NSString *theirs = ClaudeUsagePathForConfigDirectory(foreign);
        if ([mine isEqualToString:theirs]) {
            NSLog(@"不同配置目录共用了同一个额度文件: %@", mine);
            return EXIT_FAILURE;
        }
        setenv("CLAUDE_CONFIG_DIR", foreign.fileSystemRepresentation, 1);
        NSString *recorded = ClaudeUsagePath();
        unsetenv("CLAUDE_CONFIG_DIR");
        // 记录端跑在 CLI 会话里，必须按会话真正使用的目录落盘。
        if (![recorded isEqualToString:theirs]) {
            NSLog(@"记录端没有按会话的 CLAUDE_CONFIG_DIR 落盘: %@", recorded);
            return EXIT_FAILURE;
        }
        NSString *sameNameElsewhere = [NSTemporaryDirectory()
            stringByAppendingPathComponent:foreign.lastPathComponent];
        NSString *sameNamePath = ClaudeUsagePathForConfigDirectory(sameNameElsewhere);
        if ([sameNamePath isEqualToString:theirs]) {
            NSLog(@"末级同名的不同配置目录共用了额度文件: %@", sameNamePath);
            return EXIT_FAILURE;
        }
        puts("Claude Code 多配置目录额度文件隔离测试通过");

        // 子 agent（Task/Explore）的转录单独落在 <project>/<session-uuid>/subagents/ 下，
        // 只扫项目目录一层的话这部分用量整块漏掉。同时验证去重是全局的：子链里被复制的
        // 主线记录（m1/r1）不能再算一遍。
        NSString *subagents = [project(@"-Users-a")
            stringByAppendingPathComponent:@"a/subagents"];
        [NSFileManager.defaultManager createDirectoryAtPath:subagents
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableData *sidechain = [NSMutableData data];
        [sidechain appendData:assistantLine(now - 150, @"s1", @"sr1", @"su1")]; // 5 小时 + 7 天
        [sidechain appendData:assistantLine(now - 100, @"m1", @"r1", @"u1")];   // 与主线重复
        [sidechain writeToFile:[subagents stringByAppendingPathComponent:@"agent-x.jsonl"]
            atomically:YES];

        NSDictionary *withSubagents = LatestClaudeUsage()[@"tokenUsage"];
        unsigned long long subFive =
            [withSubagents[@"fiveHour"][@"total_tokens"] unsignedLongLongValue];
        unsigned long long subWeek =
            [withSubagents[@"week"][@"total_tokens"] unsignedLongLongValue];
        // 主账号原本 5 小时 40 / 7 天 60，子 agent 只多出 s1 这一条（10）。
        if (subFive != 50 || subWeek != 70) {
            NSLog(@"子 agent 的 Token 没有被统计或重复计入: 5小时=%llu 7天=%llu",
                subFive, subWeek);
            return EXIT_FAILURE;
        }
        puts("Claude Code 子 agent 转录纳入统计测试通过");

        // 主会话文件已经滚出窗口的会话，不再下钻它的 subagents：projects/ 只增不减，
        // 无条件下钻等于给每个历史会话白跑一次 readdir。Task 的调用和结果都写在主会话
        // 文件里，主文件不在窗口内，它的子 agent 也不可能在。
        NSString *staleProject = project(@"-Users-d");
        NSString *stalePath = [staleProject stringByAppendingPathComponent:@"d.jsonl"];
        [assistantLine(now - 100, @"d1", @"dr1", @"du1") writeToFile:stalePath atomically:YES];
        NSString *staleSubagents = [staleProject stringByAppendingPathComponent:@"d/subagents"];
        [NSFileManager.defaultManager createDirectoryAtPath:staleSubagents
            withIntermediateDirectories:YES attributes:nil error:nil];
        [assistantLine(now - 150, @"d2", @"dr2", @"du2")
            writeToFile:[staleSubagents stringByAppendingPathComponent:@"agent-z.jsonl"]
            atomically:YES];
        // 主会话文件的 mtime 推到 120 天前，子 agent 文件保持最新。取 120 天而不是 30 天：
        // 转录的读取窗口已经回溯到上月月初，30 天前的主会话仍可能落在窗口内。
        [NSFileManager.defaultManager setAttributes:
            @{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:now - 120 * 86400]}
            ofItemAtPath:stalePath error:nil];
        NSDictionary *pruned = LatestClaudeUsage()[@"tokenUsage"];
        if ([pruned[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 50 ||
            [pruned[@"week"][@"total_tokens"] unsignedLongLongValue] != 70) {
            NSLog(@"主会话文件滚出窗口后不该再下钻它的 subagents: %@", pruned);
            return EXIT_FAILURE;
        }
        puts("Claude Code 按主会话 mtime 剪枝 subagents 下钻测试通过");

        // 同一次请求会被拆成多行，每行带一份**递增**的 usage 快照。去重时保留第一条会
        // 取到流式过程中的中间值（本机实测 output 6→235），必须逐字段取最大值合并。
        NSMutableData *chunked = [NSMutableData data];
        NSData *(^usageLine)(NSTimeInterval, NSString *, NSString *, unsigned long long) =
            ^(NSTimeInterval at, NSString *identifier, NSString *request, unsigned long long out) {
            NSDictionary *line = @{@"type": @"assistant", @"timestamp": Timestamp(at),
                @"requestId": request,
                @"message": @{@"id": identifier, @"usage": @{
                    @"input_tokens": @1, @"output_tokens": @(out),
                    @"cache_read_input_tokens": @3, @"cache_creation_input_tokens": @4}}};
            NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:line options:0
                error:nil] mutableCopy];
            [data appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
            return (NSData *)data;
        };
        // 三行同属一次请求：output 2 → 2 → 500，合并后应记 500（连同 1/3/4 共 508）。
        [chunked appendData:usageLine(now - 250, @"c1", @"cr1", 2)];
        [chunked appendData:usageLine(now - 250, @"c1", @"cr1", 2)];
        [chunked appendData:usageLine(now - 250, @"c1", @"cr1", 500)];
        [chunked writeToFile:[project(@"-Users-e") stringByAppendingPathComponent:@"e.jsonl"]
            atomically:YES];

        NSDictionary *streamed = LatestClaudeUsage()[@"tokenUsage"];
        if ([streamed[@"fiveHour"][@"total_tokens"] unsignedLongLongValue] != 50 + 508 ||
            [streamed[@"fiveHour"][@"output_tokens"] unsignedLongLongValue] != 10 + 500) {
            NSLog(@"分块写入的 usage 快照应逐字段取最大值合并: %@", streamed);
            return EXIT_FAILURE;
        }
        puts("Claude Code 同一请求多行 usage 快照合并测试通过");

        // ---- 按模型的用量（CCPetsModelUsage）----
        // 换一套全新的目录：前面的用例往同一个 home 里写了没有模型信息的会话，会混进来。
        NSString *modelRoot = [home.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:@"model-usage"];
        NSString *modelCodexHome = [modelRoot stringByAppendingPathComponent:@"codex"];
        NSString *modelClaudeHome = [modelRoot stringByAppendingPathComponent:@"claude"];
        NSString *modelSupport = [modelRoot stringByAppendingPathComponent:@"support"];
        setenv("CC_PETS_CODEX_HOME", modelCodexHome.fileSystemRepresentation, 1);
        setenv("CC_PETS_CLAUDE_CONFIG_DIR", modelClaudeHome.fileSystemRepresentation, 1);
        setenv("CC_PETS_APPLICATION_SUPPORT_DIR", modelSupport.fileSystemRepresentation, 1);
        NSCalendar *calendar = NSCalendar.currentCalendar;
        NSDate *tomorrowStart = [calendar dateByAddingUnit:NSCalendarUnitDay value:1
            toDate:[calendar startOfDayForDate:NSDate.date] options:0];
        NSDate *rangeStart = [calendar dateByAddingUnit:NSCalendarUnitDay value:-3 toDate:tomorrowStart
            options:0];
        // 昨天中午：已经结束的自然日才进归档，今天还没结束。
        NSDate *yesterdayNoon = [calendar dateByAddingUnit:NSCalendarUnitHour value:12
            toDate:[calendar dateByAddingUnit:NSCalendarUnitDay value:-1
                toDate:[calendar startOfDayForDate:NSDate.date] options:0] options:0];
        NSTimeInterval noon = yesterdayNoon.timeIntervalSince1970;
        NSTimeInterval (^rangeStartTime)(void) = ^{ return rangeStart.timeIntervalSince1970; };
        NSDictionary *(^modelUsage)(NSString *) = ^(NSString *provider) {
            return CCPetsModelUsage(provider, rangeStartTime(), tomorrowStart.timeIntervalSince1970);
        };
        BOOL (^countsMatch)(NSDictionary *, unsigned long long, unsigned long long, unsigned long long,
            unsigned long long, unsigned long long) = ^(NSDictionary *counts, unsigned long long input,
            unsigned long long cacheRead, unsigned long long cacheWrite, unsigned long long output,
            unsigned long long requests) {
            return (BOOL)([counts[@"input"] unsignedLongLongValue] == input &&
                [counts[@"cacheRead"] unsignedLongLongValue] == cacheRead &&
                [counts[@"cacheWrite"] unsignedLongLongValue] == cacheWrite &&
                [counts[@"output"] unsignedLongLongValue] == output &&
                [counts[@"requests"] unsignedLongLongValue] == requests);
        };

        // Codex：model 在 turn_context 里，和 token_count 不在同一行；/model 切换后的增量归新模型。
        NSData *(^turnContext)(NSTimeInterval, NSString *) = ^(NSTimeInterval at, NSString *model) {
            return EventLine(@{@"timestamp": Timestamp(at), @"type": @"turn_context",
                @"payload": @{@"turn_id": @"t", @"model": model, @"cwd": @"/tmp"}});
        };
        NSString *modelDirectory = [modelCodexHome stringByAppendingPathComponent:[NSString
            stringWithFormat:@"sessions/%@", [dayFormatter stringFromDate:yesterdayNoon]]];
        [NSFileManager.defaultManager createDirectoryAtPath:modelDirectory
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *modelSession = [modelDirectory stringByAppendingPathComponent:@"rollout-models.jsonl"];
        NSMutableData *modelLog = [NSMutableData data];
        [modelLog appendData:turnContext(noon, @"gpt-a")];
        [modelLog appendData:TokenEvent(noon + 1, 100, 40, 10, NO, 0, 0, 1)];
        [modelLog appendData:TokenEvent(noon + 2, 100, 40, 10, NO, 0, 0, 1)];   // 重复写入，不能算两次
        [modelLog appendData:TokenEvent(noon + 3, 300, 100, 30, NO, 0, 0, 1)];
        [modelLog appendData:turnContext(noon + 4, @"gpt-b")];
        [modelLog appendData:TokenEvent(noon + 5, 500, 150, 70, NO, 0, 0, 1)];
        [modelLog writeToFile:modelSession atomically:YES];
        NSDictionary *codexModels = modelUsage(@"codex")[@"models"];
        // Codex 的 cached_input_tokens 是 input_tokens 的子集：非缓存输入 = input - cached。
        if (codexModels.count != 2 ||
            !countsMatch(codexModels[@"gpt-a"], 60 + 140, 100, 0, 30, 2) ||
            !countsMatch(codexModels[@"gpt-b"], 150, 50, 0, 40, 1)) {
            NSLog(@"Codex 按模型归属不正确: %@", codexModels);
            return EXIT_FAILURE;
        }
        // 追读：新增的 token_count 前面没有新的 turn_context，要接着上次落盘时的模型。
        NSFileHandle *modelHandle = [NSFileHandle fileHandleForWritingAtPath:modelSession];
        [modelHandle seekToEndOfFile];
        [modelHandle writeData:TokenEvent(noon + 6, 600, 150, 80, NO, 0, 0, 1)];
        [modelHandle closeFile];
        codexModels = modelUsage(@"codex")[@"models"];
        if (!countsMatch(codexModels[@"gpt-b"], 250, 50, 0, 50, 2) ||
            !countsMatch(codexModels[@"gpt-a"], 200, 100, 0, 30, 2)) {
            NSLog(@"Codex 续读应保持模型上下文: %@", codexModels);
            return EXIT_FAILURE;
        }
        NSArray *codexDaily = modelUsage(@"codex")[@"daily"];
        // 区间是 [前天, 昨天, 今天] 三天，数据在昨天。
        if (codexDaily.count != 3 || [codexDaily[1][@"models"] count] != 2 ||
            [codexDaily.lastObject[@"models"] count] != 0) {
            NSLog(@"Codex 日序列应每天一项、没数据的天为空: %@", codexDaily);
            return EXIT_FAILURE;
        }
        puts("Codex 按模型归属、切模型与续读保持模型上下文测试通过");

        // 相差 16 小时会让旧实现中“零点 + 12 小时”跨日。独立账号复现旧归档，
        // 再补齐前一天的真实会话，两个自然日即使数字相同也必须分别统计。
        NSString *zoneHome = [modelRoot stringByAppendingPathComponent:@"zone-example"];
        NSString *zoneSessions = [zoneHome stringByAppendingPathComponent:@"sessions"];
        NSString *zoneDir = [zoneSessions stringByAppendingPathComponent:
            [dayFormatter stringFromDate:yesterdayNoon]];
        [NSFileManager.defaultManager createDirectoryAtPath:zoneDir
            withIntermediateDirectories:YES attributes:nil error:nil];
        void (^writeZoneLog)(NSDate *) = ^(NSDate *date) {
            NSTimeInterval t = date.timeIntervalSince1970;
            NSMutableData *log = [NSMutableData data];
            [log appendData:turnContext(t, @"gpt-zone")];
            [log appendData:TokenEvent(t + 1, 100, 40, 10, NO, 0, 0, 1)];
            [log appendData:TokenEvent(t + 2, 300, 100, 30, NO, 0, 0, 1)];
            NSString *file = [NSString stringWithFormat:@"rollout-%.0f.jsonl", t];
            assert([log writeToFile:[zoneDir stringByAppendingPathComponent:file] atomically:YES]);
        };
        writeZoneLog(yesterdayNoon);
        NSDictionary *(^zoneUsage)(void) = ^{
            NSCalendar *local = NSCalendar.currentCalendar;
            NSDate *end = [local dateByAddingUnit:NSCalendarUnitDay value:2
                toDate:[local startOfDayForDate:NSDate.date] options:0];
            NSDate *start = [local dateByAddingUnit:NSCalendarUnitDay value:-7 toDate:end options:0];
            return CCPetsModelUsageAtHome(@"codex", zoneHome, start.timeIntervalSince1970,
                end.timeIntervalSince1970)[@"models"];
        };
        assert(countsMatch(zoneUsage()[@"gpt-zone"], 200, 100, 0, 30, 2));
        NSString *zoneArchive = TokenSummaryCachePath(@"codex-model-days", zoneSessions);
        NSDictionary *dayModels = [LoadTokenSummaryCache(zoneArchive)[@"days"] allValues].firstObject;
        NSDateFormatter *label = [NSDateFormatter new];
        label.dateFormat = @"yyyy-MM-dd";
        NSDate *priorNoon = [calendar dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:yesterdayNoon options:0];
        SaveTokenSummaryCache(@{@"schema": @{@"version": @3}, @"days": @{
            [label stringFromDate:priorNoon]: dayModels, [label stringFromDate:yesterdayNoon]: dayModels}},
            zoneArchive);
        assert(countsMatch(zoneUsage()[@"gpt-zone"], 200, 100, 0, 30, 2));
        NSTimeZone *zone = NSTimeZone.defaultTimeZone;
        NSInteger offset = [zone secondsFromGMTForDate:yesterdayNoon];
        NSTimeZone.defaultTimeZone = [NSTimeZone timeZoneForSecondsFromGMT:
            offset + (offset >= 0 ? -16 : 16) * 3600];
        assert(countsMatch(zoneUsage()[@"gpt-zone"], 200, 100, 0, 30, 2));
        NSTimeZone.defaultTimeZone = zone;
        assert(countsMatch(zoneUsage()[@"gpt-zone"], 200, 100, 0, 30, 2));
        writeZoneLog(priorNoon);
        assert(countsMatch(zoneUsage()[@"gpt-zone"], 400, 200, 0, 60, 4));
        puts("Codex 跨时区日期稳定、旧归档去重与相邻两天同量测试通过");

        // 源头被清理后，已经过去的日子靠归档保留。
        [NSFileManager.defaultManager removeItemAtPath:modelSession error:nil];
        codexModels = modelUsage(@"codex")[@"models"];
        if (!countsMatch(codexModels[@"gpt-b"], 250, 50, 0, 50, 2) ||
            !countsMatch(codexModels[@"gpt-a"], 200, 100, 0, 30, 2)) {
            NSLog(@"会话文件被清理后，过去的日子应从归档读出: %@", codexModels);
            return EXIT_FAILURE;
        }
        puts("按模型用量的按日归档测试通过");

        // 旧版本缓存（没有 v 字段、也没有按模型的日桶）不能当新的用：它声称自己已经读完整个
        // 文件，照单全收就会得到空结果。版本对不上必须整篇重读。
        NSString *legacySession = [modelDirectory stringByAppendingPathComponent:@"rollout-legacy.jsonl"];
        NSMutableData *legacyLog = [NSMutableData data];
        [legacyLog appendData:turnContext(noon + 10, @"gpt-legacy")];
        [legacyLog appendData:TokenEvent(noon + 11, 70, 20, 5, NO, 0, 0, 1)];
        [legacyLog writeToFile:legacySession atomically:YES];
        unsigned long long legacySize = [[NSFileManager.defaultManager attributesOfItemAtPath:legacySession
            error:nil][NSFileSize] unsignedLongLongValue];
        NSString *codexCachePath = TokenSummaryCachePath(@"codex-models",
            [modelCodexHome stringByAppendingPathComponent:@"sessions"]);
        NSMutableDictionary *staleCache = [NSMutableDictionary dictionaryWithContentsOfFile:codexCachePath]
            ?: [NSMutableDictionary dictionary];
        NSDictionary *emptyTotals = @{@"input_tokens": @0, @"cached_input_tokens": @0,
            @"cache_write_input_tokens": @0, @"output_tokens": @0, @"reasoning_output_tokens": @0,
            @"total_tokens": @0};
        staleCache[legacySession] = @{@"size": @(legacySize), @"offset": @(legacySize),
            @"start": @(noon), @"end": @(noon + 11), @"segments": @[emptyTotals], @"total": emptyTotals,
            @"requestTimestamps": @[], @"days": @{}};
        [[NSPropertyListSerialization dataWithPropertyList:staleCache
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:codexCachePath
            atomically:YES];
        codexModels = modelUsage(@"codex")[@"models"];
        if (!countsMatch(codexModels[@"gpt-legacy"], 50, 20, 0, 5, 1)) {
            NSLog(@"旧版本的会话摘要缓存应整篇重读: %@", codexModels);
            return EXIT_FAILURE;
        }
        puts("Codex 旧缓存迁移（整篇重读）测试通过");

        // 换时区：归档和会话摘要里的日子都是按旧时区存的，新时区下照样要读得到。
        // gpt-a / gpt-b 的会话已经删了，只剩归档；gpt-legacy 还在，走摘要缓存里的旧日桶。
        NSTimeZone *originalZone = NSTimeZone.defaultTimeZone;
        NSInteger shiftedOffset = MIN(originalZone.secondsFromGMT + 3 * 3600, 14 * 3600);
        NSTimeZone.defaultTimeZone = [NSTimeZone timeZoneForSecondsFromGMT:shiftedOffset];
        NSDate *shiftedTomorrow = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay value:1
            toDate:[NSCalendar.currentCalendar startOfDayForDate:NSDate.date] options:0];
        NSDate *shiftedStart = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay value:-3
            toDate:shiftedTomorrow options:0];
        codexModels = CCPetsModelUsage(@"codex", shiftedStart.timeIntervalSince1970,
            shiftedTomorrow.timeIntervalSince1970)[@"models"];
        NSTimeZone.defaultTimeZone = originalZone;
        if (!countsMatch(codexModels[@"gpt-a"], 200, 100, 0, 30, 2) ||
            !countsMatch(codexModels[@"gpt-b"], 250, 50, 0, 50, 2) ||
            !countsMatch(codexModels[@"gpt-legacy"], 50, 20, 0, 5, 1)) {
            NSLog(@"换时区后，归档和会话摘要里的日子都应读得到: %@", codexModels);
            return EXIT_FAILURE;
        }
        puts("按模型用量换时区后归档仍可读测试通过");

        // 版本 1 的归档键是日零点的时间戳，升级后要换成日期接着用，不能整份丢掉。
        // 旧 Codex input 包含缓存写入：4 = 普通输入 1 + 缓存写入 3；迁移后 input 应为 1。
        NSString *codexArchivePath = TokenSummaryCachePath(@"codex-model-days",
            [modelCodexHome stringByAppendingPathComponent:@"sessions"]);
        NSDictionary *oldArchive = @{@"schema": @{@"version": @1}, @"days": @{
            [NSString stringWithFormat:@"%.0f", rangeStartTime()]: @{@"gpt-old": @{@"input": @4,
                @"cacheRead": @2, @"cacheWrite": @3, @"output": @4, @"reasoning": @0, @"requests": @1}}}};
        [[NSPropertyListSerialization dataWithPropertyList:oldArchive
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:codexArchivePath
            atomically:YES];
        codexModels = modelUsage(@"codex")[@"models"];
        if (!countsMatch(codexModels[@"gpt-old"], 1, 2, 3, 4, 1)) {
            NSLog(@"版本 1 的归档应迁移日期键并扣除输入中的缓存写入: %@", codexModels);
            return EXIT_FAILURE;
        }
        puts("按模型归档版本迁移测试通过");

        // Claude：每行 message.model；占位模型 <synthetic> 不计；跨文件、同请求多行去重照旧。
        NSData *(^modelLine)(NSTimeInterval, NSString *, NSString *, NSString *, unsigned long long,
            unsigned long long, unsigned long long, unsigned long long) =
            ^(NSTimeInterval at, NSString *model, NSString *identifier, NSString *request,
              unsigned long long in, unsigned long long out, unsigned long long read,
              unsigned long long write) {
            NSMutableDictionary *message = [@{@"id": identifier, @"usage": @{
                @"input_tokens": @(in), @"output_tokens": @(out),
                @"cache_read_input_tokens": @(read), @"cache_creation_input_tokens": @(write)}} mutableCopy];
            if (model) message[@"model"] = model;
            return EventLine(@{@"type": @"assistant", @"timestamp": Timestamp(at),
                @"requestId": request, @"message": message});
        };
        NSString *modelProject = [modelClaudeHome stringByAppendingPathComponent:@"projects/-Users-m"];
        [NSFileManager.defaultManager createDirectoryAtPath:modelProject
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableData *claudeLog = [NSMutableData data];
        [claudeLog appendData:modelLine(noon, @"claude-a", @"c1", @"r1", 1, 2, 3, 4)];
        [claudeLog appendData:modelLine(noon, @"claude-a", @"c1", @"r1", 1, 5, 3, 4)];   // 同一请求，output 递增
        [claudeLog appendData:modelLine(noon + 1, @"claude-b", @"c2", @"r2", 10, 20, 30, 40)];
        [claudeLog appendData:modelLine(noon + 2, @"<synthetic>", @"c3", @"r3", 99, 99, 99, 99)];
        NSString *claudeSession = [modelProject stringByAppendingPathComponent:@"m.jsonl"];
        [claudeLog writeToFile:claudeSession atomically:YES];
        // fork：把旧行原样复制进新文件，不能重复计入。
        [modelLine(noon, @"claude-a", @"c1", @"r1", 1, 5, 3, 4)
            writeToFile:[modelProject stringByAppendingPathComponent:@"fork.jsonl"] atomically:YES];
        NSDictionary *claudeModels = modelUsage(@"claude")[@"models"];
        if (claudeModels.count != 2 || claudeModels[@"<synthetic>"] ||
            !countsMatch(claudeModels[@"claude-a"], 1, 3, 4, 5, 1) ||
            !countsMatch(claudeModels[@"claude-b"], 10, 30, 40, 20, 1)) {
            NSLog(@"Claude 按模型归属不正确: %@", claudeModels);
            return EXIT_FAILURE;
        }
        puts("Claude Code 按模型归属、去重与占位模型过滤测试通过");

        // 旧缓存的记录块是旧步长（没有 model 字段）存的，不能按新步长去读。
        NSString *legacyClaude = [modelProject stringByAppendingPathComponent:@"legacy.jsonl"];
        [modelLine(noon + 20, @"claude-legacy", @"c9", @"r9", 7, 8, 9, 10)
            writeToFile:legacyClaude atomically:YES];
        unsigned long long legacyClaudeSize = [[NSFileManager.defaultManager
            attributesOfItemAtPath:legacyClaude error:nil][NSFileSize] unsignedLongLongValue];
        NSString *claudeCachePath = TokenSummaryCachePath(@"claude-models",
            [modelClaudeHome stringByAppendingPathComponent:@"projects"]);
        NSMutableDictionary *staleClaude = [NSMutableDictionary dictionaryWithContentsOfFile:claudeCachePath]
            ?: [NSMutableDictionary dictionary];
        staleClaude[legacyClaude] = @{@"offset": @(legacyClaudeSize),
            @"records": [NSMutableData dataWithLength:48]};
        [[NSPropertyListSerialization dataWithPropertyList:staleClaude
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:claudeCachePath
            atomically:YES];
        claudeModels = modelUsage(@"claude")[@"models"];
        if (!countsMatch(claudeModels[@"claude-legacy"], 7, 9, 10, 8, 1)) {
            NSLog(@"Claude 旧版本的记录缓存应整篇重读: %@", claudeModels);
            return EXIT_FAILURE;
        }
        puts("Claude Code 旧缓存迁移（整篇重读）测试通过");

        // 悬停面板那套统计不受影响：模型字段只是多带的，口径没变。
        setenv("CC_PETS_CLAUDE_CONFIG_DIR", modelClaudeHome.fileSystemRepresentation, 1);
        NSDictionary *panelTotals = LatestClaudeUsage()[@"tokenUsage"][@"week"];
        // claude-a 1+5+3+4 + claude-b 100 + claude-legacy 34，<synthetic> 不计。
        if ([panelTotals[@"total_tokens"] unsignedLongLongValue] != 13 + 100 + 34) {
            NSLog(@"面板口径的 Claude 总量不对: %@", panelTotals);
            return EXIT_FAILURE;
        }
        puts("按模型改造后面板口径不变测试通过");

        // 归档里同一份用量换了模型名：先归档时请求还没认出模型（unknown），后来别的文件里出现了
        // 带 model 的同一请求。源头没被清，整天换成重算结果，unknown 不能和新名字各留一份。
        [modelLine(noon + 30, nil, @"c10", @"r10", 2, 3, 4, 5)
            writeToFile:[modelProject stringByAppendingPathComponent:@"rename.jsonl"] atomically:YES];
        claudeModels = modelUsage(@"claude")[@"models"];
        if (!countsMatch(claudeModels[@"unknown"], 2, 4, 5, 3, 1)) {
            NSLog(@"没有 model 的请求应先记在 unknown 名下: %@", claudeModels);
            return EXIT_FAILURE;
        }
        [modelLine(noon + 30, @"claude-c", @"c10", @"r10", 2, 3, 4, 5)
            writeToFile:[modelProject stringByAppendingPathComponent:@"rename-fork.jsonl"] atomically:YES];
        claudeModels = modelUsage(@"claude")[@"models"];
        if (claudeModels[@"unknown"] || !countsMatch(claudeModels[@"claude-c"], 2, 4, 5, 3, 1)) {
            NSLog(@"改名后的用量不应在归档里重复计入: %@", claudeModels);
            return EXIT_FAILURE;
        }
        puts("按模型归档改名不重复计数测试通过");

        // 旧版逐行统计仅有 requestRef 的流式快照，日归档会保留这个偏大的值。
        NSData *(^refLine)(NSString *, NSString *, NSString *, int) =
            ^(NSString *uuid, NSString *request, NSString *ref, int output) {
            NSMutableDictionary *line = [@{@"type": @"assistant", @"timestamp": Timestamp(noon),
                @"uuid": uuid, @"requestRef": ref, @"message": @{@"id": @"shared", @"model": @"ref",
                    @"usage": @{@"input_tokens": @10, @"output_tokens": @(output)}}} mutableCopy];
            if (request) line[@"requestId"] = request;
            return EventLine(line);
        };
        NSString *refPath = [modelProject stringByAppendingPathComponent:@"ref.jsonl"];
        NSMutableData *refLog = [NSMutableData data];
        [refLog appendData:refLine(@"u1", nil, @"ref1", 2)];
        [refLog appendData:refLine(@"u2", nil, @"ref1", 5)];
        [refLog appendData:refLine(@"u3", nil, @"ref2", 3)];
        [refLog appendData:refLine(@"u4", @"req", @"ref3", 4)];
        [refLog appendData:refLine(@"u5", @"req", @"ref4", 6)];
        [refLog writeToFile:refPath atomically:YES];
        [refLine(@"u2", nil, @"ref1", 5) writeToFile:
            [modelProject stringByAppendingPathComponent:@"ref-fork.jsonl"] atomically:YES];
        NSString *refArchivePath = TokenSummaryCachePath(@"claude-model-days",
            [modelClaudeHome stringByAppendingPathComponent:@"projects"]);
        NSMutableDictionary *refArchive = LoadTokenSummaryCache(refArchivePath);
        NSString *dayKey = [refArchive[@"days"] allKeys].firstObject;
        NSMutableDictionary *stored = [refArchive[@"days"][dayKey] mutableCopy];
        stored[@"ref"] = @{@"input": @40, @"output": @16, @"cacheRead": @0, @"cacheWrite": @0,
            @"reasoning": @0, @"background": @0, @"requests": @4};
        stored[@"archived-only"] = @{@"input": @99, @"requests": @1};
        refArchive[@"days"] = @{dayKey: stored};
        SaveTokenSummaryCache(refArchive, refArchivePath);
        staleClaude = LoadTokenSummaryCache(claudeCachePath);
        staleClaude[refPath] = @{@"offset": @(refLog.length), @"v": @2, @"records": [NSData data]};
        SaveTokenSummaryCache(staleClaude, claudeCachePath);
        for (int pass = 0; pass < 2; pass++) {
            NSDictionary *models = modelUsage(@"claude")[@"models"];
            assert(countsMatch(models[@"ref"], 30, 0, 0, 14, 3));
            assert(countsMatch(models[@"archived-only"], 99, 0, 0, 0, 1));
        }
        assert(countsMatch(LoadTokenSummaryCache(refArchivePath)[@"days"][dayKey][@"ref"],
            30, 0, 0, 14, 3));
        NSDictionary *refWeek = LatestClaudeUsage()[@"tokenUsage"][@"week"];
        assert([refWeek[@"total_tokens"] unsignedLongLongValue] == 13 + 100 + 34 + 14 + 44);
        puts("Claude Code requestRef 去重、requestId 优先、旧缓存及日归档修正测试通过");
    }
    return EXIT_SUCCESS;
}
