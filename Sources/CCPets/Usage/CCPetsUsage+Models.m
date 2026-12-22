#import "CCPetsUsage+Internal.h"
#import "CCPetsPaths.h"
#import "CCPetsProfiles.h"
#import <sys/stat.h>
#import <errno.h>

#pragma mark - 按模型的用量

// 面向 UI 的统一口径：四个明细栏互不重叠，另加缺少明细的后台用量得到总 Token。
//   input      非缓存输入
//   cacheRead  缓存命中读
//   cacheWrite 缓存写入
//   output     输出
//   reasoning  输出里的推理 token（Codex 才有，是 output 的子集，不另外加）
//   requests   请求数
//   background 后台请求的总 Token（无输入/输出明细，不参与命中率）
// 两家原始口径不同：Claude 的 input_tokens 不含缓存；Codex 的缓存读取和写入都是
// input_tokens 的子集（input + output = total），拆成四栏时必须把两者都从输入中扣除。
static NSDictionary *ModelCountsMake(unsigned long long input, unsigned long long cacheRead,
    unsigned long long cacheWrite, unsigned long long output, unsigned long long reasoning,
    unsigned long long requests) {
    return @{@"input": @(input), @"cacheRead": @(cacheRead), @"cacheWrite": @(cacheWrite),
             @"output": @(output), @"reasoning": @(reasoning), @"requests": @(requests)};
}

static NSArray<NSString *> *ModelCountKeys(void) {
    return @[@"input", @"cacheRead", @"cacheWrite", @"output", @"reasoning", @"requests", @"background"];
}

static void AddModelCounts(NSMutableDictionary *target, NSDictionary *counts) {
    for (NSString *key in ModelCountKeys()) {
        target[key] = @([target[key] unsignedLongLongValue] + [counts[key] unsignedLongLongValue]);
    }
}

unsigned long long CCPetsTotalTokens(NSDictionary *counts) {
    return [counts[@"input"] unsignedLongLongValue] + [counts[@"cacheRead"] unsignedLongLongValue] +
        [counts[@"cacheWrite"] unsignedLongLongValue] + [counts[@"output"] unsignedLongLongValue] +
        [counts[@"background"] unsignedLongLongValue];
}

static NSDictionary *ModelCountsFromCodexBucket(NSDictionary *bucket) {
    unsigned long long input = [bucket[@"input_tokens"] unsignedLongLongValue];
    unsigned long long cached = [bucket[@"cached_input_tokens"] unsignedLongLongValue];
    unsigned long long written = [bucket[@"cache_write_input_tokens"] unsignedLongLongValue];
    unsigned long long uncached = input >= cached ? input - cached : 0;
    return ModelCountsMake(uncached >= written ? uncached - written : 0, cached, written,
        [bucket[@"output_tokens"] unsignedLongLongValue],
        [bucket[@"reasoning_output_tokens"] unsignedLongLongValue],
        [bucket[@"request_count"] unsignedLongLongValue]);
}

// [start, end) 里每个自然日的零点。
static NSArray<NSNumber *> *ModelUsageDayStarts(NSTimeInterval start, NSTimeInterval end) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableArray<NSNumber *> *days = [NSMutableArray array];
    NSDate *cursor = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:start]];
    while (cursor.timeIntervalSince1970 < end) {
        if (cursor.timeIntervalSince1970 >= start) [days addObject:@(cursor.timeIntervalSince1970)];
        NSDate *next = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:cursor options:0];
        if (!next) break;
        cursor = next;
    }
    return days;
}

// 按模型用量里"某一天"的键：当前时区下的日期 yyyy-MM-dd，不用零点时间戳。零点时间戳跟着
// 时区走，换了时区后同一天的键就变了——会话摘要缓存里的日桶和归档都是按当时的时区存的，
// 新时区下拿新零点去取会全部落空。先加 12 小时再取日期：旧时区的零点在偏差 ±12 小时以内的
// 新时区里仍然落在同一天，夏令时那一小时也一样。
static NSString *DayLabel(NSTimeInterval dayStart) {
    NSDateComponents *components = [NSCalendar.currentCalendar
        components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay
        fromDate:[NSDate dateWithTimeIntervalSince1970:dayStart + 43200]];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)components.year,
        (long)components.month, (long)components.day];
}

// 日 -> 模型 -> 用量（统一口径），日是 DayLabel。Codex 直接取会话摘要里按模型分好的日桶；
// 摘要以解析时的零点为键。两地相差超过 12 小时时，加半天仍可能跨日，
// 所以首次聚合就记住每个零点对应的日期，切换时区后不再重新解释同一批记录。
static NSDictionary<NSString *, NSDictionary *> *CodexModelDays(NSTimeInterval start,
    NSTimeInterval end, NSMutableDictionary *cache, NSURL *sessionsURL, BOOL *incomplete) {
    NSDictionary *labels = [cache[@"~dayLabels"] isKindOfClass:NSDictionary.class] ? cache[@"~dayLabels"] : nil;
    NSMutableDictionary *liveLabels = [NSMutableDictionary dictionary];
    NSArray<NSURL *> *urls = RecentCodexSessionURLs(sessionsURL, start);
    NSString *startLabel = DayLabel(start);
    NSString *endLabel = DayLabel(end);
    NSMutableDictionary<NSString *, NSMutableDictionary *> *result = [NSMutableDictionary dictionary];
    for (NSURL *url in urls) {
        BOOL failed = YES;
        NSDictionary *summary = ReadCodexSessionSummary(url, cache, YES, &failed);
        if (failed) *incomplete = YES;
        NSDictionary *modelDays = [summary[@"modelDays"] isKindOfClass:NSDictionary.class]
            ? summary[@"modelDays"] : nil;
        for (NSString *dayKey in modelDays) {
            NSString *label = [labels[dayKey] isKindOfClass:NSString.class] ? labels[dayKey] : nil;
            if (!label) label = DayLabel(dayKey.doubleValue);
            liveLabels[dayKey] = label;
            // yyyy-MM-dd 按字典序就是按时间序。
            if ([label compare:startLabel] == NSOrderedAscending ||
                [label compare:endLabel] != NSOrderedAscending) continue;
            NSMutableDictionary *perModel = result[label];
            if (!perModel) {
                perModel = [NSMutableDictionary dictionary];
                result[label] = perModel;
            }
            for (NSString *model in modelDays[dayKey]) {
                NSMutableDictionary *counts = perModel[model];
                if (!counts) {
                    counts = [NSMutableDictionary dictionary];
                    perModel[model] = counts;
                }
                AddModelCounts(counts, ModelCountsFromCodexBucket(modelDays[dayKey][model]));
            }
        }
    }
    // 窗口之外的会话缓存没人再读，顺手清掉。
    PruneTokenCache(cache, urls);
    cache[@"~dayLabels"] = liveLabels;
    return result;
}

// Claude：先按请求去重（跨文件、同请求多行取逐字段最大值），再按"日 × 模型"落桶，日是 DayLabel。
static NSDictionary *ClaudeDaysFromRecords(NSArray<NSData *> *recordSets, NSArray<NSString *> *names,
    NSTimeInterval start, NSTimeInterval end) {
    NSData *merged = ClaudeMergedRecords(recordSets, start, end);
    const ClaudeTokenRecord *records = merged.bytes;
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *result = [NSMutableDictionary dictionary];
    NSTimeInterval bucketStart = 0, bucketEnd = 0, bucketLabelStart = 0;
    NSString *bucketLabel = nil;
    for (NSUInteger index = 0; index < merged.length / sizeof(ClaudeTokenRecord); index++) {
        const ClaudeTokenRecord *record = &records[index];
        // 合并后的记录不是按时间排的，日边界缓存只在恰好命中时有用，不命中就重算。
        if (record->timestamp < bucketStart || record->timestamp >= bucketEnd) {
            NSDate *dayStart = [calendar startOfDayForDate:
                [NSDate dateWithTimeIntervalSince1970:record->timestamp]];
            NSDate *next = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:dayStart options:0];
            bucketStart = dayStart.timeIntervalSince1970;
            bucketEnd = (next ?: [dayStart dateByAddingTimeInterval:86400]).timeIntervalSince1970;
        }
        if (!bucketLabel || bucketLabelStart != bucketStart) {
            bucketLabel = DayLabel(bucketStart);
            bucketLabelStart = bucketStart;
        }
        NSMutableDictionary *perModel = result[bucketLabel];
        if (!perModel) {
            perModel = [NSMutableDictionary dictionary];
            result[bucketLabel] = perModel;
        }
        NSString *model = record->model < names.count ? names[record->model] : @"unknown";
        NSMutableDictionary *counts = perModel[model];
        if (!counts) {
            counts = [NSMutableDictionary dictionary];
            perModel[model] = counts;
        }
        AddModelCounts(counts, ModelCountsMake(record->input, record->cacheRead, record->cacheWrite,
            record->output, 0, 1));
    }
    return result;
}

static NSDictionary<NSString *, NSDictionary *> *ClaudeModelDays(NSTimeInterval start,
    NSTimeInterval end, NSMutableDictionary *cache, NSURL *projectsURL, BOOL *incomplete,
    NSDictionary *storedDays, NSMutableDictionary *legacyDays) {
    NSArray<NSURL *> *urls = RecentClaudeTranscriptURLs(projectsURL, start);
    NSMutableArray<NSData *> *recordSets = [NSMutableArray arrayWithCapacity:urls.count];
    NSMutableSet<NSString *> *livePaths = [NSMutableSet setWithCapacity:urls.count];
    for (NSURL *url in urls) @autoreleasepool {
        [livePaths addObject:url.path];
        NSData *records = ClaudeRecordsForFile(url, cache, incomplete);
        if (records.length > 0) [recordSets addObject:records];
    }
    PruneClaudeRecordCache(cache, livePaths);
    NSArray<NSString *> *names = ClaudeModelNames(cache);
    NSDictionary *fresh = ClaudeDaysFromRecords(recordSets, names, start, end);
    if (*incomplete) return fresh;
    // 归档默认保留较大值。仅让能完整复现旧统计的模型采用修正后的小值。
    for (NSString *day in fresh) {
        NSDictionary *stored = storedDays[day];
        if (![stored isKindOfClass:NSDictionary.class]) continue;
        for (NSString *model in fresh[day]) {
            if (CCPetsTotalTokens(stored[model]) <= CCPetsTotalTokens(fresh[day][model])) continue;
            NSArray *legacy = ClaudeLegacyRecordSets(recordSets);
            if (legacy) [legacyDays addEntriesFromDictionary:ClaudeDaysFromRecords(legacy, names, start, end)];
            return fresh;
        }
    }
    return fresh;
}

static unsigned long long AntigravityCount(id value) {
    return [value isKindOfClass:NSNumber.class] && [value doubleValue] >= 0
        ? [value unsignedLongLongValue] : 0;
}

static NSString *AntigravityBaseModelName(NSString *model) {
    NSRange separator = [model rangeOfString:@"-" options:NSBackwardsSearch];
    if (separator.location == NSNotFound || separator.location == 0) return model;
    NSString *suffix = [model substringFromIndex:NSMaxRange(separator)];
    return [@[@"low", @"medium", @"high", @"xhigh", @"max"] containsObject:suffix]
        ? [model substringToIndex:separator.location] : model;
}

static NSDictionary *AntigravityUsageByBaseModel(NSDictionary *models) {
    NSMutableDictionary<NSString *, NSMutableDictionary *> *grouped = [NSMutableDictionary dictionary];
    for (NSString *model in models) {
        NSString *baseModel = AntigravityBaseModelName(model);
        NSMutableDictionary *counts = grouped[baseModel] ?: (grouped[baseModel] = [NSMutableDictionary dictionary]);
        AddModelCounts(counts, models[model]);
    }
    return grouped;
}

static BOOL IsGeminiModel(NSString *model) {
    return [model localizedCaseInsensitiveContainsString:@"gemini"];
}

// 整天沿用日归档。窗口起点落在一天中间时，用逐请求记录切分当天。
typedef struct {
    NSTimeInterval timestamp;
    unsigned long long tokens;
} GeminiTokenSample;

// 每个转录内，同一 step_index 以最后一条有效的 MODEL/DONE 为准。
// 只缓存定长用量记录和模型名，不保存提示词、工具输出或未写完的日志。
typedef struct {
    uint64_t step, modelIndex;
    NSTimeInterval timestamp;
    uint64_t input, cacheRead, cacheWrite, output, reasoning;
} AntigravityRequest;

static BOOL ParseAntigravityRequest(NSData *line, NSMutableArray<NSString *> *models,
    AntigravityRequest *request) {
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ marker = [@"\"MODEL\"" dataUsingEncoding:NSUTF8StringEncoding]; });
    if ([line rangeOfData:marker options:0 range:NSMakeRange(0, line.length)].location == NSNotFound) return NO;
    NSDictionary *record = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![record isKindOfClass:NSDictionary.class] || ![record[@"source"] isEqual:@"MODEL"] ||
        ![record[@"status"] isEqual:@"DONE"]) return NO;
    if (![record[@"input_tokens"] isKindOfClass:NSNumber.class] &&
        ![record[@"cache_read_tokens"] isKindOfClass:NSNumber.class] &&
        ![record[@"cache_write_tokens"] isKindOfClass:NSNumber.class] &&
        ![record[@"output_tokens"] isKindOfClass:NSNumber.class]) return NO;
    NSNumber *step = record[@"step_index"];
    NSString *model = record[@"model"];
    NSDate *date = ISO8601Timestamp(record[@"created_at"]);
    if (![step isKindOfClass:NSNumber.class] || !date ||
        ![model isKindOfClass:NSString.class] || IsPseudoModelName(model)) return NO;
    NSUInteger index = [models indexOfObject:model];
    if (index == NSNotFound) {
        index = models.count;
        [models addObject:model];
    }
    uint64_t output = AntigravityCount(record[@"output_tokens"]);
    *request = (AntigravityRequest){step.unsignedLongLongValue, index, date.timeIntervalSince1970,
        AntigravityCount(record[@"input_tokens"]), AntigravityCount(record[@"cache_read_tokens"]),
        AntigravityCount(record[@"cache_write_tokens"]), output,
        MIN(output, AntigravityCount(record[@"thinking_tokens"]))};
    return YES;
}

static NSDictionary *AntigravityTranscriptDays(NSData *records, NSArray<NSString *> *names,
    NSMutableDictionary *geminiSamplesByDay) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableDictionary *days = [NSMutableDictionary dictionary];
    const AntigravityRequest *items = records.bytes;
    NSString *day = nil;
    NSTimeInterval dayStart = 0, dayEnd = 0;
    for (NSUInteger i = 0; i < records.length / sizeof(*items); i++) @autoreleasepool {
        const AntigravityRequest *r = &items[i];
        if (r->modelIndex >= names.count || !isfinite(r->timestamp)) return nil;
        if (!day || r->timestamp < dayStart || r->timestamp >= dayEnd) {
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:r->timestamp];
            NSDate *start = [calendar startOfDayForDate:date];
            dayStart = start.timeIntervalSince1970;
            dayEnd = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:start options:0].timeIntervalSince1970;
            day = DayLabel(dayStart);
        }
        NSString *model = names[r->modelIndex];
        NSDictionary *usage = ModelCountsMake(r->input, r->cacheRead, r->cacheWrite, r->output, r->reasoning, 1);
        if (IsGeminiModel(model)) {
            NSMutableData *samples = geminiSamplesByDay[day];
            if (!samples) geminiSamplesByDay[day] = samples = [NSMutableData data];
            GeminiTokenSample sample = {r->timestamp, CCPetsTotalTokens(usage)};
            [samples appendBytes:&sample length:sizeof(sample)];
        }
        NSMutableDictionary *models = days[day] ?: (days[day] = [NSMutableDictionary dictionary]);
        NSMutableDictionary *counts = models[model] ?: (models[model] = [NSMutableDictionary dictionary]);
        AddModelCounts(counts, usage);
    }
    return days;
}

static BOOL ValidAntigravityTotals(NSDictionary *entry) {
    NSDictionary *days = entry[@"days"];
    NSDictionary *samples = entry[@"geminiSamplesByDay"];
    if (![days isKindOfClass:NSDictionary.class] || ![samples isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *day in days) {
        NSDictionary *models = days[day];
        if (![models isKindOfClass:NSDictionary.class]) return NO;
        for (NSString *name in models) {
            NSDictionary *counts = models[name];
            if (![counts isKindOfClass:NSDictionary.class]) return NO;
            for (NSString *key in counts) if (![counts[key] isKindOfClass:NSNumber.class]) return NO;
        }
    }
    for (NSData *data in samples.allValues) {
        if (![data isKindOfClass:NSData.class] || data.length % sizeof(GeminiTokenSample)) return NO;
    }
    return YES;
}

static BOOL ValidAntigravityIndex(NSDictionary *entry) {
    NSData *records = entry[@"records"];
    if (![entry[@"v"] isEqual:@1] || ![records isKindOfClass:NSData.class] ||
        records.length % sizeof(AntigravityRequest) ||
        ![entry[@"models"] isKindOfClass:NSArray.class] ||
        ![entry[@"size"] isKindOfClass:NSNumber.class] ||
        ![entry[@"offset"] isKindOfClass:NSNumber.class] ||
        [entry[@"offset"] unsignedLongLongValue] > [entry[@"size"] unsignedLongLongValue] ||
        ![entry[@"anchor"] isKindOfClass:NSData.class] || !ValidAntigravityTotals(entry)) return NO;
    for (id name in entry[@"models"]) if (![name isKindOfClass:NSString.class]) return NO;
    return [entry[@"digest"] isEqual:UsageRecordDigest(records)];
}

// 先在私有副本上合并追加内容。短读、轮转或原地改写时放弃本轮，保留旧结果供下次重试。
static NSDictionary *ReadAntigravityTranscript(NSURL *url, const struct stat *info,
    NSString *timeZone, NSDictionary *entry) {
    unsigned long long size = info->st_size;
    NSNumber *mtime = @(info->st_mtimespec.tv_sec * 1000000000LL + info->st_mtimespec.tv_nsec);
    BOOL resume = ValidAntigravityIndex(entry) && [entry[@"device"] isEqual:@(info->st_dev)] &&
        [entry[@"inode"] isEqual:@(info->st_ino)] && [entry[@"timeZone"] isEqual:timeZone];
    unsigned long long previousSize = resume ? [entry[@"size"] unsignedLongLongValue] : 0;
    if (resume && previousSize == size && [entry[@"mtime"] isEqual:mtime]) return entry;

    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if (!handle) return nil;
    int fd = handle.fileDescriptor;
    struct stat opened;
    if (fstat(fd, &opened) || opened.st_ino != info->st_ino || opened.st_dev != info->st_dev ||
        opened.st_size < info->st_size) {
        [handle closeFile];
        return nil;
    }
    resume = resume && previousSize < size &&
        [entry[@"anchor"] isEqual:UsageSessionAnchor(fd, previousSize)];
    unsigned long long offset = resume ? [entry[@"offset"] unsignedLongLongValue] : 0;
    NSData *anchor = UsageSessionAnchor(fd, info->st_size);
    if (!anchor || (offset && ![handle seekToOffset:offset error:nil])) {
        [handle closeFile];
        return nil;
    }
    NSMutableData *records = resume ? [entry[@"records"] mutableCopy] : [NSMutableData data];
    NSMutableArray *names = resume ? [entry[@"models"] mutableCopy] : [NSMutableArray array];
    // 很多追加只包含工具消息，出现有效用量时才构建 step 到下标的映射。
    __block NSMutableDictionary<NSNumber *, NSNumber *> *slots = nil;
    void (^consume)(NSData *) = ^(NSData *line) {
        AntigravityRequest request;
        if (!ParseAntigravityRequest(line, names, &request)) return;
        if (!slots) {
            const AntigravityRequest *items = records.bytes;
            slots = [NSMutableDictionary dictionaryWithCapacity:records.length / sizeof(*items)];
            for (NSUInteger i = 0; i < records.length / sizeof(*items); i++) {
                slots[@(items[i].step)] = @(i);
            }
        }
        NSNumber *key = @(request.step);
        NSNumber *slot = slots[key];
        if (slot) {
            NSUInteger index = slot.unsignedIntegerValue;
            [records replaceBytesInRange:NSMakeRange(index * sizeof(request), sizeof(request)) withBytes:&request];
        } else {
            slots[key] = @(records.length / sizeof(request));
            [records appendBytes:&request length:sizeof(request)];
        }
    };
    unsigned long long consumed = 0;
    NSData *tail = nil;
    BOOL complete = ReadUsageLinesWithTail(handle, size - offset, consume, &consumed, &tail);
    struct stat after;
    BOOL stable = complete && !lstat(url.fileSystemRepresentation, &after) && after.st_ino == info->st_ino &&
        after.st_dev == info->st_dev && after.st_size >= info->st_size &&
        (after.st_size > info->st_size || (after.st_mtimespec.tv_sec == info->st_mtimespec.tv_sec &&
            after.st_mtimespec.tv_nsec == info->st_mtimespec.tv_nsec)) &&
        [anchor isEqual:UsageSessionAnchor(fd, info->st_size)];
    [handle closeFile];
    if (!stable) return nil;

    // 兼容最后一行已是完整 JSON 但没有换行的转录。只将它纳入本轮展示，
    // 断点和索引均停在上一个换行，补写时重新判断这一行。
    NSData *committed = [records copy];
    NSArray *committedNames = [names copy];
    if (tail.length) consume(tail);
    BOOL reuseTotals = resume && !slots && offset == previousSize;
    NSMutableDictionary *samples = reuseTotals ? entry[@"geminiSamplesByDay"] : [NSMutableDictionary dictionary];
    NSDictionary *days = reuseTotals ? entry[@"days"] : AntigravityTranscriptDays(records, names, samples);
    if (!days) return nil;
    return @{@"v": @1, @"device": @(info->st_dev), @"inode": @(info->st_ino), @"mtime": mtime,
        @"size": @(size), @"offset": @(offset + consumed), @"anchor": anchor, @"timeZone": timeZone,
        @"records": committed, @"digest": UsageRecordDigest(committed), @"models": committedNames,
        @"days": days, @"geminiSamplesByDay": samples};
}

static NSDictionary *AntigravityModelDays(NSTimeInterval start, NSTimeInterval end,
    NSMutableDictionary *cache, NSURL *brainURL, NSDictionary *windowStarts, NSMutableDictionary *windowTokens,
    BOOL *incomplete, BOOL *cacheChanged) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSError *listingError = nil;
    NSArray<NSURL *> *sessions = [files contentsOfDirectoryAtURL:brainURL
        includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:&listingError];
    NSString *first = DayLabel(start), *last = DayLabel(end);
    NSString *timeZone = NSTimeZone.localTimeZone.name;
    NSMutableDictionary *partialDays = [NSMutableDictionary dictionary];
    for (NSString *key in windowStarts) {
        NSDate *boundary = [NSDate dateWithTimeIntervalSince1970:[windowStarts[key] doubleValue]];
        NSDate *midnight = [NSCalendar.currentCalendar startOfDayForDate:boundary];
        if (![boundary isEqualToDate:midnight]) partialDays[key] = DayLabel(midnight.timeIntervalSince1970);
    }
    NSMutableSet<NSString *> *live = [NSMutableSet set];
    if (!sessions && listingError.code != NSFileReadNoSuchFileError) {
        // 目录临时不可读时，只展示上次的统计，不清空索引或写入不完整的历史。
        *incomplete = YES;
        [live addObjectsFromArray:cache.allKeys];
    }
    NSMutableDictionary<NSString *, NSMutableDictionary *> *days = [NSMutableDictionary dictionary];
    for (NSURL *session in sessions) {
        @autoreleasepool {
            NSDictionary *sessionInfo = [session resourceValuesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey] error:nil];
            NSURL *url = [session URLByAppendingPathComponent:@".system_generated/logs/transcript.jsonl"];
            if (!sessionInfo) {
                *incomplete = YES;
                [live addObject:url.path];
                continue;
            }
            if (![sessionInfo[NSURLIsDirectoryKey] boolValue] || [sessionInfo[NSURLIsSymbolicLinkKey] boolValue]) continue;
            NSDictionary *entry = cache[url.path];
            struct stat info;
            BOOL found = lstat(url.fileSystemRepresentation, &info) == 0;
            if (!found && errno == ENOENT) continue;
            if (found && (!S_ISREG(info.st_mode) || info.st_mtimespec.tv_sec < start)) continue;
            [live addObject:url.path];
            NSDictionary *current = found ? ReadAntigravityTranscript(url, &info, timeZone, entry) : nil;
            if (!current) {
                *incomplete = YES;
            } else if (current != entry) {
                cache[url.path] = current;
                *cacheChanged = YES;
            }
        }
    }
    for (NSString *path in cache.allKeys) {
        @autoreleasepool {
            if (![live containsObject:path]) {
                if (!*incomplete) {
                    [cache removeObjectForKey:path];
                    *cacheChanged = YES;
                }
                continue;
            }
            NSDictionary *current = cache[path];
            if (*incomplete && !ValidAntigravityTotals(current)) continue;
            NSDictionary *transcriptDays = current[@"days"];
            NSDictionary *samplesByDay = current[@"geminiSamplesByDay"];
            for (NSString *key in partialDays) {
                NSData *data = samplesByDay[partialDays[key]];
                const GeminiTokenSample *samples = data.bytes;
                NSTimeInterval cutoff = [windowStarts[key] doubleValue];
                unsigned long long count = [windowTokens[key] unsignedLongLongValue];
                for (NSUInteger i = 0; i < data.length / sizeof(GeminiTokenSample); i++) {
                    if (samples[i].timestamp >= cutoff) count += samples[i].tokens;
                }
                windowTokens[key] = @(count);
            }
            for (NSString *day in transcriptDays) {
                if ([day compare:first] == NSOrderedAscending || [day compare:last] != NSOrderedAscending) continue;
                NSMutableDictionary *models = days[day] ?: (days[day] = [NSMutableDictionary dictionary]);
                for (NSString *model in transcriptDays[day]) {
                    NSMutableDictionary *counts = models[model] ?: (models[model] = [NSMutableDictionary dictionary]);
                    AddModelCounts(counts, transcriptDays[day][model]);
                }
            }
        }
    }
    return days;
}

// 历史按日留一份，因为源头会清：Claude Code 默认约 30 天后清理转录，那之后这些天只能靠这份。
// 每个已经过去的自然日，先比整天的 Token 总量：源头现在数出来的不比存下的少，说明源头没被清，
// 它就是一次完整的重算，整天换成它——同一份用量换了模型名（unknown 后来认出了模型）时，
// 旧名字跟着整天被替掉，不会和新名字各留一份。数出来的更少才说明源头被清了一部分，这时按模型
// 各取大的再合并：被清掉的模型靠归档补上，还在的照样取新值。今天还没结束，不进归档。
static unsigned long long ModelDayTokens(NSDictionary *models) {
    unsigned long long total = 0;
    for (NSString *model in models) total += CCPetsTotalTokens(models[model]);
    return total;
}

// 旧版跨时区可能把同一个日桶归档到相邻两天。只核对升级前的归档，且要求
// 一天有完整日志、另一天没有日志，两天的所有模型、分项和请求数都与重算值一致。
// 保留原归档，只标记展示时需跳过的日期。迟到的日志能让这一天重新参与统计。
static NSSet *CodexShiftedDays(NSMutableDictionary *archive, NSDictionary *fresh,
    NSArray<NSNumber *> *dayStarts, BOOL incomplete, BOOL *changed) {
    NSDictionary *stored = archive[@"days"];
    NSArray *saved = [archive[@"codexShiftedDays"] isKindOfClass:NSArray.class]
        ? archive[@"codexShiftedDays"] : nil;
    NSMutableSet *shifted = [NSMutableSet setWithArray:saved ?: @[]];
    if (incomplete) return shifted;
    if (!saved) {
        NSString *previous = nil;
        for (NSNumber *start in dayStarts) {
            NSString *day = DayLabel(start.doubleValue);
            if (previous && [stored[day] isEqual:stored[previous]] &&
                (!!fresh[day] != !!fresh[previous])) {
                NSDictionary *live = fresh[day] ?: fresh[previous];
                if ([live isEqual:stored[day]] && ModelDayTokens(live) > 0) {
                    unsigned long long requests = 0;
                    for (NSDictionary *counts in live.allValues)
                        requests += [counts[@"requests"] unsignedLongLongValue];
                    if (requests > 1) [shifted addObject:fresh[day] ? previous : day];
                }
            }
            previous = day;
        }
    }
    [shifted minusSet:[NSSet setWithArray:fresh.allKeys]];
    [shifted intersectSet:[NSSet setWithArray:stored.allKeys]];
    if (!saved || shifted.count != saved.count) {
        archive[@"codexShiftedDays"] = shifted.allObjects;
        *changed = YES;
    }
    return shifted;
}

static NSString *const ModelArchiveSchemaKey = @"schema";
// 2 起归档的键是 DayLabel（日期），1 是日零点的时间戳字符串。
// 3 起 Codex 的 input 不再包含 cacheWrite，四栏之和不再重复计算缓存写入。
static const NSInteger ModelArchiveSchemaVersion = 3;
// 用量页最长看 90 天（CCPetsUsagePage.m 的 UsageMaximumRangeDays），归档只需要覆盖这么多，
// 再留几天余量。读取只取请求区间里的日子，留得更久也没有路径能读到。两边要一起改。
static const NSInteger ModelArchiveRetentionDays = 100;

static NSString *AntigravityBrainSubdirectory(NSString *provider) {
    if ([provider isEqualToString:CCPetsProfileProviderAntigravity]) return @"antigravity-cli/brain";
    if ([provider isEqualToString:@"antigravity-app"]) return @"antigravity/brain";
    return nil;
}

BOOL CCPetsAntigravityAppUsageAvailable(void) {
    NSString *provider = @"antigravity-app";
    NSString *home = DefaultAntigravityAppConfigDirectory().stringByStandardizingPath.stringByResolvingSymlinksInPath;
    NSString *source = [home stringByAppendingPathComponent:AntigravityBrainSubdirectory(provider)];
    NSString *archive = TokenSummaryCachePath([provider stringByAppendingString:@"-model-days"], source);
    BOOL isDirectory = NO;
    NSFileManager *files = NSFileManager.defaultManager;
    return ([files fileExistsAtPath:source isDirectory:&isDirectory] && isDirectory) ||
        [files fileExistsAtPath:archive];
}

// 版本 1 的归档不能直接丢：源头被清掉的那些天只剩这一份。把时间戳键换成日期就能接着用。
static NSMutableDictionary *LoadModelArchive(NSString *path, BOOL isClaude, BOOL *outMigrated) {
    NSMutableDictionary *archive = LoadTokenSummaryCache(path);
    NSDictionary *schema = [archive[ModelArchiveSchemaKey] isKindOfClass:NSDictionary.class]
        ? archive[ModelArchiveSchemaKey] : nil;
    NSInteger version = [schema[@"version"] integerValue];
    if (version == 1 && [archive[@"days"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *oldDays = archive[@"days"];
        NSMutableDictionary *days = [NSMutableDictionary dictionaryWithCapacity:oldDays.count];
        for (NSString *key in oldDays) {
            if (![oldDays[key] isKindOfClass:NSDictionary.class]) continue;
            NSString *label = DayLabel(key.doubleValue);
            // 两个旧键落到同一天只可能是时区跳得离谱，留总量大的那份。
            if (!days[label] || ModelDayTokens(oldDays[key]) > ModelDayTokens(days[label])) {
                days[label] = oldDays[key];
            }
        }
        archive[@"days"] = days;
        if (outMigrated) *outMigrated = YES;
    } else if (version != 2 && version != ModelArchiveSchemaVersion) {
        [archive removeAllObjects];
    }
    // 不能只让源日志重算：归档合并会保留较大的旧值，而且有些源日志已经被清理。
    // 旧归档保留了独立的 cacheWrite，因此可以原地纠正，版本号保证只扣除一次。
    if (version == 1 || version == 2) {
        if (!isClaude) {
            NSDictionary *oldDays = archive[@"days"];
            NSMutableDictionary *days = [NSMutableDictionary dictionary];
            for (NSString *day in oldDays) {
                NSDictionary *oldModels = oldDays[day];
                NSMutableDictionary *models = [NSMutableDictionary dictionary];
                for (NSString *model in oldModels) {
                    NSMutableDictionary *counts = [oldModels[model] mutableCopy];
                    unsigned long long input = [counts[@"input"] unsignedLongLongValue];
                    unsigned long long written = [counts[@"cacheWrite"] unsignedLongLongValue];
                    counts[@"input"] = @(input >= written ? input - written : 0);
                    models[model] = counts;
                }
                days[day] = models;
            }
            archive[@"days"] = days;
        }
        if (outMigrated) *outMigrated = YES;
    }
    archive[ModelArchiveSchemaKey] = @{@"version": @(ModelArchiveSchemaVersion)};
    if (![archive[@"days"] isKindOfClass:NSDictionary.class]) archive[@"days"] = @{};
    return archive;
}

NSDictionary *CCPetsModelUsage(NSString *provider, NSTimeInterval start, NSTimeInterval end) {
    NSString *home = DefaultCodexHomeDirectory();
    if ([provider isEqualToString:CCPetsProfileProviderClaude]) home = DefaultClaudeConfigDirectory();
    if ([provider isEqualToString:CCPetsProfileProviderAntigravity]) home = DefaultAntigravityConfigDirectory();
    if ([provider isEqualToString:@"antigravity-app"]) home = DefaultAntigravityAppConfigDirectory();
    return CCPetsModelUsageAtHome(provider, home, start, end);
}

static NSDictionary *ModelUsageAtHome(NSString *provider, NSString *home,
    NSTimeInterval start, NSTimeInterval end, NSDictionary *windowStarts) {
    BOOL isClaude = [provider isEqualToString:CCPetsProfileProviderClaude];
    BOOL isCodex = [provider isEqualToString:CCPetsProfileProviderCodex];
    NSString *antigravitySubdirectory = AntigravityBrainSubdirectory(provider);
    if (!isClaude && !isCodex && !antigravitySubdirectory) return nil;
    NSString *canonicalHome = home.stringByStandardizingPath;
    if (canonicalHome.length == 0) return nil;
    if ([provider isEqualToString:@"antigravity-app"]) canonicalHome = canonicalHome.stringByResolvingSymlinksInPath;
    NSString *subdirectory = antigravitySubdirectory ?: (isClaude ? @"projects" : @"sessions");
    NSURL *sourceURL = [NSURL fileURLWithPath:[canonicalHome stringByAppendingPathComponent:
        subdirectory]];
    NSString *source = sourceURL.path;
    NSString *cachePath = TokenSummaryCachePath([provider stringByAppendingString:@"-models"], source);
    NSString *archivePath = TokenSummaryCachePath([provider stringByAppendingString:@"-model-days"], source);
    NSMutableDictionary *cache = LoadTokenSummaryCache(cachePath);
    if (isClaude) MakeCachedRecordsMutable(cache);
    BOOL archiveChanged = NO;
    NSMutableDictionary *archive = LoadModelArchive(archivePath, isClaude, &archiveChanged);

    NSMutableDictionary *windowTokens = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, NSDictionary *> *fresh;
    BOOL incomplete = NO;
    BOOL cacheChanged = NO;
    NSMutableDictionary *legacyDays = isClaude ? [NSMutableDictionary dictionary] : nil;
    if (isClaude) fresh = ClaudeModelDays(start, end, cache, sourceURL, &incomplete,
        archive[@"days"], legacyDays);
    else if (isCodex) fresh = CodexModelDays(start, end, cache, sourceURL, &incomplete);
    else fresh = AntigravityModelDays(start, end, cache, sourceURL, windowStarts, windowTokens,
        &incomplete, &cacheChanged);
    NSDictionary *backgroundDays = isCodex ? CodexBackgroundModelDays(canonicalHome, start, end) : @{};

    NSMutableDictionary *archivedDays = [archive[@"days"] mutableCopy];
    NSTimeInterval todayStart = [NSCalendar.currentCalendar
        startOfDayForDate:NSDate.date].timeIntervalSince1970;
    NSMutableArray<NSDictionary *> *daily = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *totals = [NSMutableDictionary dictionary];
    NSArray *dayStarts = ModelUsageDayStarts(start, end);
    NSSet *shifted = isCodex ? CodexShiftedDays(archive, fresh, dayStarts, incomplete, &archiveChanged) : nil;
    for (NSNumber *dayStart in dayStarts) {
        NSString *key = DayLabel(dayStart.doubleValue);
        NSDictionary *models = fresh[key] ?: @{};
        if (dayStart.doubleValue < todayStart && ![shifted containsObject:key]) {
            NSDictionary *stored = [archivedDays[key] isKindOfClass:NSDictionary.class]
                ? archivedDays[key] : @{};
            NSMutableDictionary *combined = nil;
            if (ModelDayTokens(models) >= ModelDayTokens(stored)) {
                combined = [models mutableCopy];
            } else {
                combined = [stored mutableCopy];
                for (NSString *model in models) {
                    NSDictionary *existing = combined[model];
                    if (!existing || CCPetsTotalTokens(models[model]) >= CCPetsTotalTokens(existing) ||
                        [existing isEqual:legacyDays[key][model]]) {
                        combined[model] = models[model];
                    }
                }
            }
            if (![combined isEqualToDictionary:stored] && combined.count > 0) {
                archivedDays[key] = combined;
                archiveChanged = YES;
            }
            models = combined;
        }
        // Reconcile live and archived counts by the original IDs before grouping effort levels.
        // When an old transcript disappears, the archive can still fill in just its missing variant.
        if (antigravitySubdirectory) models = AntigravityUsageByBaseModel(models);
        // 后台补录独立持久化，不进入取大保留的日归档。对应 rollout 迟到时可以撤销补录，
        // 不会把它锁在历史最大值里，也不会影响未来主会话日志清理后的保留逻辑。
        if ([backgroundDays[key] count] > 0) {
            NSMutableDictionary *combined = [models mutableCopy];
            for (NSString *model in backgroundDays[key]) {
                NSMutableDictionary *counts = [combined[model] mutableCopy] ?: [NSMutableDictionary dictionary];
                AddModelCounts(counts, backgroundDays[key][model]);
                combined[model] = counts;
            }
            models = combined;
        }
        [daily addObject:@{@"timestamp": dayStart, @"models": models}];
        for (NSString *model in models) {
            for (NSString *key in windowStarts) {
                if (dayStart.doubleValue >= [windowStarts[key] doubleValue] && IsGeminiModel(model)) {
                    windowTokens[key] = @([windowTokens[key] unsignedLongLongValue] + CCPetsTotalTokens(models[model]));
                }
            }
            NSMutableDictionary *sum = totals[model];
            if (!sum) {
                sum = [NSMutableDictionary dictionary];
                totals[model] = sum;
            }
            AddModelCounts(sum, models[model]);
        }
    }
    // 只留近 ModelArchiveRetentionDays 天。键是 yyyy-MM-dd，字典序就是时间序。
    NSDate *oldestDate = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay
        value:-ModelArchiveRetentionDays toDate:[NSDate dateWithTimeIntervalSince1970:todayStart] options:0];
    NSString *oldest = DayLabel(oldestDate.timeIntervalSince1970);
    for (NSString *key in archivedDays.allKeys) {
        if ([key compare:oldest] == NSOrderedAscending) {
            [archivedDays removeObjectForKey:key];
            archiveChanged = YES;
        }
    }
    archive[@"days"] = archivedDays;
    if (!antigravitySubdirectory || cacheChanged) SaveTokenSummaryCache(cache, cachePath);
    if (archiveChanged && !incomplete) SaveTokenSummaryCache(archive, archivePath);
    NSMutableDictionary *result = [@{@"models": totals, @"daily": daily} mutableCopy];
    if (incomplete) result[@"incomplete"] = @YES;
    for (NSString *key in windowStarts) {
        result[key] = @{@"total_tokens": windowTokens[key] ?: @0};
    }
    return result;
}

NSDictionary *CCPetsModelUsageAtHome(NSString *provider, NSString *home, NSTimeInterval start, NSTimeInterval end) {
    if (AntigravityBrainSubdirectory(provider)) {
        // The usage monitor and the Usage page both read Antigravity's model cache.
        @synchronized (CCPetsProfileProviderAntigravity) {
            return ModelUsageAtHome(provider, home, start, end, nil);
        }
    }
    return ModelUsageAtHome(provider, home, start, end, nil);
}

static NSDictionary *AntigravityTokenUsage(NSString *provider, NSString *configDirectory, NSDictionary *quota) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *today = [calendar startOfDayForDate:NSDate.date];
    NSDate *end = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:today options:0];
    NSDate *start = [calendar dateByAddingUnit:NSCalendarUnitDay value:-90 toDate:end options:0];
    NSDate *weekStart = [calendar dateByAddingUnit:NSCalendarUnitDay value:-6 toDate:today options:0];
    NSDictionary *durations = @{@"fiveHour": @(FiveHourWindowMinutes), @"week": @(SevenDayWindowMinutes)};
    NSMutableDictionary *windowStarts = [NSMutableDictionary dictionary];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    for (NSString *key in durations) {
        NSDictionary *window = [quota[key] isKindOfClass:NSDictionary.class] ? quota[key] : nil;
        double minutes = [durations[key] doubleValue];
        if (QuotaWindowLooksCurrent(window, minutes, now)) {
            windowStarts[key] = @([window[@"resets_at"] doubleValue] - minutes * 60);
        }
    }
    NSDictionary *history;
    @synchronized (CCPetsProfileProviderAntigravity) {
        history = ModelUsageAtHome(provider, configDirectory, start.timeIntervalSince1970, end.timeIntervalSince1970, windowStarts);
    }
    if (![history[@"models"] count]) return [history[@"incomplete"] boolValue] ? @{@"incomplete": @YES} : nil;
    NSDictionary *windows = CalendarMonthWindows(end.timeIntervalSince1970);
    NSMutableArray<NSDictionary *> *series = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *month = [NSMutableArray array];
    for (NSDictionary *day in history[@"daily"]) {
        NSMutableDictionary *counts = [NSMutableDictionary dictionary];
        for (NSDictionary *model in [day[@"models"] allValues]) AddModelCounts(counts, model);
        NSDictionary *tokens = @{@"timestamp": day[@"timestamp"], @"totals": @{
            @"input_tokens": counts[@"input"] ?: @0, @"output_tokens": counts[@"output"] ?: @0,
            @"cached_input_tokens": counts[@"cacheRead"] ?: @0, @"cache_write_input_tokens": counts[@"cacheWrite"] ?: @0,
            @"request_count": counts[@"requests"] ?: @0, @"total_tokens": @(CCPetsTotalTokens(counts))}};
        [series addObject:tokens];
        if ([day[@"timestamp"] doubleValue] >= [windows[@"monthStart"] doubleValue]) [month addObject:tokens];
    }
    NSMutableDictionary *usage = [@{@"today": SummedDailyTokenSeriesInRange(series, today.timeIntervalSince1970, end.timeIntervalSince1970),
        @"recentWeek": SummedDailyTokenSeriesInRange(series, weekStart.timeIntervalSince1970, end.timeIntervalSince1970),
        @"recentWeekStartsAt": @(weekStart.timeIntervalSince1970), @"month": SummedDailyTokenSeries(month),
        @"monthComparable": SummedDailyTokenSeriesInRange(month, [windows[@"monthStart"] doubleValue],
            [windows[@"monthComparableEnd"] doubleValue]),
        @"previousMonthToDate": SummedDailyTokenSeriesInRange(series, [windows[@"previousMonthStart"] doubleValue],
            [windows[@"previousMonthEnd"] doubleValue]), @"monthDaily": month,
        @"monthComparableEndsAt": windows[@"monthComparableEnd"]} mutableCopy];
    for (NSString *key in windowStarts) usage[key] = history[key];
    if ([history[@"incomplete"] boolValue]) usage[@"incomplete"] = @YES;
    return usage;
}

NSDictionary *AntigravityTokenUsageForConfigDirectory(NSString *configDirectory, NSDictionary *quota) {
    return AntigravityTokenUsage(CCPetsProfileProviderAntigravity, configDirectory, quota);
}

NSDictionary *AntigravityAppTokenUsageForConfigDirectory(NSString *configDirectory, NSDictionary *quota) {
    return AntigravityTokenUsage(@"antigravity-app", configDirectory, quota);
}
