#import "CCPetsL10n.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsBridgeAttachments.h"
#import "CCPetsBridge.h"
#import "CCPetsCLISupport.h"
#import "CCPetsJSON.h"
#import "CCPetsProcessIdentity.h"
#import "CCPetsPaths.h"
#import <CommonCrypto/CommonDigest.h>
#import <libproc.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <fcntl.h>
#import <signal.h>
#import <unistd.h>
#import <errno.h>

#define LF(localized, values) CCPetsInterpolate(localized, values)

NSString *const CCBridgeSlackProvider = @"Slack";
const NSUInteger CCBridgeMessageBodyLimit = 16 * 1024;
const long long CCBridgeMessageTTL = 24LL * 60 * 60 * 1000;
NSString *const CCBridgeAntigravityProvider = @"Antigravity";
NSString *const CCBridgeAntigravityAppProvider = @"Antigravity App";
// 同一对会话 10 分钟内来回超过这个数，基本可以断定是两个 Agent 在互相自动回复。
static const long long PairLimitWindow = 10LL * 60 * 1000;
const NSUInteger CCBridgePairLimitCount = 20;
static const NSUInteger SenderLimitCount = 40;
// 没有 pid 的会话记录退回到活动窗口判断在线，与桌宠"没有 pid 文件就看最近事件"的思路一致。
static const long long StaleWithoutPid = 6LL * 60 * 60 * 1000;

static long long NumberValue(id value) {
    return [value isKindOfClass:NSNumber.class] ? [value longLongValue] : 0;
}

static NSString *StringValue(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSString *RandomHex(NSUInteger bytes) {
    uint8_t buffer[16];
    bytes = MIN(bytes, sizeof buffer);
    arc4random_buf(buffer, bytes);
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger index = 0; index < bytes; index++) [hex appendFormat:@"%02x", buffer[index]];
    return hex;
}

static BOOL IsTerminalStatus(id status) {
    return [@[@"delivered", @"expired", @"undeliverable"] containsObject:status ?: @""];
}

NSString *CCBridgeSHA1Hex(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    NSMutableString *hex = [NSMutableString string];
    for (int index = 0; index < CC_SHA1_DIGEST_LENGTH; index++) [hex appendFormat:@"%02x", digest[index]];
    return hex;
}

#pragma mark - 开关与选项

static NSString *EnabledFlagPath(void) {
    return [CCBridgeHomeDirectory() stringByAppendingPathComponent:@"bridge-enabled"];
}

static void EnsureHomeDirectory(void) {
    [NSFileManager.defaultManager createDirectoryAtPath:CCBridgeHomeDirectory() withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions: @0700} error:nil];
}

BOOL CCBridgeMigrateLegacyFlag(void) {
    NSString *legacy = [CCBridgeHomeDirectory() stringByAppendingPathComponent:@"bus-enabled"];
    if (![NSFileManager.defaultManager fileExistsAtPath:legacy]) return NO;
    if ([NSFileManager.defaultManager fileExistsAtPath:EnabledFlagPath()]) {
        unlink(legacy.fileSystemRepresentation);
    } else {
        rename(legacy.fileSystemRepresentation, EnabledFlagPath().fileSystemRepresentation);
    }
    return YES;
}

void CCBridgeSetEnabled(BOOL enabled, NSDictionary *options) {
    if (!enabled) {
        if (unlink(EnabledFlagPath().fileSystemRepresentation) != 0 && errno != ENOENT)
            [NSException raise:@"CCBridgeConfig" format:@"%@: %s", EnabledFlagPath(), strerror(errno)];
        return;
    }
    EnsureHomeDirectory();
    NSDictionary *normalized = CCBridgeNormalizeOptions(options);
    CCPetsJSONObject *document = [CCPetsJSONObject new];
    for (NSString *key in @[@"codexApprove", @"claudeAllow", @"antigravityAllow", @"tabTitle", @"wake", @"editGuard"]) document[key] = normalized[key];
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    document[@"enabledAt"] = [formatter stringFromDate:NSDate.date];
    NSString *error = nil;
    if (!CCPetsWriteFileAtomically(EnabledFlagPath(), [CCPetsJSONStringify(document) stringByAppendingString:@"\n"], 0600, &error))
        [NSException raise:@"CCBridgeConfig" format:@"%@", error ?: @"Could not save bridge settings"];
}

void CCBridgeWriteCLILocator(void) {
    EnsureHomeDirectory();
    CCPetsJSONObject *document = [CCPetsJSONObject new];
    document[@"schemaVersion"] = @2;
    document[@"stateDirectory"] = CCBridgeStateDirectory();
    document[@"noticeFormat"] = L(@"cc-bridge · {sender} · New message: {summary}");
    document[@"binary"] = CCPetsExecutablePath();
    document[@"path"] = CCPetsEnvironmentValue(@"PATH") ?: @"";
    NSString *file = [CCBridgeHomeDirectory() stringByAppendingPathComponent:@"bridge-cli.json"];
    NSString *text = [CCPetsJSONStringify(document) stringByAppendingString:@"\n"];
    if (![text isEqual:[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil]])
        CCPetsWriteFileAtomically(file, text, 0600, NULL);
}

static NSArray<NSString *> *AllTools(void) {
    NSMutableArray<NSString *> *tools = [NSMutableArray array];
    for (NSString *group in CCBridgeToolGroupNames()) [tools addObjectsFromArray:CCBridgeToolGroup(group)];
    return tools;
}

NSArray<NSString *> *CCBridgeParseToolList(NSString *text, NSString *flag, NSString **error) {
    NSMutableOrderedSet<NSString *> *tools = [NSMutableOrderedSet orderedSet];
    NSMutableArray<NSString *> *unknown = [NSMutableArray array];
    NSArray<NSString *> *all = AllTools();
    for (NSString *raw in [text ?: @"" componentsSeparatedByString:@","]) {
        NSString *item = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (item.length == 0) continue;
        if ([CCBridgeToolGroupNames() containsObject:item]) [tools addObjectsFromArray:CCBridgeToolGroup(item)];
        else if ([all containsObject:item]) [tools addObject:item];
        else [unknown addObject:item];
    }
    if (unknown.count > 0) {
        if (error) {
            *error = LF(L(@"{flag} only accepts groups {TOOL_GROUPS} or tools {ALL_TOOLS}, got: {unknown}"), (@{
                @"flag": flag, @"TOOL_GROUPS": [CCBridgeToolGroupNames() componentsJoinedByString:@", "],
                @"ALL_TOOLS": [all componentsJoinedByString:@", "], @"unknown": [unknown componentsJoinedByString:@", "]}));
        }
        return nil;
    }
    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    for (NSString *tool in all) {
        if ([tools containsObject:tool]) [ordered addObject:tool];
    }
    return ordered;
}

NSNumber *CCBridgeParseSwitch(NSString *text, NSString *flag, NSString **error) {
    NSString *value = [text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if ([@[@"on", @"true", @"1", @"yes"] containsObject:value]) return @YES;
    if ([@[@"off", @"false", @"0", @"no"] containsObject:value]) return @NO;
    if (error) *error = LF(L(@"{flag} only accepts on / off, got: {text}"), (@{@"flag": flag, @"text": text ?: @""}));
    return nil;
}

NSDictionary *CCBridgeMergeOptionFlags(NSDictionary *base, NSDictionary<NSString *, NSString *> *flags, NSString **error) {
    NSMutableDictionary *next = [CCBridgeNormalizeOptions(base) mutableCopy];
    if (flags[@"approve"]) {
        NSArray *tools = CCBridgeParseToolList(flags[@"approve"], @"--approve", error);
        if (!tools) return nil;
        next[@"codexApprove"] = tools;
        next[@"claudeAllow"] = tools;
    }
    if (flags[@"codexApprove"]) {
        NSArray *tools = CCBridgeParseToolList(flags[@"codexApprove"], @"--codex-approve", error);
        if (!tools) return nil;
        next[@"codexApprove"] = tools;
    }
    if (flags[@"claudeAllow"]) {
        NSArray *tools = CCBridgeParseToolList(flags[@"claudeAllow"], @"--claude-allow", error);
        if (!tools) return nil;
        next[@"claudeAllow"] = tools;
    }
    if (flags[@"antigravityAllow"]) {
        NSArray *tools = CCBridgeParseToolList(flags[@"antigravityAllow"], @"--agy-allow", error);
        if (!tools) return nil;
        next[@"antigravityAllow"] = tools;
    }
    if (flags[@"tabTitle"]) {
        NSNumber *value = CCBridgeParseSwitch(flags[@"tabTitle"], @"--tab-title", error);
        if (!value) return nil;
        next[@"tabTitle"] = value;
    }
    if (flags[@"wake"]) {
        NSNumber *value = CCBridgeParseSwitch(flags[@"wake"], @"--wake", error);
        if (!value) return nil;
        next[@"wake"] = value;
    }
    if (flags[@"editGuard"]) {
        NSNumber *value = CCBridgeParseSwitch(flags[@"editGuard"], @"--edit-guard", error);
        if (!value) return nil;
        next[@"editGuard"] = value;
    }
    return next;
}

NSArray<NSString *> *CCBridgeDescribeOptions(NSDictionary *options) {
    NSArray *codex = options[@"codexApprove"];
    NSArray *claude = options[@"claudeAllow"];
    NSArray *agy = options[@"antigravityAllow"];
    return @[
        LF(L(@"Codex auto-approve: {codexApprove}"), (@{@"codexApprove": codex.count > 0 ? [codex componentsJoinedByString:@", "] : L(@"none")})),
        LF(L(@"Claude allow without asking: {claudeAllow}"), (@{@"claudeAllow": claude.count > 0 ? [claude componentsJoinedByString:@", "] : L(@"none")})),
        LF(L(@"Antigravity allow without asking: {agyAllow}"), (@{@"agyAllow": agy.count > 0 ? [agy componentsJoinedByString:@", "] : L(@"none")})),
        LF(L(@"Bridge nicknames in tab titles: {tabTitle}"), (@{@"tabTitle": [options[@"tabTitle"] boolValue] ? L(@"on") : L(@"off")})),
        LF(L(@"Wake idle sessions: {wake}"), (@{@"wake": [options[@"wake"] boolValue] ? L(@"on") : L(@"off")})),
        LF(L(@"Pause edits on reserved files: {editGuard}"), (@{@"editGuard": [options[@"editGuard"] boolValue] ? L(@"on") : L(@"off")}))
    ];
}

#pragma mark - 目录与文件

// 目录一律 0700：信箱里是消息正文，同机其他用户不能读，也不能往里塞"任务"。
// 已存在的目录也要校正权限并确认归属，防止有人提前在共享 /tmp 里抢建同名目录。
static NSString *EnsureDirectory(NSString *directory) {
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions: @0700} error:nil];
    struct stat info;
    if (lstat(directory.fileSystemRepresentation, &info) != 0 || !S_ISDIR(info.st_mode)) {
        [NSException raise:@"CCBridgeDirectory"
            format:@"%@", LF(L(@"{directory} isn't a regular directory"), @{@"directory": directory})];
    }
    if (info.st_uid != getuid()) {
        [NSException raise:@"CCBridgeDirectory"
            format:@"%@", LF(L(@"{directory} isn't owned by the current user"), @{@"directory": directory})];
    }
    if ((info.st_mode & 077) != 0) chmod(directory.fileSystemRepresentation, 0700);
    return directory;
}

NSString *CCBridgeSubdirectory(NSArray<NSString *> *parts) {
    NSString *root = EnsureDirectory(CCBridgeStateDirectory());
    if (parts.count == 0) return root;
    return EnsureDirectory([root stringByAppendingPathComponent:[NSString pathWithComponents:parts]]);
}

NSString *CCBridgeSafeSessionId(id value) {
    NSString *text = StringValue(value);
    if (text.length == 0 || text.length > 128) return nil;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    if ([text rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return nil;
    if ([text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]].length == 0) return nil;
    return text;
}

// 先写同目录临时文件再 rename：读取端永远看不到写了一半的 JSON。
void CCBridgeWriteJSON(NSString *file, id value) {
    NSString *temporary = [NSString stringWithFormat:@"%@.%d.%@.tmp", file, getpid(), RandomHex(4)];
    NSData *data = [[CCPetsJSONStringify(value) stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (descriptor < 0) {
        [NSException raise:@"CCBridgeWrite" format:@"%@: %s", file, strerror(errno)];
    }
    BOOL written = write(descriptor, data.bytes, data.length) == (ssize_t)data.length;
    close(descriptor);
    if (!written || rename(temporary.fileSystemRepresentation, file.fileSystemRepresentation) != 0) {
        unlink(temporary.fileSystemRepresentation);
        [NSException raise:@"CCBridgeWrite" format:@"%@: %s", file, strerror(errno)];
    }
}

id CCBridgeReadJSON(NSString *file) {
    NSData *data = [NSData dataWithContentsOfFile:file];
    if (data.length == 0) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
}

static NSArray<NSString *> *ListJSON(NSString *directory) {
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in entries) {
        if ([name hasSuffix:@".json"]) [names addObject:name];
    }
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

static NSString *WaitForLock(NSString *name) {
    // hook 有执行时限；锁繁忙时明确失败，不能无锁继续覆盖状态。
    for (NSUInteger attempt = 0; attempt < 200; attempt++) {
        NSString *lock = CCBridgeAcquireLock(name);
        if (lock) return lock;
        usleep(10000);
    }
    [NSException raise:@"CCBridgeLock" format:@"Timed out waiting for bridge lock: %@", name];
    return nil;
}

id CCBridgeWithLock(NSString *name, id (^body)(void)) {
    NSString *lock = WaitForLock(name);
    @try { return body(); }
    @finally { CCBridgeReleaseLock(lock); }
}

#pragma mark - 会话注册表

NSString *CCBridgeSessionRef(NSString *sessionId) {
    return [CCBridgeSHA1Hex(sessionId) substringToIndex:6];
}

static NSString *SessionFile(NSString *sessionId) {
    return [CCBridgeSubdirectory(@[@"sessions"]) stringByAppendingPathComponent:[sessionId stringByAppendingString:@".json"]];
}

NSDictionary *CCBridgeReadSession(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return nil;
    id record = CCBridgeReadJSON(SessionFile(safe));
    return [record isKindOfClass:NSDictionary.class] ? record : nil;
}

NSArray<NSDictionary *> *CCBridgeListSessions(void) {
    NSString *directory = CCBridgeSubdirectory(@[@"sessions"]);
    NSMutableArray<NSDictionary *> *sessions = [NSMutableArray array];
    for (NSString *name in ListJSON(directory)) {
        id record = CCBridgeReadJSON([directory stringByAppendingPathComponent:name]);
        if ([record isKindOfClass:NSDictionary.class]) [sessions addObject:record];
    }
    return sessions;
}

static BOOL UsesBridgeHostPID(id provider) {
    return [provider isEqual:CCBridgeAntigravityProvider] || [provider isEqual:CCBridgeAntigravityAppProvider] || [provider isEqual:CCBridgeSlackProvider];
}

NSNumber *CCBridgeSessionHostPID(NSDictionary *session) {
    id hostPID = session[@"hostPid"];
    if (UsesBridgeHostPID(session[@"provider"]) && [hostPID isKindOfClass:NSNumber.class]) return hostPID;
    id pid = session[@"pid"];
    return [pid isKindOfClass:NSNumber.class] ? pid : nil;
}

void CCBridgeRemoveSession(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return;
    NSString *lock = WaitForLock(@"sessions");
    @try { unlink(SessionFile(safe).fileSystemRepresentation); }
    @finally { CCBridgeReleaseLock(lock); }
}

BOOL CCBridgeSetSessionTerminal(NSString *session, NSDictionary *terminal, NSTimeInterval eventAt, NSNumber *registration) {
    if (!CCBridgeSafeSessionId(session) || !registration) return NO;
    return [CCBridgeWithLock(@"sessions", ^id {
        NSMutableDictionary *record = [CCBridgeReadSession(session) mutableCopy];
        if (![record[@"startedAt"] isEqual:registration] || [record[@"terminalEventAt"] doubleValue] > eventAt) return @NO;
        record[@"terminal"] = terminal;
        record[@"terminalEventAt"] = @(eventAt);
        if (terminal[@"tty"]) record[@"tty"] = terminal[@"tty"];
        else if (!terminal.count) [record removeObjectForKey:@"tty"];
        CCBridgeWriteJSON(SessionFile(session), record);
        return @YES;
    }) boolValue];
}

BOOL CCBridgeIdentityProvided(NSDictionary *record) {
    NSNumber *pid = CCBridgeSessionHostPID(record);
    return pid && [record[@"identityPid"] isEqual:pid];
}

void CCBridgeMarkIdentityProvided(NSString *session) {
    if (!CCBridgeSafeSessionId(session)) return;
    CCBridgeWithLock(@"sessions", ^id {
        NSMutableDictionary *record = [CCBridgeReadSession(session) mutableCopy];
        NSNumber *pid = CCBridgeSessionHostPID(record);
        if (!pid || CCBridgeIdentityProvided(record)) return nil;
        record[@"identityPid"] = pid;
        CCBridgeWriteJSON(SessionFile(session), record);
        return nil;
    });
}

void CCBridgeRemoveSessionIfOffline(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return;
    NSString *lock = WaitForLock(@"sessions");
    @try {
        if (!CCBridgeSessionLive(CCBridgeReadSession(safe))) unlink(SessionFile(safe).fileSystemRepresentation);
    } @finally { CCBridgeReleaseLock(lock); }
}

static NSArray<NSDictionary *> *RegisteredLiveSessions(void) {
    NSMutableArray *sessions = [NSMutableArray array];
    for (NSDictionary *session in CCBridgeListSessions()) {
        if (CCBridgeSessionLive(session)) [sessions addObject:session];
    }
    return sessions;
}

// 小写，连续的非 [a-z0-9] 合并成 -，截到 limit 后去掉首尾的 -；结果可能为空。
static NSString *NameSlug(NSString *text, NSUInteger limit) {
    NSString *base = text.lowercaseString ?: @"";
    NSRegularExpression *separators = [NSRegularExpression regularExpressionWithPattern:@"[^a-z0-9]+" options:0 error:nil];
    NSString *slug = [separators stringByReplacingMatchesInString:base options:0 range:NSMakeRange(0, base.length) withTemplate:@"-"];
    NSCharacterSet *dash = [NSCharacterSet characterSetWithCharactersInString:@"-"];
    slug = [slug stringByTrimmingCharactersInSet:dash];
    if (slug.length > limit) slug = [[slug substringToIndex:limit] stringByTrimmingCharactersInSet:dash];
    return slug;
}

// 默认名字末尾的动物词：都是 7 个字母以内、好认好打的萌系动物，避开贬义词和编程语言 / 工具名。
static NSArray<NSString *> *NameAnimals(void) {
    static NSArray<NSString *> *animals;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        animals = @[
            @"otter", @"panda", @"quokka", @"corgi", @"koala", @"capy", @"puffin", @"lemur", @"alpaca", @"wombat",
            @"bunny", @"kitten", @"puppy", @"hamster", @"fox", @"owl", @"seal", @"penguin", @"duck", @"llama",
            @"sloth", @"fennec", @"bear", @"cub", @"lamb", @"fawn", @"deer", @"dolphin", @"beluga", @"orca",
            @"narwhal", @"walrus", @"manatee", @"turtle", @"frog", @"gecko", @"chick", @"robin", @"finch", @"wren",
            @"sparrow", @"toucan", @"parrot", @"macaw", @"dove", @"swan", @"owlet", @"goose", @"koi", @"bee",
            @"ladybug", @"raccoon", @"ferret", @"badger", @"beaver", @"marmot", @"meerkat", @"mouse", @"gerbil", @"pony",
            @"foal", @"piglet", @"calf", @"giraffe", @"zebra", @"hippo", @"rhino", @"tapir", @"okapi", @"lynx",
            @"tiger", @"cheetah", @"lion", @"husky", @"shiba", @"beagle", @"pug", @"poodle", @"collie", @"dingo",
            @"newt", @"tadpole", @"octopus", @"squid", @"crab", @"snail", @"peacock", @"emu", @"quail", @"magpie",
            @"kea", @"heron", @"stork", @"ibis", @"numbat", @"bilby", @"possum", @"dugong", @"yak", @"bison",
        ];
    });
    return animals;
}

static NSDictionary<NSString *, NSString *> *AnimalAliases(void) {
    static NSDictionary<NSString *, NSString *> *aliases;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        aliases = @{
            @"otter": @"水獭", @"panda": @"熊猫", @"quokka": @"短尾矮袋鼠", @"corgi": @"柯基", @"koala": @"考拉",
            @"capy": @"水豚", @"puffin": @"海鹦", @"lemur": @"狐猴", @"alpaca": @"羊驼", @"wombat": @"袋熊",
            @"bunny": @"小兔", @"kitten": @"小猫", @"puppy": @"小狗", @"hamster": @"仓鼠", @"fox": @"狐狸",
            @"owl": @"猫头鹰", @"seal": @"海豹", @"penguin": @"企鹅", @"duck": @"鸭子", @"llama": @"美洲驼",
            @"sloth": @"树懒", @"fennec": @"耳廓狐", @"bear": @"熊", @"cub": @"幼崽", @"lamb": @"小羊",
            @"fawn": @"小鹿", @"deer": @"鹿", @"dolphin": @"海豚", @"beluga": @"白鲸", @"orca": @"虎鲸",
            @"narwhal": @"独角鲸", @"walrus": @"海象", @"manatee": @"海牛", @"turtle": @"乌龟", @"frog": @"青蛙",
            @"gecko": @"壁虎", @"chick": @"小鸡", @"robin": @"知更鸟", @"finch": @"雀鸟", @"wren": @"鹪鹩",
            @"sparrow": @"麻雀", @"toucan": @"巨嘴鸟", @"parrot": @"鹦鹉", @"macaw": @"金刚鹦鹉", @"dove": @"鸽子",
            @"swan": @"天鹅", @"owlet": @"小猫头鹰", @"goose": @"鹅", @"koi": @"锦鲤", @"bee": @"蜜蜂",
            @"ladybug": @"瓢虫", @"raccoon": @"浣熊", @"ferret": @"雪貂", @"badger": @"獾", @"beaver": @"河狸",
            @"marmot": @"旱獭", @"meerkat": @"狐獴", @"mouse": @"小鼠", @"gerbil": @"沙鼠", @"pony": @"矮马",
            @"foal": @"小马驹", @"piglet": @"小猪", @"calf": @"小牛", @"giraffe": @"长颈鹿", @"zebra": @"斑马",
            @"hippo": @"河马", @"rhino": @"犀牛", @"tapir": @"貘", @"okapi": @"霍加狓", @"lynx": @"猞猁",
            @"tiger": @"老虎", @"cheetah": @"猎豹", @"lion": @"狮子", @"husky": @"哈士奇", @"shiba": @"柴犬",
            @"beagle": @"比格犬", @"pug": @"巴哥犬", @"poodle": @"贵宾犬", @"collie": @"柯利犬", @"dingo": @"澳洲野犬",
            @"newt": @"蝾螈", @"tadpole": @"蝌蚪", @"octopus": @"章鱼", @"squid": @"鱿鱼", @"crab": @"螃蟹",
            @"snail": @"蜗牛", @"peacock": @"孔雀", @"emu": @"鸸鹋", @"quail": @"鹌鹑", @"magpie": @"喜鹊",
            @"kea": @"啄羊鹦鹉", @"heron": @"鹭鸟", @"stork": @"鹳", @"ibis": @"朱鹭", @"numbat": @"袋食蚁兽",
            @"bilby": @"兔耳袋狸", @"possum": @"负鼠", @"dugong": @"儒艮", @"yak": @"牦牛", @"bison": @"野牛",
        };
    });
    return aliases;
}

NSString *CCBridgeSessionAnimalAlias(NSDictionary *session) {
    if (![CCPetsCurrentLanguage() hasPrefix:@"zh"] ||
        ![StringValue(session[@"nameSource"]) isEqualToString:@"generated"]) return @"";
    NSArray<NSString *> *parts = [StringValue(session[@"name"]) componentsSeparatedByString:@"."];
    if (parts.count != 3) return @"";
    NSString *animal = parts.lastObject;
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSUInteger end = animal.length;
    while (end > 0 && [digits characterIsMember:[animal characterAtIndex:end - 1]]) end--;
    NSString *alias = AnimalAliases()[[animal substringToIndex:end]];
    return alias ? [alias stringByAppendingString:[animal substringFromIndex:end]] : @"";
}

NSString *CCBridgeSessionNickname(NSDictionary *session) {
    NSString *alias = CCBridgeSessionAnimalAlias(session);
    if (alias.length > 0) return alias;
    NSString *name = CCBridgeNormalizeSessionName(session[@"name"]);
    if ([session[@"nameSource"] isEqual:@"generated"]) {
        NSArray<NSString *> *parts = [name componentsSeparatedByString:@"."];
        if (parts.count == 3) return parts.lastObject;
    }
    return name;
}

NSString *CCBridgeSessionDisplayName(NSDictionary *session) {
    NSString *name = StringValue(session[@"name"]) ?: @"";
    NSString *alias = CCBridgeSessionAnimalAlias(session);
    return alias.length > 0 ? [name stringByAppendingFormat:@" · %@", alias] : name;
}

// 不依赖界面语言，所有账号、客户端和项目共用本机的动物名集合。
static NSString *GeneratedAnimal(NSDictionary *entry) {
    if (![entry[@"nameSource"] isEqual:@"generated"]) return nil;
    NSArray *parts = [StringValue(entry[@"name"]) componentsSeparatedByString:@"."];
    return parts.count == 3 ? parts.lastObject : nil;
}

static NSDictionary *NameTakenBy(NSString *name, NSString *sessionId, NSArray<NSDictionary *> *liveSessions) {
    for (NSDictionary *entry in liveSessions) {
        if ([entry[@"session"] isEqual:sessionId]) continue;
        if ([entry[@"name"] isEqual:name] || [GeneratedAnimal(entry) isEqual:name]) return entry;
    }
    return nil;
}

// 老版本只按完整地址去重。升级后第一次登记时，较早上线的会话保留昵称。
// 若原宿主已经退出后恢复会话，优先保留仍在线的会话名。
static BOOL AnimalConflict(NSDictionary *record, NSArray<NSDictionary *> *liveSessions, BOOL resuming) {
    NSString *animal = GeneratedAnimal(record);
    for (NSDictionary *entry in liveSessions) {
        if ([entry[@"session"] isEqual:record[@"session"]]) continue;
        if ([entry[@"name"] isEqual:animal]) return YES;
        if (![GeneratedAnimal(entry) isEqual:animal]) continue;
        long long other = NumberValue(entry[@"startedAt"]), own = NumberValue(record[@"startedAt"]);
        if (resuming || other < own ||
            (other == own && [entry[@"session"] compare:record[@"session"]] == NSOrderedAscending)) return YES;
    }
    return NO;
}

// 从会话 ID 对应的位置开始找空闲动物，整个词库占满后才使用数字后缀。
static NSString *AllocateAnimalName(NSString *prefix, NSString *sessionId, NSArray<NSDictionary *> *liveSessions) {
    NSMutableSet *used = [NSMutableSet set];
    for (NSDictionary *entry in liveSessions) {
        if ([entry[@"session"] isEqual:sessionId]) continue;
        NSString *animal = GeneratedAnimal(entry) ?: StringValue(entry[@"name"]);
        if (animal) [used addObject:animal];
    }
    NSArray<NSString *> *animals = NameAnimals();
    unsigned long long hash = strtoull([CCBridgeSHA1Hex(sessionId) substringToIndex:8].UTF8String, NULL, 16);
    for (NSUInteger offset = 0; ; offset++) {
        NSString *animal = animals[(hash + offset) % animals.count];
        NSUInteger round = offset / animals.count;
        if (round) animal = [animal stringByAppendingFormat:@"%lu", (unsigned long)(round + 1)];
        if ([used containsObject:animal]) continue;
        NSString *base = [prefix substringToIndex:MIN(prefix.length, 39 - animal.length)];
        NSString *candidate = [NSString stringWithFormat:@"%@.%@", base, animal];
        if (![used containsObject:candidate]) return candidate;
    }
}

// 格式为 <账号名>.<项目目录名>.<动物>，总长不超过 40 个字符。ref 始终由 session id 派生。
static NSString *AllocateName(NSString *provider, NSString *profileName, NSString *cwd, NSString *sessionId,
    NSArray<NSDictionary *> *liveSessions) {
    NSString *account = NameSlug(profileName, 12);
    if (account.length == 0) account = NameSlug(provider, 12);
    if (account.length == 0) account = @"agent";
    NSString *project = NameSlug(cwd.lastPathComponent, 40 - account.length - 9 - 2);
    if (project.length == 0) project = @"session";
    return AllocateAnimalName([NSString stringWithFormat:@"%@.%@", account, project], sessionId, liveSessions);
}

// 状态卡这类窄地方用的短名：去掉默认名字开头的账号段（claude.my-app.otter → my-app.otter），
// 只处理明确标记为自动生成的名字；自定义名字和来源不明的旧记录原样返回。
NSString *CCBridgeSessionShortName(NSDictionary *session) {
    NSString *name = StringValue(session[@"name"]);
    if (name.length == 0) return @"";
    if (![StringValue(session[@"nameSource"]) isEqualToString:@"generated"]) return name;
    // 自动名字的首段就是分配时的账号名，不依赖之后可能变化的 profileName。
    NSRange separator = [name rangeOfString:@"."];
    return separator.location != NSNotFound && separator.location > 0 && NSMaxRange(separator) < name.length
        ? [name substringFromIndex:NSMaxRange(separator)] : name;
}

// 启动时指定的名字被占用就追加序号（frontend → frontend-2），不让会话因此注册失败。
static NSString *AllocateCustomName(NSString *name, NSString *sessionId, NSArray<NSDictionary *> *liveSessions) {
    if (!NameTakenBy(name, sessionId, liveSessions)) return name;
    for (NSUInteger index = 2; ; index++) {
        NSString *suffix = [NSString stringWithFormat:@"-%lu", (unsigned long)index];
        NSString *base = [name substringToIndex:MIN(name.length, 40 - suffix.length)];
        NSString *candidate = [base stringByAppendingString:suffix];
        if (!NameTakenBy(candidate, sessionId, liveSessions)) return candidate;
    }
}

// 自定义名字只允许小写字母、数字和 . _ -，首字符必须是字母或数字，最长 40 个字符——名字会出现在
// 消息头和 Agent 的工具参数里，不能带空格、方括号（与 "名字 [ref]" 语法冲突）或控制字符。
NSString *CCBridgeNormalizeSessionName(id value) {
    NSString *text = [value isKindOfClass:NSString.class] ? value : ([value isKindOfClass:NSNumber.class] ? [value stringValue] : @"");
    NSString *name = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"\\A[a-z0-9][a-z0-9._-]{0,39}\\z" options:0 error:nil];
    return [pattern firstMatchInString:name options:0 range:NSMakeRange(0, name.length)] ? name : nil;
}

static NSDictionary *UpsertSession(NSString *sessionId, NSString *provider, NSNumber *pid, NSString *cwd,
    NSString *tty, NSString *status, NSString *preferredName, NSString *profileID,
    NSString *profileName) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return nil;
    long long now = CCPetsMilliseconds();
    NSMutableDictionary *record = [CCBridgeReadSession(safe) mutableCopy];
    // 常规 hook 不扫描所有在线进程。仅首次分配、旧记录升级和宿主切换需要复查。
    if (GeneratedAnimal(record)) {
        BOOL changedHost = pid && ![CCBridgeSessionHostPID(record) isEqual:pid];
        if (changedHost || ![record[@"globalAnimal"] boolValue]) {
            NSArray *live = RegisteredLiveSessions();
            if (AnimalConflict(record, live, changedHost && !CCBridgeSessionLive(record))) {
                NSString *name = record[@"name"];
                NSString *prefix = [name substringToIndex:[name rangeOfString:@"." options:NSBackwardsSearch].location];
                record[@"name"] = AllocateAnimalName(prefix, safe, live);
            }
        }
    }
    if (!record) {
        record = [@{@"session": safe, @"ref": CCBridgeSessionRef(safe), @"startedAt": @(now)} mutableCopy];
        if (provider) record[@"provider"] = provider;
    }
    if (provider) record[@"provider"] = provider;
    if (pid.intValue > 1) {
        if (UsesBridgeHostPID(record[@"provider"])) {
            // Older Bridge clients treat an unknown provider with a pid as offline and may
            // remove the record. They can still address it via the legacy activity timestamp.
            record[@"hostPid"] = pid;
            [record removeObjectForKey:@"pid"];
        } else {
            record[@"pid"] = pid;
            [record removeObjectForKey:@"hostPid"];
        }
    }
    if (cwd.length > 0) record[@"cwd"] = cwd;
    if (tty.length > 0) record[@"tty"] = tty;
    if (profileID.length > 0) record[@"profileId"] = profileID;
    NSString *home = CCPetsEnvironmentValue(@"CC_PETS_PROFILE_HOME");
    if (home.length == 0 && [provider isEqual:@"Codex"]) home = CCPetsCodexHome();
    if (home.length > 0) record[@"home"] = home;
    if (profileName.length > 0) record[@"profileName"] = profileName;
    if (!StringValue(record[@"name"])) {
        NSArray *live = RegisteredLiveSessions();
        NSString *custom = CCBridgeNormalizeSessionName(preferredName);
        record[@"name"] = custom ? AllocateCustomName(custom, safe, live)
            : AllocateName(StringValue(record[@"provider"]) ?: @"", StringValue(record[@"profileName"]),
                StringValue(record[@"cwd"]), safe, live);
        record[@"nameSource"] = custom ? @"custom" : @"generated";
    }
    if ([record[@"nameSource"] isEqual:@"generated"]) record[@"globalAnimal"] = @YES;
    if (status) record[@"status"] = status;
    record[@"updatedAt"] = @(now);
    CCBridgeWriteJSON(SessionFile(safe), record);
    return record;
}

static NSDictionary *RenameSession(NSString *sessionId, NSString *requestedName, NSArray<NSDictionary *> *liveSessions) {
    NSMutableDictionary *record = [CCBridgeReadSession(sessionId) mutableCopy];
    if (!record) return @{@"error": L(@"This session isn't registered yet.")};
    NSString *name = CCBridgeNormalizeSessionName(requestedName);
    if (!name) {
        return @{@"error": L(@"Names may only contain lowercase letters, digits and . _ -, must start with a letter or digit, and be at most 40 characters.")};
    }
    NSDictionary *holder = NameTakenBy(name, record[@"session"], liveSessions);
    if (holder) {
        return @{@"error": LF(L(@"The name {name} is taken by {holder} [{ref}]; pick another."),
            (@{@"name": name, @"holder": holder[@"name"] ?: @"", @"ref": holder[@"ref"] ?: @""}))};
    }
    NSString *previous = StringValue(record[@"name"]) ?: @"";
    record[@"name"] = name;
    record[@"nameSource"] = @"custom";
    [record removeObjectForKey:@"globalAnimal"];
    record[@"updatedAt"] = @(CCPetsMilliseconds());
    CCBridgeWriteJSON(SessionFile(record[@"session"]), record);
    return @{@"session": record, @"previous": previous};
}

NSDictionary *CCBridgeUpsertSession(NSString *sessionId, NSString *provider, NSNumber *pid, NSString *cwd,
    NSString *tty, NSString *status, NSString *preferredName, NSString *profileID,
    NSString *profileName, NSArray<NSDictionary *> *liveSessions) {
    NSString *lock = WaitForLock(@"sessions");
    @try {
        return UpsertSession(sessionId, provider, pid, cwd, tty, status, preferredName, profileID,
            profileName);
    } @finally { CCBridgeReleaseLock(lock); }
}

NSDictionary *CCBridgeRenameSession(NSString *sessionId, NSString *requestedName, NSArray<NSDictionary *> *liveSessions) {
    NSString *lock = WaitForLock(@"sessions");
    @try { return RenameSession(sessionId, requestedName, RegisteredLiveSessions()); }
    @finally { CCBridgeReleaseLock(lock); }
}

#pragma mark - 消息

NSString *CCBridgeNewMessageId(void) {
    unsigned long long now = (unsigned long long)CCPetsMilliseconds();
    static const char digits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    char buffer[32];
    int length = 0;
    do {
        buffer[length++] = digits[now % 36];
        now /= 36;
    } while (now > 0);
    NSMutableString *base36 = [NSMutableString string];
    while (length > 0) [base36 appendFormat:@"%c", buffer[--length]];
    return [NSString stringWithFormat:@"m%@%@", base36, RandomHex(5)];
}

static NSString *ReceiptFile(NSString *messageId) {
    return [CCBridgeSubdirectory(@[@"sent"]) stringByAppendingPathComponent:[messageId stringByAppendingString:@".json"]];
}

static BOOL IsMessageId(id value) {
    NSString *text = StringValue(value);
    if (text.length == 0) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789"];
    return [text rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

NSDictionary *CCBridgeReadReceipt(id messageId) {
    if (!IsMessageId(messageId)) return nil;
    id receipt = CCBridgeReadJSON(ReceiptFile(messageId));
    return [receipt isKindOfClass:NSDictionary.class] ? receipt : nil;
}

// 回执只是元数据：正文只在信箱里，送达后随之删除，不跟着回执再留 48 小时。
void CCBridgeWriteReceipt(NSDictionary *message) {
    NSMutableDictionary *receipt = [message mutableCopy];
    [receipt removeObjectsForKeys:@[@"body", @"attachments"]];
    CCBridgeWriteJSON(ReceiptFile(message[@"id"]), receipt);
}

NSDictionary *CCBridgeUpdateReceipt(NSString *messageId, NSDictionary *patch) {
    if (!IsMessageId(messageId)) return nil;
    NSString *lock = WaitForLock(@"receipts");
    @try {
        NSMutableDictionary *next = [CCBridgeReadReceipt(messageId) mutableCopy];
        if (!next) return nil;
        // 终态不能被迟到的 pending、失败回调等覆盖。
        if (IsTerminalStatus(next[@"status"])) return next;
        [next addEntriesFromDictionary:patch];
        next[@"updatedAt"] = @(CCPetsMilliseconds());
        CCBridgeWriteReceipt(next);
        return next;
    } @finally { CCBridgeReleaseLock(lock); }
}

NSArray<NSDictionary *> *CCBridgeListReceipts(void) {
    NSString *directory = CCBridgeSubdirectory(@[@"sent"]);
    NSMutableArray<NSDictionary *> *receipts = [NSMutableArray array];
    for (NSString *name in ListJSON(directory)) {
        id receipt = CCBridgeReadJSON([directory stringByAppendingPathComponent:name]);
        if ([receipt isKindOfClass:NSDictionary.class]) [receipts addObject:receipt];
    }
    return receipts;
}

static NSString *PartySession(NSDictionary *receipt, NSString *key) {
    NSDictionary *party = [receipt[key] isKindOfClass:NSDictionary.class] ? receipt[key] : nil;
    return StringValue(party[@"session"]);
}

NSString *CCBridgeCheckSendLimits(NSString *fromSession, NSString *toSession) {
    long long now = CCPetsMilliseconds();
    NSUInteger pair = 0, sent = 0;
    for (NSDictionary *entry in CCBridgeListReceipts()) {
        if (now - NumberValue(entry[@"createdAt"]) >= PairLimitWindow) continue;
        NSString *from = PartySession(entry, @"from");
        NSString *to = PartySession(entry, @"to");
        if (([from isEqual:fromSession] && [to isEqual:toSession]) || ([from isEqual:toSession] && [to isEqual:fromSession])) pair++;
        if ([from isEqual:fromSession]) sent++;
    }
    if (pair >= CCBridgePairLimitCount) {
        return LF(L(@"These two sessions exchanged {length} messages in 10 minutes, which looks like an auto-reply loop, so sending is paused. Ask the user before continuing."),
            @{@"length": @(pair)});
    }
    if (sent >= SenderLimitCount) {
        return LF(L(@"This session sent {length} messages in 10 minutes, over the limit, so sending is paused."), @{@"length": @(sent)});
    }
    return nil;
}

static NSString *SessionDirectory(NSString *kind, NSString *sessionId) {
    return [[CCBridgeStateDirectory() stringByAppendingPathComponent:kind] stringByAppendingPathComponent:sessionId];
}

// 和清理共用信箱锁，并在锁内复查：发送可能卡在 codex queue 上几十秒，这期间 Bridge 可能已关闭、
// 目标可能已退出。锁外检查的话，清理做完之后这里才写入，正文就再也没人收拾了。
NSString *CCBridgeEnqueueInboxWithReceipt(NSDictionary *message, NSDictionary *receiptPatch) {
    NSString *target = CCBridgeSafeSessionId(message[@"to"][@"gateway"] ?: PartySession(message, @"to"));
    if (!target) [NSException raise:@"CCBridgeInbox" format:@"%@", L(@"invalid target session id")];
    return CCBridgeWithLock([@"inbox-" stringByAppendingString:target], ^id {
        if (!CCBridgeEnabled()) return L(@"CC Bridge is off.");
        if (!CCBridgeSessionLive(CCBridgeReadSession(target))) return L(@"the target session is offline");
        if (IsTerminalStatus(CCBridgeReadReceipt(message[@"id"])[@"status"])) return nil;
        NSString *inbox = CCBridgeSubdirectory(@[@"inbox", target]);
        NSString *name = [message[@"id"] stringByAppendingPathExtension:@"json"];
        NSString *file = [inbox stringByAppendingPathComponent:name];
        NSDictionary *existing = CCBridgeReadJSON(file) ?: CCBridgeReadJSON(
            [SessionDirectory(@"claimed", target) stringByAppendingPathComponent:name]);
        if (existing) {
            // A retry after the envelope rename can still owe the initial receipt update.
            if ([CCBridgeReadReceipt(message[@"id"])[@"status"] isEqual:@"queued"] && receiptPatch) {
                NSMutableDictionary *patch = [receiptPatch mutableCopy];
                if (existing[@"inboxSequence"]) patch[@"inboxSequence"] = existing[@"inboxSequence"];
                CCBridgeUpdateReceipt(message[@"id"], patch);
            }
            return nil;
        }
        NSString *counter = [inbox stringByAppendingPathComponent:@".sequence"];
        long long sequence = [CCBridgeReadJSON(counter)[@"last"] longLongValue] + 1;
        CCBridgeWriteJSON(counter, @{@"last": @(sequence)});
        NSMutableDictionary *entry = [message mutableCopy];
        entry[@"inboxSequence"] = @(sequence);
        CCBridgeWriteJSON(file, entry);
        NSMutableDictionary *patch = [receiptPatch mutableCopy] ?: [NSMutableDictionary dictionary];
        patch[@"inboxSequence"] = @(sequence);
        CCBridgeUpdateReceipt(message[@"id"], patch);
        return nil;
    });
}

NSString *CCBridgeEnqueueInbox(NSDictionary *message) {
    return CCBridgeEnqueueInboxWithReceipt(message, nil);
}

static NSString *InboxLockFile(NSString *sessionId) {
    return [CCBridgeSubdirectory(@[@"locks"]) stringByAppendingPathComponent:
        [NSString stringWithFormat:@"inbox-%@.pid", sessionId]];
}

// Both directories are protected by the same inbox lock. Old, unnumbered entries
// precede numbered ones and retain their previous ID order.
static NSArray<NSDictionary *> *OrderedInboxLocked(NSString *session) {
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    for (NSString *kind in @[@"claimed", @"inbox"]) {
        NSString *directory = SessionDirectory(kind, session);
        for (NSString *name in ListJSON(directory)) {
            NSString *mid = name.stringByDeletingPathExtension;
            NSString *file = [directory stringByAppendingPathComponent:name];
            NSDictionary *entry = CCBridgeReadJSON(file);
            if (!IsMessageId(mid) || ![entry isKindOfClass:NSDictionary.class] || ![entry[@"id"] isEqual:mid]) continue;
            if (entries[mid] || IsTerminalStatus(CCBridgeReadReceipt(mid)[@"status"])) {
                unlink(file.fileSystemRepresentation);
            } else if (CCPetsMilliseconds() - NumberValue(entry[@"createdAt"]) > CCBridgeMessageTTL) {
                CCBridgeUpdateReceipt(mid, @{@"status": @"expired"});
                unlink(file.fileSystemRepresentation);
            } else {
                entries[mid] = entry;
            }
        }
    }
    return [entries.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long first = NumberValue(a[@"inboxSequence"]), second = NumberValue(b[@"inboxSequence"]);
        if (first != second) return first < second ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"id"] compare:b[@"id"]];
    }];
}

static BOOL NoticeReserved(NSDictionary *receipt) {
    return [receipt[@"noticeAccepted"] boolValue] || NumberValue(receipt[@"noticeUntil"]) > CCPetsMilliseconds();
}

// 提醒属于会话。即使 check_inbox 或普通输入已经把原来的队首读走，
// 仍要等这条提醒到达，它可以带入新的未读消息。
static NSString *CodexWakeFile(NSString *session) {
    return [SessionDirectory(@"inbox", session) stringByAppendingPathComponent:@".codex-wake"];
}

// Stop 在回合中断时可能缺失。只有同一条消息和忙碌状态都已持续五分钟才回退到排队。
static const long long CodexWakeGrace = 5 * 60 * 1000;

static NSDictionary *ReserveWakeHead(NSString *session, NSTimeInterval lease, NSString *(*format)(NSDictionary *), BOOL *codexRetry) {
    if (!CCBridgeSafeSessionId(session)) return nil;
    return CCBridgeWithLock([@"inbox-" stringByAppendingString:session], ^id {
        NSDictionary *target = CCBridgeReadSession(session);
        if (!CCBridgeEnabled() || ![CCBridgeOptions()[@"wake"] boolValue] || !CCBridgeSessionLive(target)) return nil;
        NSDictionary *head = OrderedInboxLocked(session).firstObject;
        if (!head) return nil;
        NSDictionary *receipt = CCBridgeReadReceipt(head[@"id"]);
        long long now = CCPetsMilliseconds();
        if (!receipt) return nil;
        if (codexRetry) {
            if (![target[@"provider"] isEqual:@"Codex"]) return nil;
            NSDictionary *wake = CCBridgeReadJSON(CodexWakeFile(session));
            if (NumberValue(wake[@"until"]) > now) {
                // 会话重启、原队首被提前读走或发送进程中断时，租约到期后再检查。
                *codexRetry = YES;
                return nil;
            }
            if ([target[@"status"] isEqual:@"busy"] &&
                now - MAX(NumberValue(target[@"updatedAt"]), NumberValue(head[@"createdAt"])) < CodexWakeGrace) {
                *codexRetry = YES;
                return nil;
            }
            // 兼容升级前已排队的提醒。claimed 残留表示输出中断，可以重新唤醒。
            if (!wake && [receipt[@"noticeAccepted"] boolValue] && now - NumberValue(receipt[@"updatedAt"]) < CodexWakeGrace) {
                NSString *claimed = [SessionDirectory(@"claimed", session) stringByAppendingPathComponent:
                    [head[@"id"] stringByAppendingPathExtension:@"json"]];
                if (![NSFileManager.defaultManager fileExistsAtPath:claimed]) {
                    *codexRetry = YES;
                    return nil;
                }
            }
        }
        if (NumberValue(receipt[@"noticeUntil"]) > now) {
            if (codexRetry) *codexRetry = YES;
            return nil;
        }
        NSString *line = format(head);
        NSNumber *until = @(now + (long long)(lease * 1000));
        NSMutableDictionary *reserved = [head mutableCopy];
        reserved[@"wakeLine"] = line;
        if (codexRetry) {
            if ([target[@"status"] isEqual:@"busy"]) reserved[@"busySince"] = target[@"updatedAt"];
            reserved[@"wakeToken"] = RandomHex(12);
            CCBridgeWriteJSON(CodexWakeFile(session), @{@"id": head[@"id"], @"token": reserved[@"wakeToken"], @"until": until});
        }
        CCBridgeUpdateReceipt(head[@"id"], @{@"wakeLine": line, @"noticeUntil": until,
            @"noticeAccepted": @NO, @"noWake": @NO, @"transport": @{@"kind": @"inbox"}});
        return reserved;
    });
}

NSDictionary *CCBridgeReserveWakeHead(NSString *session, NSTimeInterval lease, NSString *(*format)(NSDictionary *)) {
    return ReserveWakeHead(session, lease, format, NULL);
}

NSDictionary *CCBridgeReserveCodexWake(NSString *session, NSTimeInterval lease, NSString *(*format)(NSDictionary *), BOOL *retry) {
    *retry = NO;
    return ReserveWakeHead(session, lease, format, retry);
}

NSDictionary *CCBridgeFinishCodexWake(NSDictionary *head, NSDictionary *patch) {
    NSString *session = CCBridgeSafeSessionId(head[@"to"][@"session"]);
    if (!session) return nil;
    return CCBridgeWithLock([@"inbox-" stringByAppendingString:session], ^id {
        NSString *file = CodexWakeFile(session);
        NSDictionary *wake = CCBridgeReadJSON(file);
        // queue 返回前 hook 可能已经认领了消息，或新一轮调度已接管租约。
        if (![wake[@"token"] isEqual:head[@"wakeToken"]]) return CCBridgeReadReceipt(head[@"id"]);
        if ([patch[@"noticeAccepted"] boolValue]) {
            CCBridgeWriteJSON(file, @{@"id": head[@"id"], @"token": head[@"wakeToken"],
                @"until": @(CCPetsMilliseconds() + CodexWakeGrace)});
        } else if (patch[@"noticeUntil"] || patch[@"status"]) {
            unlink(file.fileSystemRepresentation);
        } // 超时只更新失败原因，原租约继续有效。
        return CCBridgeUpdateReceipt(head[@"id"], patch);
    });
}

static NSArray<NSDictionary *> *ClaimInbox(id sessionId, BOOL wait, NSArray<NSDictionary *> *(^select)(NSArray<NSDictionary *> *entries)) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return @[];
    NSString *key = [@"inbox-" stringByAppendingString:safe];
    NSString *lock = wait ? WaitForLock(key) : CCBridgeAcquireLock(key);
    if (!lock) return @[];
    @try {
        NSArray *entries = OrderedInboxLocked(safe);
        if (select) entries = select(entries);
        NSString *claimed = CCBridgeSubdirectory(@[@"claimed", safe]);
        for (NSDictionary *entry in entries) {
            NSString *name = [entry[@"id"] stringByAppendingPathExtension:@"json"];
            NSString *dest = [claimed stringByAppendingPathComponent:name];
            if ([NSFileManager.defaultManager fileExistsAtPath:dest]) continue;
            NSString *source = [SessionDirectory(@"inbox", safe) stringByAppendingPathComponent:name];
            if (rename(source.fileSystemRepresentation, dest.fileSystemRepresentation) != 0)
                [NSException raise:@"CCBridgeInbox" format:@"%@: %s", source, strerror(errno)];
        }
        if (!entries.count) CCBridgeReleaseLock(lock);
        return entries;
    } @catch (NSException *exception) {
        CCBridgeReleaseLock(lock);
        @throw;
    }
}

NSArray<NSDictionary *> *CCBridgeClaimInbox(id sessionId) {
    return ClaimInbox(sessionId, NO, nil);
}

// Codex 0.175 把超过约 10,000 字节的 hook 输出转存成文件，只给模型留一段预览。一批正文加上封装要低于它；
// 单条就超限的消息照旧单独投递。
static const NSUInteger InboxBatchLimit = 8 * 1024;
static const NSUInteger InboxEntryOverhead = 256;

NSArray<NSDictionary *> *CCBridgeClaimInboxBatch(id sessionId, BOOL wait, NSString *codexNotice) {
    return ClaimInbox(sessionId, wait, ^NSArray<NSDictionary *> *(NSArray<NSDictionary *> *entries) {
        if (codexNotice) {
            NSString *file = CodexWakeFile(sessionId);
            NSDictionary *wake = CCBridgeReadJSON(file);
            if ([CCBridgeReadReceipt(wake[@"id"])[@"wakeLine"] isEqual:codexNotice])
                unlink(file.fileSystemRepresentation);
        }
        NSUInteger total = 0, count = 0;
        for (NSDictionary *entry in entries) {
            NSArray *files = [entry[@"attachments"] isKindOfClass:NSArray.class] ? entry[@"attachments"] : @[];
            total += InboxEntryOverhead + [StringValue(entry[@"body"]) lengthOfBytesUsingEncoding:NSUTF8StringEncoding] +
                [[files componentsJoinedByString:@"\n"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            if (count > 0 && total > InboxBatchLimit) break;
            count++;
        }
        return [entries subarrayWithRange:NSMakeRange(0, count)];
    });
}

NSArray<NSDictionary *> *CCBridgeClaimInboxHead(id sessionId, NSString *noticeID, NSString *wakeLine) {
    if (noticeID && !IsMessageId(noticeID)) return @[];
    return ClaimInbox(sessionId, noticeID || wakeLine, ^NSArray<NSDictionary *> *(NSArray<NSDictionary *> *entries) {
        NSDictionary *head = entries.firstObject;
        NSDictionary *receipt = head ? CCBridgeReadReceipt(head[@"id"]) : nil;
        BOOL eligible = !NoticeReserved(receipt);
        if (noticeID) eligible = [head[@"id"] isEqual:noticeID]; // queued by an older Bridge
        else if (wakeLine) eligible = [receipt[@"wakeLine"] isEqual:wakeLine];
        return head && eligible ? @[head] : @[];
    });
}

void CCBridgeFinishInbox(id sessionId, NSArray<NSDictionary *> *messages, NSString *transport) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return;
    @try {
        if (!transport) return; // 输出失败：保留 claimed，供下次重新投递。
        NSString *claimed = CCBridgeSubdirectory(@[@"claimed", safe]);
        for (NSDictionary *message in messages) {
            NSDictionary *receipt = CCBridgeUpdateReceipt(message[@"id"],
                @{@"status": @"delivered", @"transport": @{@"kind": transport}});
            if (!receipt) continue;
            unlink([claimed stringByAppendingPathComponent:[message[@"id"] stringByAppendingString:@".json"]].fileSystemRepresentation);
        }
    } @finally { CCBridgeReleaseLock(InboxLockFile(safe)); }
}

NSUInteger CCBridgePendingCount(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return 0;
    return ListJSON(SessionDirectory(@"inbox", safe)).count +
        ListJSON(SessionDirectory(@"claimed", safe)).count;
}

// 调用方持有该信箱的锁。空目录一并删掉，否则已退出的会话会在状态目录里留下痕迹。
static void AbandonInboxLocked(NSString *sessionId, NSString *reason) {
    unlink(CodexWakeFile(sessionId).fileSystemRepresentation);
    unlink([SessionDirectory(@"inbox", sessionId) stringByAppendingPathComponent:@".sequence"].fileSystemRepresentation);
    for (NSString *kind in @[@"inbox", @"claimed"]) {
        NSString *directory = SessionDirectory(kind, sessionId);
        for (NSString *name in ListJSON(directory)) {
            NSString *file = [directory stringByAppendingPathComponent:name];
            id message = CCBridgeReadJSON(file);
            if ([message isKindOfClass:NSDictionary.class]) {
                CCBridgeUpdateReceipt(message[@"id"], @{@"status": @"undeliverable", @"reason": reason});
            }
            unlink(file.fileSystemRepresentation);
        }
        rmdir(directory.fileSystemRepresentation);
    }
}

void CCBridgeAbandonInbox(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return;
    NSString *lock = WaitForLock([@"inbox-" stringByAppendingString:safe]);
    @try { AbandonInboxLocked(safe, L(@"the target session has ended")); }
    @finally { CCBridgeReleaseLock(lock); }
}

static void PruneSlackEvents(BOOL all) {
    NSString *directory = [CCBridgeStateDirectory() stringByAppendingPathComponent:@"slack-events"];
    if (!all && ![NSFileManager.defaultManager fileExistsAtPath:directory]) return;
    CCBridgeWithLock(@"slack-events", ^id {
        if (![NSFileManager.defaultManager fileExistsAtPath:directory]) return nil;
        NSString *checked = CCBridgeSubdirectory(@[@"slack-events"]);
        for (NSString *name in ListJSON(checked)) {
            NSString *file = [checked stringByAppendingPathComponent:name];
            struct stat info;
            if (all || (lstat(file.fileSystemRepresentation, &info) == 0 &&
                CCPetsMilliseconds() - (long long)info.st_mtime * 1000 > CCBridgeMessageTTL)) {
                unlink(file.fileSystemRepresentation);
            }
        }
        return nil;
    });
}

void CCBridgeAbandonAllInboxes(NSString *reason) {
    PruneSlackEvents(YES);
    NSMutableSet<NSString *> *sessions = [NSMutableSet set];
    for (NSString *kind in @[@"inbox", @"claimed"]) {
        NSString *directory = [CCBridgeStateDirectory() stringByAppendingPathComponent:kind];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
            if (CCBridgeSafeSessionId(name)) [sessions addObject:name];
        }
    }
    // 已注册的会话也要过一遍锁：信箱目录可能正在被创建，只看现有目录会漏掉锁内还没写完的发送。
    for (NSDictionary *session in CCBridgeListSessions()) {
        if (CCBridgeSafeSessionId(session[@"session"])) [sessions addObject:session[@"session"]];
    }
    for (NSString *session in sessions) {
        NSString *lock = WaitForLock([@"inbox-" stringByAppendingString:session]);
        @try { AbandonInboxLocked(session, reason); }
        @finally { CCBridgeReleaseLock(lock); }
    }
}

// 崩溃的会话不会触发 SessionEnd。这里只试一次锁：抢不到说明有人正在处理，留给下一次清理，
// 不能让查询在线列表的调用方等锁。锁内复查在线，防止同一 ID 刚被 resume。
void CCBridgeAbandonOfflineSession(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (!safe) return;
    NSString *lock = CCBridgeAcquireLock([@"inbox-" stringByAppendingString:safe]);
    if (!lock) return;
    @try {
        if (CCBridgeSessionLive(CCBridgeReadSession(safe))) return;
        AbandonInboxLocked(safe, L(@"the target session has ended"));
        CCBridgeClearIdleSubscriptions(safe);
        CCBridgeDropWatcher(safe);
    } @finally { CCBridgeReleaseLock(lock); }
}

static void ExpireInbox(NSString *sessionId) {
    NSString *lock = CCBridgeAcquireLock([@"inbox-" stringByAppendingString:sessionId]);
    if (!lock) return;
    @try {
        long long now = CCPetsMilliseconds();
        for (NSString *kind in @[@"inbox", @"claimed"]) {
            NSString *directory = SessionDirectory(kind, sessionId);
            for (NSString *name in ListJSON(directory)) {
                NSString *file = [directory stringByAppendingPathComponent:name];
                id message = CCBridgeReadJSON(file);
                if (![message isKindOfClass:NSDictionary.class]) {
                    unlink(file.fileSystemRepresentation);
                } else if (now - NumberValue(message[@"createdAt"]) > CCBridgeMessageTTL) {
                    CCBridgeUpdateReceipt(message[@"id"], @{@"status": @"expired"});
                    unlink(file.fileSystemRepresentation);
                }
            }
        }
    } @finally { CCBridgeReleaseLock(lock); }
}

void CCBridgeSweepMessages(void) {
    PruneSlackEvents(NO);
    NSMutableSet<NSString *> *sessions = [NSMutableSet set];
    for (NSString *kind in @[@"inbox", @"claimed", @"subscriptions"]) {
        NSString *directory = [CCBridgeStateDirectory() stringByAppendingPathComponent:kind];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
            if (CCBridgeSafeSessionId(name)) [sessions addObject:name];
        }
    }
    for (NSString *session in sessions) {
        if (CCBridgeSessionLive(CCBridgeReadSession(session))) ExpireInbox(session);
        else CCBridgeAbandonOfflineSession(session);
    }
}

// 回执保留 TTL 两倍时长，够排查问题，又不会无限增长。超过 TTL 仍未到终态的（目标崩溃、投递中途退出）
// 不会再有人更新，在这里收尾，发送方才能看到结果。
void CCBridgePruneReceipts(void) {
    NSString *directory = CCBridgeSubdirectory(@[@"sent"]);
    long long now = CCPetsMilliseconds();
    for (NSString *name in ListJSON(directory)) {
        NSString *file = [directory stringByAppendingPathComponent:name];
        id receipt = CCBridgeReadJSON(file);
        if (![receipt isKindOfClass:NSDictionary.class] || now - NumberValue(receipt[@"createdAt"]) > CCBridgeMessageTTL * 2) {
            unlink(file.fileSystemRepresentation);
        } else if (now - NumberValue(receipt[@"createdAt"]) > CCBridgeMessageTTL && !IsTerminalStatus(receipt[@"status"])) {
            CCBridgeUpdateReceipt(receipt[@"id"], @{@"status": @"expired"});
        }
    }
    CCBridgePruneAttachmentFiles(now);
}

#pragma mark - 空闲订阅

void CCBridgeAddIdleSubscription(NSString *targetSession, NSString *subscriberSession) {
    NSString *target = CCBridgeSafeSessionId(targetSession);
    NSString *subscriber = CCBridgeSafeSessionId(subscriberSession);
    if (!target || !subscriber) return;
    CCBridgeWriteJSON([CCBridgeSubdirectory(@[@"subscriptions", target]) stringByAppendingPathComponent:
        [subscriber stringByAppendingString:@".json"]], @{@"subscriber": subscriber, @"createdAt": @(CCPetsMilliseconds())});
}

BOOL CCBridgeHasIdleSubscriptions(NSString *targetSession) {
    NSString *target = CCBridgeSafeSessionId(targetSession);
    if (!target) return NO;
    return ListJSON([[CCBridgeStateDirectory() stringByAppendingPathComponent:@"subscriptions"]
        stringByAppendingPathComponent:target]).count > 0;
}

NSArray<NSString *> *CCBridgeTakeIdleSubscriptions(NSString *targetSession) {
    NSString *target = CCBridgeSafeSessionId(targetSession);
    if (!target) return @[];
    NSString *directory = CCBridgeSubdirectory(@[@"subscriptions", target]);
    NSMutableArray<NSString *> *subscribers = [NSMutableArray array];
    for (NSString *name in ListJSON(directory)) {
        NSString *file = [directory stringByAppendingPathComponent:name];
        NSString *claimed = [file stringByAppendingString:@".taken"];
        if (rename(file.fileSystemRepresentation, claimed.fileSystemRepresentation) != 0) continue;
        id entry = CCBridgeReadJSON(claimed);
        unlink(claimed.fileSystemRepresentation);
        NSString *subscriber = [entry isKindOfClass:NSDictionary.class] ? StringValue(entry[@"subscriber"]) : nil;
        if (subscriber) [subscribers addObject:subscriber];
    }
    return subscribers;
}

void CCBridgeClearIdleSubscriptions(id targetSession) {
    NSString *target = CCBridgeSafeSessionId(targetSession);
    if (!target) return;
    NSString *directory = SessionDirectory(@"subscriptions", target);
    for (NSString *name in ListJSON(directory)) {
        unlink([directory stringByAppendingPathComponent:name].fileSystemRepresentation);
    }
    rmdir(directory.fileSystemRepresentation);
}

#pragma mark - 锁

// 内核锁文件保持稳定 inode，PID 文件仅用于诊断；不能通过删除“陈旧锁”抢占。
static NSMutableDictionary<NSString *, NSNumber *> *HeldLocks(void) {
    static NSMutableDictionary *locks;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ locks = [NSMutableDictionary dictionary]; });
    return locks;
}

NSString *CCBridgeAcquireLock(NSString *name) {
    NSString *file = [CCBridgeSubdirectory(@[@"locks"]) stringByAppendingPathComponent:[name stringByAppendingString:@".pid"]];
    @synchronized (HeldLocks()) {
        if (HeldLocks()[file]) return nil;
        NSString *guard = [file stringByAppendingString:@".lock"];
        int descriptor = open(guard.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
        if (descriptor < 0) [NSException raise:@"CCBridgeLock" format:@"%@: %s", guard, strerror(errno)];
        if (flock(descriptor, LOCK_EX | LOCK_NB) != 0) {
            int failure = errno;
            close(descriptor);
            if (failure == EWOULDBLOCK || failure == EAGAIN) return nil;
            [NSException raise:@"CCBridgeLock" format:@"%@: %s", guard, strerror(failure)];
        }
        HeldLocks()[file] = @(descriptor);
        [[NSString stringWithFormat:@"%d", getpid()] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        chmod(file.fileSystemRepresentation, 0600);
        return file;
    }
}

void CCBridgeReleaseLock(NSString *lockFile) {
    if (!lockFile) return;
    @synchronized (HeldLocks()) {
        NSNumber *descriptor = HeldLocks()[lockFile];
        if (!descriptor) return;
        unlink(lockFile.fileSystemRepresentation);
        [HeldLocks() removeObjectForKey:lockFile];
        close(descriptor.intValue); // 包括进程异常退出，内核都会释放 flock。
    }
}

#pragma mark - watcher 接替

static NSString *WatcherOwnerFile(NSString *sessionId) {
    return [CCBridgeSubdirectory(@[@"locks"]) stringByAppendingPathComponent:
        [NSString stringWithFormat:@"watch-%@.owner", sessionId]];
}

NSString *CCBridgeClaimWatcher(NSString *sessionId) {
    NSString *token = RandomHex(8);
    CCBridgeWriteJSON(WatcherOwnerFile(sessionId), @{@"token": token});
    return token;
}

BOOL CCBridgeWatcherOwned(NSString *sessionId, NSString *token) {
    id owner = CCBridgeReadJSON(WatcherOwnerFile(sessionId));
    return [owner isKindOfClass:NSDictionary.class] && [owner[@"token"] isEqual:token];
}

void CCBridgeDropWatcher(id sessionId) {
    NSString *safe = CCBridgeSafeSessionId(sessionId);
    if (safe) unlink(WatcherOwnerFile(safe).fileSystemRepresentation);
}

#pragma mark - 进程探测

BOOL CCBridgeProcessAlive(pid_t pid) {
    if (pid <= 1) return NO;
    return kill(pid, 0) == 0 || errno == EPERM;
}

static BOOL ProcessParent(pid_t pid, pid_t *parent, dev_t *tty) {
    struct kinfo_proc info;
    size_t size = sizeof info;
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    if (sysctl(name, 4, &info, &size, NULL, 0) != 0 || size == 0) return NO;
    if (parent) *parent = info.kp_eproc.e_ppid;
    if (tty) *tty = info.kp_eproc.e_tdev;
    return YES;
}

// 保留 argv 的边界：路径可以含空格（如 Application Support），拼成字符串再切分就认不出可执行文件了。
// 读不到参数区（别的用户的进程、僵尸）时退回 ps，那里没有边界，只能按空白切分。
NSArray<NSString *> *CCBridgeProcessArguments(pid_t pid) {
    if (pid <= 0) return nil;
    int argumentMaximum = 0;
    size_t size = sizeof argumentMaximum;
    int maximumName[] = {CTL_KERN, KERN_ARGMAX};
    if (sysctl(maximumName, 2, &argumentMaximum, &size, NULL, 0) == 0 && argumentMaximum > 0) {
        char *buffer = malloc((size_t)argumentMaximum);
        size = (size_t)argumentMaximum;
        int name[] = {CTL_KERN, KERN_PROCARGS2, pid};
        if (buffer && sysctl(name, 3, buffer, &size, NULL, 0) == 0 && size > sizeof(int)) {
            int argc = 0;
            memcpy(&argc, buffer, sizeof argc);
            char *cursor = buffer + sizeof argc;
            char *end = buffer + size;
            while (cursor < end && *cursor) cursor++;  // 可执行文件路径
            while (cursor < end && !*cursor) cursor++;  // 对齐用的 \0
            NSMutableArray<NSString *> *arguments = [NSMutableArray array];
            for (int index = 0; index < argc && cursor < end; index++) {
                size_t length = strnlen(cursor, (size_t)(end - cursor));
                NSString *argument = [[NSString alloc] initWithBytes:cursor length:length encoding:NSUTF8StringEncoding];
                [arguments addObject:argument ?: @""];
                cursor += length + 1;
            }
            free(buffer);
            if (arguments.count > 0) return arguments;
        } else {
            free(buffer);
        }
    }
    NSString *output = nil;
    if (CCPetsRun(@"/bin/ps", @[@"-o", @"command=", @"-p", [NSString stringWithFormat:@"%d", pid]], nil, nil, 10, &output, NULL) != 0) {
        return nil;
    }
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (NSString *token in [output ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (token.length > 0) [tokens addObject:token];
    }
    return tokens.count > 0 ? tokens : nil;
}

NSString *CCBridgeProcessTty(pid_t pid) {
    dev_t device = NODEV;
    if (pid <= 1 || !ProcessParent(pid, NULL, &device) || device == NODEV) return nil;
    char *name = devname(device, S_IFCHR);
    if (!name || name[0] == '?') return nil;
    NSString *tty = [NSString stringWithUTF8String:name];
    return [tty hasPrefix:@"tty"] ? tty : [@"tty" stringByAppendingString:tty];
}

static BOOL Matches(NSString *pattern, NSString *text) {
    if (text.length == 0) return NO;
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    return [expression firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

static BOOL NativeAntigravityArguments(NSArray<NSString *> *arguments) {
    NSString *name = arguments.firstObject.lastPathComponent;
    NSString *configured = [CCPetsEnvironmentValue(@"AGY_REAL_BIN") lastPathComponent];
    return [name isEqualToString:@"agy"] || (configured.length > 0 && [name isEqualToString:configured]);
}

static BOOL AntigravityAppExecutable(NSString *path) {
    return [path hasPrefix:@"/"] && [path hasSuffix:@"/Antigravity.app/Contents/Resources/bin/language_server"];
}

static BOOL AntigravityAppHost(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    // Hooks and MCP share the App backend. Use the kernel's executable path, not its argv.
    return proc_pidpath(pid, path, sizeof path) > 0 && AntigravityAppExecutable(@(path));
}

BOOL CCBridgeArgumentsMatchProvider(NSString *provider, NSArray<NSString *> *arguments) {
    NSString *executable = arguments.firstObject ?: @"";
    NSString *second = arguments.count > 1 ? arguments[1] : @"";
    if ([provider isEqual:CCBridgeSlackProvider]) {
        if ([executable.lastPathComponent isEqual:@"cc-pets-remote"]) {
            if (![second isEqual:@"slack"] || arguments.count < 3) return NO;
            return [arguments[2] isEqual:@"connect"] || [arguments[2] isEqual:@"connect-with-overrides"];
        }
        if ([executable.lastPathComponent isEqual:@"cc-pets-slack"]) return [second isEqual:@"connect"];
        return [executable.lastPathComponent isEqual:@"cc-pets"] && [second isEqual:@"bridge"] &&
            arguments.count > 2 && [arguments[2] isEqual:@"slack"];
    }
    // Codex 的 npm 包是 node 包装器 + 原生二进制；hook 和 MCP 进程的直接祖先都是原生二进制，
    // 取离自己最近的那个，两边才能落到同一个 pid。
    if ([provider isEqualToString:@"Codex"]) {
        return [executable.lastPathComponent isEqualToString:@"codex"] || Matches(@"/codex-[a-z0-9-]+/vendor/", executable);
    }
    if ([provider isEqualToString:@"Claude"]) {
        return [executable.lastPathComponent isEqualToString:@"claude"] ||
            Matches(@"@anthropic-ai/claude-code/", executable) || Matches(@"@anthropic-ai/claude-code/", second);
    }
    if ([provider isEqualToString:CCBridgeAntigravityProvider]) {
        return NativeAntigravityArguments(arguments);
    }
    if ([provider isEqualToString:CCBridgeAntigravityAppProvider]) return AntigravityAppExecutable(executable);
    return NO;
}

// 取"最近"而不是"某一种"：在 Claude 的 Bash 里再起一个 codex，里面的 MCP 进程属于那个 codex。
NSDictionary *CCBridgeFindAgentAncestor(pid_t startPid) {
    // 测试 / 诊断覆盖："Codex:1234"。测试本身常跑在某个 Claude 会话的 Bash 里，
    // 不覆盖的话会沿进程树认到那个真实会话头上。
    NSString *forced = CCPetsEnvironmentValue(@"CC_BRIDGE_AGENT");
    if (forced) {
        NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"\\A(Claude|Codex):(\\d+)\\z" options:0 error:nil];
        NSTextCheckingResult *match = [pattern firstMatchInString:forced options:0 range:NSMakeRange(0, forced.length)];
        if (match) {
            return @{@"provider": [forced substringWithRange:[match rangeAtIndex:1]],
                     @"pid": @([[forced substringWithRange:[match rangeAtIndex:2]] intValue])};
        }
    }
    pid_t pid = startPid;
    for (int depth = 0; depth < 12 && pid > 1; depth++) {
        pid_t parent = 0;
        if (!ProcessParent(pid, &parent, NULL)) return nil;
        if (AntigravityAppHost(pid)) return @{@"provider": CCBridgeAntigravityAppProvider, @"pid": @(pid)};
        NSArray<NSString *> *arguments = CCBridgeProcessArguments(pid);
        for (NSString *provider in @[@"Claude", @"Codex", CCBridgeAntigravityProvider]) {
            if (CCBridgeArgumentsMatchProvider(provider, arguments)) return @{@"provider": provider, @"pid": @(pid)};
        }
        pid = parent;
    }
    return nil;
}

BOOL CCBridgeSessionLive(NSDictionary *session) {
    if (![session isKindOfClass:NSDictionary.class] || [session[@"status"] isEqual:@"gone"]) return NO;
    NSString *provider = session[@"provider"];
    NSDictionary *terminal = [session[@"terminal"] isKindOfClass:NSDictionary.class] ? session[@"terminal"] : nil;
    if ([provider isEqual:@"Codex"] && [terminal[@"clientStartedAt"] doubleValue] > 0) {
        pid_t client = [terminal[@"clientPid"] intValue];
        if (!CCBridgeProcessAlive(client)) return NO;
        double started = CCPetsProcessStartedAt(client);
        if (started > 0 && started != [terminal[@"clientStartedAt"] doubleValue]) return NO;
    }
    if ([provider isEqual:@"Codex"] && [terminal[@"deferredSessionEnd"] boolValue]) {
        NSDictionary *launches = CCBridgeReadJSON(CodexLaunchRegistryPath());
        NSDictionary *launch = launches[[terminal[@"clientPid"] stringValue]];
        if (![launch[@"transferredThread"] isEqual:session[@"session"]]) return NO;
    }
    NSNumber *pid = CCBridgeSessionHostPID(session);
    if ([provider isEqual:CCBridgeAntigravityAppProvider]) {
        return pid.intValue > 1 && CCBridgeEnabled() && AntigravityAppHost(pid.intValue);
    }
    if (pid) {
        if (!CCBridgeProcessAlive(pid.intValue)) return NO;
        NSArray<NSString *> *arguments = CCBridgeProcessArguments(pid.intValue);
        return arguments == nil || CCBridgeArgumentsMatchProvider(provider, arguments);
    }
    return !UsesBridgeHostPID(provider) &&
        CCPetsMilliseconds() - NumberValue(session[@"updatedAt"]) < StaleWithoutPid;
}

// `codex queue` 是较新的 Codex 才有的子命令。旧版本把不认识的子命令当成交互式启动参数，
// `--help` 打出的是总帮助而不是报错，所以按帮助里有没有 --thread / --message 判断。
// 结果只用于提前提示：投递时 queue 失败本来就会退回信箱，探测失败一律算 unknown。
NSDictionary *CCBridgeProbeCodexQueue(NSString *executable) {
    return CCBridgeProbeCodexQueueWithEnvironment(executable, nil);
}

NSDictionary *CCBridgeProbeCodexQueueWithEnvironment(NSString *executable, NSDictionary<NSString *, NSString *> *environment) {
    if (executable.length == 0 || ![NSFileManager.defaultManager fileExistsAtPath:executable]) {
        return @{@"status": @"missing", @"executable": executable ?: NSNull.null, @"version": NSNull.null};
    }
    NSString *(^run)(NSArray<NSString *> *) = ^NSString *(NSArray<NSString *> *arguments) {
        NSString *output = nil, *errorOutput = nil;
        int status = CCPetsRun(executable, arguments, nil, environment, 10, &output, &errorOutput);
        if (status == CCPetsRunLaunchFailed || status == CCPetsRunTimedOut) return nil;
        return status == 0 ? output : [output stringByAppendingString:errorOutput];
    };
    NSString *versionOutput = [run(@[@"--version"]) ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *version = [versionOutput componentsSeparatedByString:@"\n"].firstObject;
    id versionValue = version.length > 0 ? version : NSNull.null;
    NSString *help = run(@[@"queue", @"--help"]);
    if (!help) return @{@"status": @"unknown", @"executable": executable, @"version": versionValue};
    BOOL supported = [help containsString:@"--thread"] && [help containsString:@"--message"];
    return @{@"status": supported ? @"supported" : @"unsupported", @"executable": executable, @"version": versionValue};
}
