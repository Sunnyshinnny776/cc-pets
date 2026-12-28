#import <Foundation/Foundation.h>
#import "CCPetsTerminalFocus.h"
#import "CCPetsRexIntegration.h"
#import <util.h>
#import <sys/wait.h>
#import <sqlite3.h>
#import <math.h>

// 回跳目标的身份来自两处：TERM_PROGRAM 的映射值，和包装脚本捕获的 bundleID。
// 谁优先不是风格问题——选错了点状态卡片就完全没有反应：
//
// 1. TERM_PROGRAM=vscode 是 VS Code 家族（官方 / Cursor / Windsurf / Antigravity）
//    共用的标记，映射到 com.microsoft.VSCode 对分支编辑器一律是个没在运行的
//    bundle ID，必须让捕获值排在前面。
// 2. 其余终端反过来：映射值比"启动瞬间的前台应用"可靠，捕获值只当兜底。

static BOOL CheckCandidates(NSString *name, NSDictionary *target, NSArray<NSString *> *expected) {
    NSArray<NSString *> *actual = TerminalFocusBundleCandidates(target);
    if ([actual isEqualToArray:expected]) return YES;
    NSLog(@"%@ 的候选应为 %@，实际 %@", name, expected, actual);
    return NO;
}

// 以子进程身份被拉起时只报告目标里有几项，供父进程判断。
static int RunProbe(void) {
    printf("%lu\n", (unsigned long)TerminalFocusTargetFromEnvironment().count);
    return EXIT_SUCCESS;
}

// 让探针跑在一个 argv 里带（或不带）--managed-daemon 的 sh 下面。脚本末尾的 exit 防止
// sh 把最后一条命令 exec 掉——那样 sh 这一层就不在父进程链上了。
static NSString *ProbeTargetCount(NSString *executable, BOOL underDaemon) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    NSMutableArray *arguments = [@[@"-c", @"\"$0\" --probe; exit $?", executable] mutableCopy];
    if (underDaemon) [arguments addObject:@"--managed-daemon"];
    task.arguments = arguments;
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    environment[@"CC_PETS_TERMINAL_TTY"] = @"/dev/ttys001";
    environment[@"CC_PETS_TERMINAL_BUNDLE_ID"] = @"com.jetbrains.intellij";
    task.environment = environment;
    NSPipe *output = [NSPipe pipe];
    task.standardOutput = output;
    [task launch];
    [task waitUntilExit];
    NSData *data = [output.fileHandleForReading readDataToEndOfFile];
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSTask *SleepingProcess(void) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sleep"];
    task.arguments = @[@"60"];
    [task launch];
    return task;
}

static void WriteRollout(NSString *codexHome, NSString *thread, NSString *cwd, NSTimeInterval createdAt) {
    NSString *day = [codexHome stringByAppendingPathComponent:@"sessions/2026/09/30"];
    [NSFileManager.defaultManager createDirectoryAtPath:day withIntermediateDirectories:YES
        attributes:nil error:nil];
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime |
        NSISO8601DateFormatWithFractionalSeconds;
    NSDictionary *meta = @{@"type": @"session_meta", @"payload": @{
        @"id": thread, @"cwd": cwd,
        @"timestamp": [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:createdAt]]}};
    NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:meta options:0 error:nil] mutableCopy];
    [data appendData:[@"\n{\"type\":\"event_msg\"}\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [data writeToFile:[day stringByAppendingPathComponent:
        [NSString stringWithFormat:@"rollout-2026-09-30T00-00-00-%@.jsonl", thread]] atomically:YES];
}

static void TouchTUIReference(NSString *home, NSString *thread, NSTimeInterval at) {
    NSString *dir = [home stringByAppendingPathComponent:@"tui-thread-reference-capabilities"];
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:thread];
    [files createFileAtPath:path contents:nil attributes:nil];
    [files setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:at]}
        ofItemAtPath:path error:nil];
}

// 多客户端配对需要真实格式的就绪元数据，只有 rollout 创建时间不能确定所属 PID。
static BOOL WriteLog(NSString *codexHome, NSTimeInterval at, NSString *process, NSString *target,
    NSString *thread, NSString *body) {
    NSString *path = [codexHome stringByAppendingPathComponent:@"logs_2.sqlite"];
    sqlite3 *database = NULL;
    sqlite3_stmt *statement = NULL;
    BOOL ok = sqlite3_open(path.fileSystemRepresentation, &database) == SQLITE_OK;
    if (ok) ok = sqlite3_exec(database,
        "CREATE TABLE IF NOT EXISTS logs (ts INTEGER, ts_nanos INTEGER, process_uuid TEXT, "
        "target TEXT, feedback_log_body TEXT, thread_id TEXT)", NULL, NULL, NULL) == SQLITE_OK;
    if (ok) ok = sqlite3_prepare_v2(database,
        "INSERT INTO logs (ts, ts_nanos, process_uuid, target, feedback_log_body, thread_id) "
        "VALUES (?, ?, ?, ?, ?, ?)", -1, &statement, NULL) == SQLITE_OK;
    if (ok) {
        sqlite3_int64 seconds = (sqlite3_int64)floor(at);
        sqlite3_bind_int64(statement, 1, seconds);
        sqlite3_bind_int64(statement, 2, (sqlite3_int64)llround((at - seconds) * 1e9));
        sqlite3_bind_text(statement, 3, process.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 4, target.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 5, body.UTF8String, -1, SQLITE_TRANSIENT);
        if (thread) sqlite3_bind_text(statement, 6, thread.UTF8String, -1, SQLITE_TRANSIENT);
        else sqlite3_bind_null(statement, 6);
        ok = sqlite3_step(statement) == SQLITE_DONE;
    }
    if (!ok) NSLog(@"无法写入测试用 Codex 日志：%s", database ? sqlite3_errmsg(database) : "open failed");
    if (statement) sqlite3_finalize(statement);
    if (database) sqlite3_close(database);
    return ok;
}

static BOOL WriteReadyLog(NSString *codexHome, pid_t pid, NSTimeInterval readyAt) {
    return WriteLog(codexHome, readyAt, [NSString stringWithFormat:@"pid:%d:fixture", pid],
        @"codex_tui::app::startup", nil, @"tui startup initial frame scheduled");
}

// 共享后台记录的请求：连接号与客户端名都在 span 里，格式与 Codex 0.170 一致。
static BOOL WriteServerRequest(NSString *codexHome, NSTimeInterval at, NSString *method,
    NSString *thread, NSUInteger connection, NSString *client) {
    NSString *body = [NSString stringWithFormat:@"app_server.request{otel.kind=\"server\" "
        "otel.name=\"%@\" rpc.system=\"jsonrpc\" rpc.method=\"%@\" rpc.transport=\"unix_socket\" "
        "app_server.connection_id=%lu app_server.api_version=\"v2\" app_server.client_name=\"%@\"}: handled",
        method, method, (unsigned long)connection, client];
    return WriteLog(codexHome, at, @"pid:4242:daemon-fixture", @"codex_app_server::thread_state", thread, body);
}

static BOOL ExpectTTY(NSString *name, NSString *thread, NSDictionary *payload, NSString *expected) {
    NSString *actual = CodexLaunchTerminalForThread(thread, payload)[@"tty"];
    if ((expected == nil && actual == nil) || [actual isEqualToString:expected]) return YES;
    NSLog(@"%@：期望 %@，实际 %@", name, expected ?: @"(空)", actual ?: @"(空)");
    return NO;
}

// 用真实的写入进程模拟 0.180 的独立 TUI 日志。空文件也应能定位，不能依赖正文。
static NSTask *LaunchFileLogger(NSString *directory, NSString *suffix) {
    NSString *file = [directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:suffix]];
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject];
    task.arguments = @[@"--log-fixture", file];
    NSPipe *ready = [NSPipe pipe];
    task.standardOutput = ready;
    [task launch];
    if (![ready.fileHandleForReading readDataOfLength:1].length) NSLog(@"无法打开测试日志 %@", file);
    return task;
}

static BOOL CheckCodexFileLogs(NSString *home) {
    NSString *directory = [home stringByAppendingPathComponent:@"log/tui"];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *block = @"block:01a25da6-340b-79bc-849e-b60438c56c31";
    NSString *token = NSUUID.UUID.UUIDString;
    NSTimeInterval start = NSDate.date.timeIntervalSince1970;
    NSTask *first = LaunchFileLogger(directory, @".1.log");
    BOOL ok = RegisterCodexLaunchForProcess(first.processIdentifier, @"/work/a",
        @{@"tty": @"ttys041", @"program": @"rex", @"rexBlock": block, @"bridgeTitleToken": token}, start);
    NSTimeInterval at = NSDate.date.timeIntervalSince1970;
    TouchTUIReference(home, @"file-session", at);
    NSDictionary *target = CodexLaunchTerminalForThread(@"file-session", @{@"hook_event_name": @"SessionStart"});
    ok &= [target[@"bridgeTitleToken"] isEqual:token] && [target[@"clientPid"] isEqual:@(first.processIdentifier)];
    NSDictionary *record = @{@"provider": @"Codex", @"codexHome": home, @"session": @"file-session"};
    ok &= [CodexTerminalForRecordedSession(record)[@"rexBlock"] isEqual:block];

    NSTask *rotated = LaunchFileLogger(directory, @".2.log");
    ok &= RegisterCodexLaunchForProcess(rotated.processIdentifier, @"/work/a", @{@"tty": @"ttys042"}, start);
    TouchTUIReference(home, @"rotated", at + 0.1);
    ok &= ExpectTTY(@"轮转日志不参与配对", @"rotated", @{}, @"ttys041");
    ok &= WriteReadyLog(home, rotated.processIdentifier, at + 0.2);
    TouchTUIReference(home, @"mixed", at + 0.3);
    ok &= ExpectTTY(@"新旧日志各有一个候选", @"mixed", @{}, nil);
    [rotated terminate];
    [rotated waitUntilExit];
    // 后台重启后引用时间更新，但 TUI 没有重启。请求日志轮换后仍可配对。
    NSString *daemon = [home stringByAppendingPathComponent:@"app-server-daemon/daemon.pid"];
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtPath:daemon.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [files createFileAtPath:daemon contents:nil attributes:nil];
    [files setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:at + 16]}
        ofItemAtPath:daemon error:nil];
    TouchTUIReference(home, @"reconnected", at + 20);
    ok &= ExpectTTY(@"后台请求日志已轮换", @"reconnected", @{}, @"ttys041");
    ok &= WriteServerRequest(home, at + 20, @"thread/resume", @"reconnected", 11, @"codex-tui");
    ok &= ExpectTTY(@"共享后台重连", @"reconnected", @{}, @"ttys041");
    ok &= WriteServerRequest(home, at + 21, @"thread/resume", @"reconnected", 12, @"Codex Desktop");
    ok &= ExpectTTY(@"桌面接手独立日志会话", @"reconnected", @{}, nil);
    NSTask *second = LaunchFileLogger(directory, @".1.log");
    ok &= RegisterCodexLaunchForProcess(second.processIdentifier, @"/work/a", @{@"tty": @"ttys043"}, start);
    TouchTUIReference(home, @"simultaneous", at + 0.4);
    ok &= ExpectTTY(@"同目录两个独立日志同时就绪", @"simultaneous", @{}, nil);
    [first terminate];
    [first waitUntilExit];
    ok &= ExpectTTY(@"仅剩一个活动日志写入者", @"simultaneous", @{}, @"ttys043");
    [second terminate];
    [second waitUntilExit];
    if (!ok) NSLog(@"Codex 独立日志终端配对失败");
    return ok;
}

// Codex 共享服务下，hook 靠 codex-with-pet 的启动登记把会话配回终端。
static BOOL CheckCodexLaunchPairing(void) {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"cc-pets-launch-%d", getpid()]];
    NSString *codexHome = [root stringByAppendingPathComponent:@"codex"];
    setenv("CC_PETS_STATE_DIR", [root stringByAppendingPathComponent:@"state"].UTF8String, 1);
    setenv("CC_PETS_CODEX_HOME", codexHome.UTF8String, 1);
    setenv("CODEX_HOME", codexHome.UTF8String, 1);
    setenv("CC_PETS_PROFILE_HOME", codexHome.UTF8String, 1);

    NSTask *first = SleepingProcess(), *second = SleepingProcess(), *third = SleepingProcess();
    // 就绪时间必须晚于真实子进程的创建时间，否则应被 PID 复用保护拒绝。
    // 后续时间是模拟事件的时间线，无需真实 sleep 等待。
    NSTimeInterval t = NSDate.date.timeIntervalSince1970;
    BOOL ok = RegisterCodexLaunchForProcess(first.processIdentifier, @"/work/a",
            @{@"tty": @"ttys011"}, t) &&
        RegisterCodexLaunchForProcess(second.processIdentifier, @"/work/a",
            @{@"tty": @"ttys012"}, t + 10) &&
        RegisterCodexLaunchForProcess(third.processIdentifier, @"/work/b",
            @{@"tty": @"ttys013"}, t + 20);
    if (!ok) NSLog(@"启动登记失败");
    WriteRollout(codexHome, @"thread-x", @"/work/a", t + 1);
    WriteRollout(codexHome, @"thread-y", @"/work/a", t + 11);
    WriteRollout(codexHome, @"thread-n", @"/work/b", t + 30);
    WriteRollout(codexHome, @"thread-m", @"/work/a", t + 40);
    // 同目录多个 CLI：无就绪证据时不猜归属，日志落盘后可以再次配对。
    ok &= ExpectTTY(@"缺少就绪日志的多客户端会话", @"thread-x", @{}, nil);
    ok &= WriteReadyLog(codexHome, first.processIdentifier, t + 0.5);
    ok &= WriteReadyLog(codexHome, second.processIdentifier, t + 10.5);
    // 两个会话分别只有一个 PID 在创建前一秒内就绪，与查询顺序无关。
    ok &= ExpectTTY(@"同目录较早的会话", @"thread-x", @{}, @"ttys011");
    ok &= ExpectTTY(@"同目录较晚的会话", @"thread-y", @{}, @"ttys012");
    ok &= ExpectTTY(@"已配对的会话再次查询", @"thread-x", @{}, @"ttys011");
    // hook 给了 transcript_path 就直接读它；这里的记录里没有 cwd，用 payload 的 cwd 兜底。
    NSString *transcript = [root stringByAppendingPathComponent:@"z.jsonl"];
    [@"{}\n" writeToFile:transcript atomically:YES encoding:NSUTF8StringEncoding error:nil];
    ok &= ExpectTTY(@"按 transcript_path 与 payload cwd 配对", @"thread-z",
        @{@"transcript_path": transcript, @"cwd": @"/work/b"}, @"ttys013");
    // 同一个 TUI 里 /new 出来的会话：同目录只剩这一个 CLI，认它。
    ok &= ExpectTTY(@"同目录唯一 CLI 的新会话", @"thread-n", @{}, @"ttys013");
    // 同目录两个 CLI 都已配过会话，分不清就不配，不能跳错。
    ok &= ExpectTTY(@"无法区分的新会话", @"thread-m", @{}, nil);
    ok &= ExpectTTY(@"没有登记过的目录", @"thread-c", @{@"cwd": @"/work/c"}, nil);
    // TUI 里 /resume 接上的旧会话：命令行没有会话 ID，会话创建时刻远早于 TUI 就绪；带标签昵称的
    // 终端也不走"目录唯一"兜底。靠后台日志里发起 thread/resume 的 codex-tui 连接配回终端。
    NSTask *resumer = SleepingProcess();
    ok &= RegisterCodexLaunchForProcess(resumer.processIdentifier, @"/work/r",
        @{@"tty": @"ttys021", @"bridgeTitleToken": @"7980900B-74A2-4D2B-AA33-AA384BDB937D"}, t + 50);
    WriteRollout(codexHome, @"thread-r", @"/work/r", t - 3600);
    WriteRollout(codexHome, @"thread-d", @"/work/r", t - 3600);
    ok &= ExpectTTY(@"缺少 resume 日志的旧会话", @"thread-r", @{}, nil);
    ok &= WriteReadyLog(codexHome, resumer.processIdentifier, t + 50.4);
    ok &= WriteServerRequest(codexHome, t + 50.5, @"thread/start", @"thread-startup", 7, @"codex-tui");
    ok &= WriteServerRequest(codexHome, t + 55, @"thread/resume", @"thread-r", 7, @"codex-tui");
    // 桌面端恢复同目录的会话不能被配到终端：客户端不是 codex-tui。
    ok &= WriteServerRequest(codexHome, t + 50.45, @"thread/start", @"thread-desktop", 8, @"Codex Desktop");
    ok &= WriteServerRequest(codexHome, t + 56, @"thread/resume", @"thread-d", 8, @"Codex Desktop");
    ok &= ExpectTTY(@"TUI 内 /resume 的旧会话", @"thread-r", @{}, @"ttys021");
    ok &= ExpectTTY(@"桌面端恢复的同目录会话", @"thread-d", @{}, nil);
    // 原始工作目录仍是 A，旧终端仍在线。后来的跨目录连接必须替换旧缓存。
    ok &= WriteServerRequest(codexHome, t + 57, @"thread/resume", @"thread-x", 7, @"codex-tui");
    ok &= ExpectTTY(@"从 B 恢复仍在 A 打开的会话", @"thread-x", @{}, @"ttys021");
    ok &= [CodexLaunchTerminalForThread(@"thread-x", @{@"hook_event_name": @"SessionEnd"})[@"deferredSessionEnd"] boolValue];
    ok &= WriteServerRequest(codexHome, t + 58, @"thread/fork", @"forked", 7, @"codex-tui");
    ok &= ExpectTTY(@"TUI 内 fork 的新会话", @"forked", @{@"hook_event_name": @"UserPromptSubmit"}, @"ttys021");
    ok &= ExpectTTY(@"旧会话的迟到 Hook 不能抢回前台", @"thread-x",
        @{@"hook_event_name": @"UserPromptSubmit"}, nil);
    ok &= ![CodexLaunchTerminalForThread(@"thread-x", @{@"hook_event_name": @"SessionEnd"})[@"deferredSessionEnd"] boolValue];

    // 现场版本更新的是当前 TUI 的引用文件，同一会话会多次更新时间。
    double attached = t + 60;
    TouchTUIReference(codexHome, @"thread-y", attached);
    ok &= WriteLog(codexHome, attached - 0.03, @"pid:4242:daemon-fixture",
        @"codex_app_server::request_processors::thread_lifecycle", @"thread-y",
        @"composing running thread resume response thread_id=thread-y request_id=ConnectionRequestId { connection_id: ConnectionId(26) }");
    NSString *configLog = @"codex_config::loader::layer_io";
    ok &= WriteLog(codexHome, attached - 0.06, [NSString stringWithFormat:@"pid:%d:tui", resumer.processIdentifier],
        configLog, nil, @"configuration loaded");
    ok &= ExpectTTY(@"新格式的跨目录 /resume", @"thread-y", @{}, @"ttys021");
    // Reconnecting an existing TUI produces a fresh reference without a startup frame.
    TouchTUIReference(codexHome, @"thread-y", attached + 1.5);
    BOOL pending = NO;
    NSDictionary *provisional = ResolveCodexLaunchTerminal(@"thread-y", @{}, &pending);
    ok &= pending && [provisional[@"tty"] isEqual:@"ttys021"];
    ok &= ExpectTTY(@"状态卡重查保留原 TUI", @"thread-y", @{}, @"ttys021");
    TouchTUIReference(codexHome, @"thread-y", attached + 2);
    ok &= WriteLog(codexHome, attached + 1.96, [NSString stringWithFormat:@"pid:%d:tui", first.processIdentifier],
        configLog, nil, @"configuration loaded");
    ok &= ExpectTTY(@"从已有缓存迁回原终端", @"thread-y", @{}, @"ttys011");

    // This destination has no bridgeTitleToken; card focus still resolves after a reconnect.
    TouchTUIReference(codexHome, @"thread-y", attached + 4);
    ok &= ExpectTTY(@"关闭标签昵称时重连仍能回跳", @"thread-y", @{}, @"ttys011");
    TouchTUIReference(codexHome, @"ambiguous", attached + 4);
    for (NSTask *client in @[first, second]) {
        ok &= WriteLog(codexHome, attached + 3.96, [NSString stringWithFormat:@"pid:%d:tui", client.processIdentifier],
            configLog, nil, @"configuration loaded");
    }
    ok &= ExpectTTY(@"两个客户端同时产生引用证据", @"ambiguous", @{}, nil);

    NSTask *explicit = [NSTask new];
    explicit.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject];
    explicit.arguments = @[@"--wait-fixture", @"resume", @"--all", @"thread-z"];
    [explicit launch];
    ok &= RegisterCodexLaunchForProcess(explicit.processIdentifier, @"/work/elsewhere", @{@"tty": @"ttys031"}, t + 70);
    ok &= ExpectTTY(@"命令行跨目录恢复已缓存的会话", @"thread-z", @{}, @"ttys031");
    setenv("CC_PETS_PROFILE_HOME", [codexHome stringByAppendingPathComponent:@"other"].UTF8String, 1);
    ok &= ExpectTTY(@"其他账号不能认领显式 resume", @"thread-z", @{}, nil);
    setenv("CC_PETS_PROFILE_HOME", codexHome.UTF8String, 1);
    [explicit terminate];
    [explicit waitUntilExit];
    [first terminate];
    [first waitUntilExit];
    ok &= WriteServerRequest(codexHome, t + 80, @"thread/resume", @"thread-y", 7, @"codex-tui");
    ok &= ExpectTTY(@"A 退出以后 B 恢复", @"thread-y", @{}, @"ttys021");
    ok &= WriteServerRequest(codexHome, t + 81, @"thread/start", @"new-in-b", 7, @"codex-tui");
    ok &= ExpectTTY(@"B 原地 /new", @"new-in-b", @{}, @"ttys021");
    ok &= WriteServerRequest(codexHome, t + 82, @"thread/resume", @"new-in-b", 9, @"Codex Desktop");
    ok &= ExpectTTY(@"桌面接手以前在 B 的会话", @"new-in-b", @{}, nil);
    ok &= ExpectTTY(@"桌面后续工具事件不能复用已失效绑定", @"new-in-b", @{@"hook_event_name": @"PreToolUse"}, nil);
    [resumer terminate];
    [resumer waitUntilExit];
    // CLI 退出后，它的配对随之失效。
    [third terminate];
    [third waitUntilExit];
    ok &= ExpectTTY(@"CLI 退出后的会话", @"thread-z", @{@"cwd": @"/work/b"}, nil);
    [second terminate];
    [second waitUntilExit];
    NSString *newHome = [root stringByAppendingPathComponent:@"codex-file-logs"];
    setenv("CODEX_HOME", newHome.UTF8String, 1);
    setenv("CC_PETS_PROFILE_HOME", newHome.UTF8String, 1);
    ok &= CheckCodexFileLogs(newHome);
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
    return ok;
}

// 分屏 ID 只在 Rex 自己的终端里可信；选中分屏走 rex 命令行，这里用假的 rex 核对调用和失败路径。
static BOOL CheckRex(void) {
    NSString *block = @"block:01a25da6-340b-79bc-849e-b60438c56c31";
    NSString *session = @"session:01a25b58-cad5-7177-89af-7ff3d7e13ee3";
    NSDictionary *environment = @{@"TERM_PROGRAM": @"rex", @"REX_BLOCK": block};
    BOOL ok = [CCPetsRexBlockForProgram(@"rex", environment) isEqual:block] &&
        [CCPetsRexBlockForProgram(@"", environment) isEqual:block] &&
        !CCPetsRexBlockForProgram(@"ghostty", environment) &&
        !CCPetsRexBlockForProgram(@"", @{@"TERM_PROGRAM": @"vscode", @"REX_BLOCK": block}) &&
        !CCPetsRexBlockForProgram(@"", @{@"REX_BLOCK": block}) &&
        !CCPetsRexBlockForProgram(@"rex", @{}) &&
        !CCPetsRexBlockForProgram(@"rex", @{@"REX_BLOCK": @"block:x\" & quit & \""});
    if (!ok) NSLog(@"Rex 分屏识别错误");

    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"cc-pets-rex-%d", getpid()]];
    [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *log = [root stringByAppendingPathComponent:@"calls"];
    NSString *window = @"window:01a25da6-3424-7a6f-a1a3-0917d376d965";
    NSString *app = @"client:01a25da1-6a65-7d81-af97-a8310b46808d";
    // 同一服务上还有命令行客户端和别的设备上的 Rex，只能选中进程号对得上的 App。
    __block NSString *clients = [NSString stringWithFormat:@"{\"clients\":[{\"client_id\":\"client:00000000-0000-7000-8000-000000000001\",\"info\":{\"kind\":\"cli\"},\"principal\":{\"pid\":42}},{\"client_id\":\"client:00000000-0000-7000-8000-000000000002\",\"info\":{\"kind\":\"app\"},\"principal\":{\"pid\":7}},{\"client_id\":\"%@\",\"info\":{\"kind\":\"app\"},\"principal\":{\"pid\":42}}]}", app];
    __block int refused = 0;
    __block BOOL shown = NO;
    NSString *(^select)(NSString *, NSString *) = ^NSString *(NSString *reply, NSString *target) {
        NSString *rex = [root stringByAppendingPathComponent:@"rex"];
        [NSFileManager.defaultManager removeItemAtPath:log error:nil];
        [[NSString stringWithFormat:@"#!/bin/sh\necho \"${REX_BLOCK:-clean} $*\" >> '%@'\n[ \"$2\" = focus ] && exit 0\n[ \"$2\" = client ] && { echo '%@'; exit 0; }\n[ \"$2\" = -C ] && exit %d\n%@\n", log, clients, refused, reply]
            writeToFile:rex atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:rex error:nil];
        return CCPetsRexSelectBlock(rex, target, 42, &shown);
    };
    NSString *(^calls)(void) = ^NSString *{
        return [NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:nil] ?: @"";
    };
    setenv("REX_BLOCK", "block:inherited", 1);
    NSString *found = [NSString stringWithFormat:@"echo '{\"session_id\":\"%@\",\"block\":{\"window_id\":\"%@\"}}'", session, window];
    NSString *inspect = [NSString stringWithFormat:@"clean --autostart=false block inspect %@ -s %@ --json\n", block, block];
    NSString *focus = [NSString stringWithFormat:@"clean --autostart=false focus -s %@ %@\n", block, block];
    NSString *list = @"clean --autostart=false client ls --json\n";
    NSString *show = [NSString stringWithFormat:@"clean --autostart=false -C %@ do session.select session_id=%@ window_id=%@\n", app, session, window];
    NSString *full = [@[inspect, focus, list, show] componentsJoinedByString:@""];
    BOOL selected = [select(found, block) isEqual:session] && shown && [calls() isEqual:full];
    // Remote Control 没打开：仍返回会话，由调用方退回 AppleScript。
    refused = 1;
    selected = selected && [select(found, block) isEqual:session] && !shown && [calls() isEqual:full];
    // 找不到本机的 App 时不能去控制别的客户端。
    clients = @"{\"clients\":[]}";
    selected = selected && [select(found, block) isEqual:session] && !shown &&
        [calls() isEqual:[@[inspect, focus, list] componentsJoinedByString:@""]];
    if (!selected) NSLog(@"Rex 分屏选择错误：%@", calls());
    // 分屏已关闭、返回内容不对时不能继续 focus，由调用方退回激活应用。
    BOOL failed = !select(@"exit 3", block) && [calls() isEqual:inspect] &&
        !select(@"echo '{\"session_id\":\"bad\"}'", block) && [calls() isEqual:inspect] &&
        !select(found, @"--help") && calls().length == 0 && !CCPetsRexSelectBlock(nil, block, 42, NULL);
    if (!failed) NSLog(@"Rex 分屏失败路径错误：%@", calls());
    unsetenv("REX_BLOCK");
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
    return ok && selected && failed;
}

// 升级前启动的会话没有 rexBlock，要能从仍占着这个 TTY 的进程环境里补回来。
static NSString *RexBlockFromTTY(const char *executable, const char *program) {
    char tty[128] = {0};
    char programEntry[64];
    snprintf(programEntry, sizeof(programEntry), "TERM_PROGRAM=%s", program);
    char *arguments[] = { (char *)executable, "--wait-fixture", NULL };
    char *environment[] = { programEntry, "REX_BLOCK=block:01a25da6-340b-79bc-849e-b60438c56c31", NULL };
    int master = -1;
    pid_t pid = forkpty(&master, tty, NULL, NULL);
    if (pid == 0) { execve(executable, arguments, environment); _exit(127); }
    if (pid < 0) return @"forkpty failed";
    NSDictionary *target = @{@"program": @"rex", @"tty": @(tty).lastPathComponent};
    NSString *block = nil;
    for (int attempt = 0; attempt < 40 && !block; attempt++) {
        usleep(25000);
        block = TerminalFocusTargetWithRexBlock(target)[@"rexBlock"];
    }
    NSDictionary *other = @{@"program": @"ghostty", @"tty": target[@"tty"]};
    if (![TerminalFocusTargetWithRexBlock(other) isEqual:other]) block = @"non-Rex target changed";
    kill(pid, SIGKILL);
    waitpid(pid, NULL, 0);
    close(master);
    return block;
}

static BOOL CheckRexTTY(const char *executable) {
    NSString *found = RexBlockFromTTY(executable, "rex");
    NSString *reused = RexBlockFromTTY(executable, "ghostty");
    NSDictionary *gone = @{@"program": @"rex", @"tty": @"ttys-missing"};
    if ([found isEqual:@"block:01a25da6-340b-79bc-849e-b60438c56c31"] && !reused &&
        [TerminalFocusTargetWithRexBlock(gone) isEqual:gone]) return YES;
    NSLog(@"按 TTY 补 Rex 分屏错误：found=%@ reused=%@", found, reused);
    return NO;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--probe") == 0) return RunProbe();
        if (argc == 3 && strcmp(argv[1], "--log-fixture") == 0) {
            FILE *file = fopen(argv[2], "w");
            if (!file) return EXIT_FAILURE;
            putchar('1');
            fflush(stdout);
            sleep(60);
            fclose(file);
            return 0;
        }
        if (argc > 1 && strcmp(argv[1], "--wait-fixture") == 0) { sleep(60); return 0; }
        BOOL ok = YES;
        ok &= CheckCandidates(@"Antigravity", @{
            @"tty": @"ttys003", @"program": @"vscode",
            @"bundleID": @"com.google.antigravity-ide"
        }, @[@"com.google.antigravity-ide", @"com.microsoft.VSCode"]);
        ok &= CheckCandidates(@"官方 VS Code", @{
            @"tty": @"ttys003", @"program": @"vscode",
            @"bundleID": @"com.microsoft.VSCode"
        }, @[@"com.microsoft.VSCode"]);
        // 没走包装脚本时捕获值可能是空的，映射值得继续兜住。
        ok &= CheckCandidates(@"VS Code 家族缺少捕获值", @{
            @"tty": @"ttys003", @"program": @"vscode"
        }, @[@"com.microsoft.VSCode"]);
        ok &= CheckCandidates(@"Apple Terminal", @{
            @"tty": @"ttys001", @"program": @"Apple_Terminal",
            @"bundleID": @"com.apple.Terminal"
        }, @[@"com.apple.Terminal"]);
        // JetBrains 没有统一的 TERM_PROGRAM，只剩捕获值。
        ok &= CheckCandidates(@"WebStorm", @{
            @"tty": @"ttys001", @"bundleID": @"com.jetbrains.WebStorm"
        }, @[@"com.jetbrains.WebStorm"]);
        // 映射值没在运行时要能退到捕获值，所以两个都得留在候选里。
        ok &= CheckCandidates(@"映射值与捕获值不一致", @{
            @"tty": @"ttys001", @"program": @"WarpTerminal",
            @"bundleID": @"dev.warp.Warp-Preview"
        }, @[@"dev.warp.Warp-Stable", @"dev.warp.Warp-Preview"]);
        ok &= CheckCandidates(@"Rex", @{@"tty": @"ttys009", @"program": @"rex"}, @[@"com.superlogical.rex"]);
        ok &= CheckRex();
        ok &= CheckRexTTY(argv[0]);
        ok &= CheckCandidates(@"空目标", @{}, @[]);
        if (!ok) return EXIT_FAILURE;
        puts("终端回跳候选优先级测试通过");

        // Codex 共享服务拉起的 hook 继承的是服务启动那一刻的终端环境，不能当成会话所在的终端。
        NSString *executable = NSProcessInfo.processInfo.arguments.firstObject;
        NSString *normal = ProbeTargetCount(executable, NO);
        NSString *shared = ProbeTargetCount(executable, YES);
        if ([normal integerValue] == 0 || ![shared isEqualToString:@"0"]) {
            NSLog(@"共享服务下应记空目标：普通 %@，共享服务 %@", normal, shared);
            return EXIT_FAILURE;
        }
        puts("Codex 共享服务下不记录回跳目标测试通过");
        if (!CheckCodexLaunchPairing()) return EXIT_FAILURE;
        puts("Codex 共享服务下会话与终端配对测试通过");

        // Antigravity App 会话没有终端，回跳目标只有 bundleID；带 TTY 的是 CLI，不能误判成 App。
        NSDictionary *appTarget = @{@"bundleID": CCPetsAntigravityAppBundleIdentifier};
        NSDictionary *cliTarget = @{@"bundleID": CCPetsAntigravityAppBundleIdentifier, @"tty": @"ttys001"};
        if (!IsAntigravityDesktopFocusTarget(appTarget) || IsAntigravityDesktopFocusTarget(cliTarget) ||
            IsAntigravityDesktopFocusTarget(@{@"bundleID": @"com.openai.codex"}) ||
            IsAntigravityDesktopFocusTarget((NSDictionary *)@"com.google.antigravity") ||
            ![TerminalFocusBundleCandidates(appTarget) isEqual:@[CCPetsAntigravityAppBundleIdentifier]]) {
            NSLog(@"Antigravity App 回跳目标识别错误");
            return EXIT_FAILURE;
        }
        puts("Antigravity App 回跳目标测试通过");
    }
    return EXIT_SUCCESS;
}
